package com.hme.bluetoothle.background;

import android.content.Context;
import android.os.UserManager;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.AtomicFile;
import org.json.JSONObject;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** Credential-protected, install-local AES-GCM records. Neither tokens nor cursors enter backup. */
public final class BLEBackgroundStore implements BLEBackgroundRecovery.Storage {
    private static BLEBackgroundRecovery shared;
    private final Context context;
    private final File directory;
    private final String alias;
    public static synchronized BLEBackgroundRecovery recovery(Context context) throws Exception {
        if (shared == null) {
            BLEBackgroundStore store = new BLEBackgroundStore(context);
            try { shared = new BLEBackgroundRecovery(store); }
            catch (Exception error) {
                // Corrupt or inaccessible encrypted state must never trap disable or resurrect credentials.
                store.invalidate(); shared = new BLEBackgroundRecovery(store);
            }
        }
        return shared;
    }
    private BLEBackgroundStore(Context context) throws IOException {
        this.context = context.getApplicationContext();
        if (!context.getSystemService(UserManager.class).isUserUnlocked()) throw new IOException("Recovery waits for unlock.");
        directory = new File(context.getNoBackupFilesDir(), "bluetoothle-background");
        if (!directory.isDirectory() && !directory.mkdirs()) throw new IOException("Recovery storage unavailable.");
        alias = context.getPackageName() + ".bluetoothle-background.v1";
    }
    private SecretKey key() throws Exception {
        KeyStore store = KeyStore.getInstance("AndroidKeyStore"); store.load(null);
        if (store.containsAlias(alias)) return (SecretKey)store.getKey(alias, null);
        KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        generator.init(new KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build());
        return generator.generateKey();
    }
    private JSONObject read(String name) throws Exception {
        AtomicFile file = new AtomicFile(new File(directory, name));
        if (!file.getBaseFile().exists() && !new File(directory, name + ".bak").exists()) return new JSONObject();
        byte[] bytes;
        try (InputStream input = file.openRead(); ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[4096]; int count;
            while ((count = input.read(buffer)) != -1) {
                if (output.size() + count > 1048576) throw new IOException("Recovery record is too large.");
                output.write(buffer, 0, count);
            }
            bytes = output.toByteArray();
        }
        if (bytes.length < 29 || bytes[0] != 1) throw new IOException("Invalid recovery record.");
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, key(), new GCMParameterSpec(128, bytes, 1, 12));
        cipher.updateAAD(name.getBytes(StandardCharsets.UTF_8));
        return new JSONObject(new String(cipher.doFinal(bytes, 13, bytes.length - 13), StandardCharsets.UTF_8));
    }
    private void write(String name, JSONObject value) throws Exception {
        byte[] plain = value.toString().getBytes(StandardCharsets.UTF_8);
        if (plain.length > 1048500) throw new IOException("Recovery record is too large.");
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding"); cipher.init(Cipher.ENCRYPT_MODE, key());
        cipher.updateAAD(name.getBytes(StandardCharsets.UTF_8));
        byte[] encrypted = cipher.doFinal(plain);
        AtomicFile file = new AtomicFile(new File(directory, name)); FileOutputStream output = null;
        try {
            output = file.startWrite(); output.write(1); output.write(cipher.getIV()); output.write(encrypted); file.finishWrite(output);
        } catch (Exception error) { if (output != null) file.failWrite(output); throw error; }
    }
    @Override public JSONObject load() throws Exception {
        // Separate tombstone prevents a failed encrypted-record deletion from restoring an old account.
        if (context.getSharedPreferences("ble-background-recovery", Context.MODE_PRIVATE).getBoolean("blocked", true)) return new JSONObject();
        return read("session");
    }
    @Override public void save(JSONObject state) throws Exception {
        write("session", state);
        if (!context.getSharedPreferences("ble-background-recovery", Context.MODE_PRIVATE).edit().putBoolean("blocked", false).commit())
            throw new IOException("Could not enable recovery storage.");
    }
    @Override public void invalidate() throws Exception {
        boolean saved = context.getSharedPreferences("ble-background-recovery", Context.MODE_PRIVATE).edit().putBoolean("blocked", true).commit();
        new AtomicFile(new File(directory, "session")).delete();
        if (!saved) throw new IOException("Could not persist recovery revocation.");
    }
    @Override public JSONObject loadCursors() throws Exception { return read("cursors"); }
    @Override public void saveCursors(JSONObject cursors) throws Exception { write("cursors", cursors); }

    static JSONObject reading(Context context, BLEBackgroundReadingMonitor.Kind kind) throws Exception {
        BLEBackgroundStore store = new BLEBackgroundStore(context);
        String blockedKey = kind == BLEBackgroundReadingMonitor.Kind.GLUCOSE ? "glucoseBlocked" : "thermometerBlocked";
        if (store.context.getSharedPreferences("ble-background-recovery", Context.MODE_PRIVATE).getBoolean(blockedKey, true)) return null;
        return BLEBackgroundReadingMonitor.valid(store.read(readingRecord(kind)));
    }

    private static String readingRecord(BLEBackgroundReadingMonitor.Kind kind) {
        return kind == BLEBackgroundReadingMonitor.Kind.GLUCOSE ? "empecs-glucose" : "jumper-thermometer";
    }

    static void saveReading(Context context, BLEBackgroundReadingMonitor.Kind kind, JSONObject options) throws Exception {
        BLEBackgroundStore store = new BLEBackgroundStore(context);
        String record = readingRecord(kind);
        String blockedKey = kind == BLEBackgroundReadingMonitor.Kind.GLUCOSE ? "glucoseBlocked" : "thermometerBlocked";
        if (options == null) {
            boolean blocked = store.context.getSharedPreferences("ble-background-recovery", Context.MODE_PRIVATE).edit().putBoolean(blockedKey, true).commit();
            new AtomicFile(new File(store.directory, record)).delete();
            if (!blocked) throw new IOException("Could not persist reading recovery revocation.");
        } else {
            store.write(record, options);
            if (!store.context.getSharedPreferences("ble-background-recovery", Context.MODE_PRIVATE).edit().putBoolean(blockedKey, false).commit())
                throw new IOException("Could not enable reading recovery storage.");
        }
    }
}

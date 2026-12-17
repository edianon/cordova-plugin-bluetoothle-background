package com.hme.bluetoothle.background;

import android.bluetooth.*;
import android.content.Context;
import android.os.Build;
import android.os.Handler;
import android.os.PowerManager;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Iterator;
import java.util.Locale;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.Executor;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import org.json.JSONArray;
import org.json.JSONObject;

/** One live-reading peripheral owned by the connected-device service. BLE state stays on the main loop. */
final class BLEBackgroundReadingMonitor {
    enum Kind {
        GLUCOSE("glucose", "Glucose", "Glucose meter", "empecs-glucose", "glucoseBlocked", 0x424c70),
        THERMOMETER("temperature", "Temperature", "Thermometer", "jumper-thermometer", "thermometerBlocked", 0x424c72),
        OXIMETER("oximeter", "Blood oxygen", "Pulse oximeter", "jumper-oximeter", "oximeterBlocked", 0x424c74);

        final String eventPrefix, readingName, deviceName, record, blockedKey;
        final int notificationId;

        Kind(String eventPrefix, String readingName, String deviceName, String record, String blockedKey, int notificationId) {
            this.eventPrefix = eventPrefix;
            this.readingName = readingName;
            this.deviceName = deviceName;
            this.record = record;
            this.blockedKey = blockedKey;
            this.notificationId = notificationId;
        }
    }
    interface Host {
        void event(String name, JSONObject details);
        void notification(boolean diagnostic, String title, String message);
        void oximeterStarted();
        void connectionNotification(boolean connected);
        void revoked();
    }

    private static final UUID MEASUREMENT_SERVICE = BLEBackgroundProtocol.uuid("1808");
    private static final UUID MEASUREMENT = BLEBackgroundProtocol.uuid("2A18");
    private static final UUID CLOCK = BLEBackgroundProtocol.uuid("2A08");
    private static final UUID DEVICE_INFORMATION = BLEBackgroundProtocol.uuid("180A");
    private static final UUID SERIAL = BLEBackgroundProtocol.uuid("2A25");
    private static final UUID CCCD = BLEBackgroundProtocol.uuid("2902");
    private static final UUID JUMPER_SERVICE = BLEBackgroundProtocol.uuid("FFF0");
    private static final UUID JUMPER_MEASUREMENT = BLEBackgroundProtocol.uuid("FFF3");
    private static final UUID JUMPER_LEGACY_SERVICE = UUID.fromString("cdeacb80-5235-4c07-8846-93a37ee6b86d");
    private static final UUID JUMPER_LEGACY_MEASUREMENT = UUID.fromString("cdeacb81-5235-4c07-8846-93a37ee6b86d");
    private final Kind kind;
    private final Context context;
    private final Handler main;
    private final Host host;
    private final PowerManager.WakeLock wakeLock;
    private final PowerManager.WakeLock oximeterWakeLock;
    private final Executor cancellations;
    private final ThreadPoolExecutor network = new ThreadPoolExecutor(1, 1, 30, TimeUnit.SECONDS, new ArrayBlockingQueue<>(4));
    private final Set<Upload> uploads = new HashSet<>();
    private final ArrayList<ReceivedPacket> pending = new ArrayList<>();
    private JSONObject options;
    private int generation;
    private boolean running, connected;
    private BluetoothGatt gatt;
    private BluetoothGattCharacteristic measurement, identity, clock;
    private String serial;
    private JSONObject oximeterCandidate;
    private final Runnable oximeterQuietPeriod = this::finishOximeterReading;

    private static final class ReceivedPacket {
        final byte[] bytes;
        final Instant time = Instant.now();
        final ZoneId zone = ZoneId.systemDefault();
        ReceivedPacket(byte[] bytes) { this.bytes = bytes; }
    }

    BLEBackgroundReadingMonitor(Kind kind, Context context, Handler main, Host host, PowerManager.WakeLock wakeLock, Executor cancellations) {
        this.kind = kind;
        this.context = context; this.main = main; this.host = host; this.wakeLock = wakeLock; this.cancellations = cancellations;
        if (kind == Kind.OXIMETER) {
            PowerManager power = context.getSystemService(PowerManager.class);
            oximeterWakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, context.getPackageName() + ":OximeterReading");
            oximeterWakeLock.setReferenceCounted(false);
        } else oximeterWakeLock = null;
    }

    static JSONObject valid(JSONObject options) {
        if (options == null || !BLEBackgroundRecovery.validSession(options.optJSONObject("session"), BLEBackgroundService.now()) ||
            !options.optString("deviceId").matches("(?i)([0-9a-f]{2}:){5}[0-9a-f]{2}") ||
            !BLEBackgroundReporting.validSerialPrefix(options)) return null;
        for (String key : Arrays.asList("patientId", "device", "readingType", "source")) if (options.optString(key).isEmpty()) return null;
        try {
            URI uri = new URI(options.getString("url"));
            if (!"https".equalsIgnoreCase(uri.getScheme()) || uri.getHost() == null || uri.getUserInfo() != null) return null;
            JSONObject headers = options.getJSONObject("headers");
            boolean authenticated = false;
            for (Iterator<String> keys = headers.keys(); keys.hasNext();) {
                String key = keys.next();
                Object value = headers.get(key);
                if (!(value instanceof String) || ((String) value).matches("(?s).*[\\r\\n].*")) return null;
                if ("x-auth-token".equalsIgnoreCase(key) && !((String) value).isEmpty()) authenticated = true;
            }
            return authenticated ? options : null;
        } catch (Exception invalid) { return null; }
    }

    static boolean matchesCredential(JSONObject options, String token) {
        JSONObject headers = options.optJSONObject("headers");
        if (headers == null || token.isEmpty()) return false;
        for (Iterator<String> keys = headers.keys(); keys.hasNext();) {
            String key = keys.next();
            if ("x-auth-token".equalsIgnoreCase(key) && token.equals(headers.optString(key))) return true;
        }
        return false;
    }

    private boolean authorized() { return options != null && expiry(options) > BLEBackgroundService.now(); }
    private static double expiry(JSONObject options) { return options.optJSONObject("session").optDouble("expiresAt"); }
    boolean armed() { return authorized(); }
    boolean ownsBluetooth() { return running || gatt != null; }

    void configure(JSONObject next) {
        if (options != null && next != null && options.toString().equals(next.toString())) return;
        options = next;
        generation++;
        cancelOximeterReading();
        for (Upload job : uploads) job.cancel();
        uploads.clear();
        if (next == null) suspend();
        else checkExpiry(next);
    }

    private void checkExpiry(JSONObject expected) {
        long delay = Math.max(1, (long)((expiry(expected) - BLEBackgroundService.now()) * 1000));
        main.postDelayed(() -> {
            if (options != expected) return;
            if (authorized()) checkExpiry(expected); else revoke();
        }, Math.min(delay, 60000));
    }

    private void revoke() {
        try { BLEBackgroundStore.saveReading(context, kind, null); }
        catch (Exception error) { event("recovery_clear_failed"); }
        configure(null);
        host.revoked();
    }

    void activate() { if (authorized()) { running = true; connect(); } }
    void adapterChanged(boolean available) {
        if (!running) return;
        if (available) connect(); else close();
    }

    private void connect() {
        if (!running || !authorized() || gatt != null) return;
        try {
            BluetoothManager manager = context.getSystemService(BluetoothManager.class);
            if (manager == null || manager.getAdapter() == null || !manager.getAdapter().isEnabled()) return;
            BluetoothDevice device = manager.getAdapter().getRemoteDevice(options.getString("deviceId"));
            // The meter may remain off until testing starts. Leave a pending connection across idle time.
            gatt = device.connectGatt(context, true, callbacks, BluetoothDevice.TRANSPORT_LE);
            if (gatt == null) disconnected();
        } catch (Exception error) { disconnected(); }
    }

    private boolean close() {
        cancelOximeterReading();
        if (gatt != null) {
            try { gatt.disconnect(); } catch (RuntimeException ignored) { }
            try { gatt.close(); } catch (RuntimeException error) { event("teardown_failed"); return false; }
            gatt = null;
        }
        updateConnection(false);
        measurement = null; identity = null; clock = null; serial = null; pending.clear();
        return true;
    }

    boolean suspend() { running = false; return close(); }
    void destroy() {
        configure(null);
        network.shutdownNow();
    }

    private void disconnected() {
        if (!close()) return;
        event("disconnected");
        int revision = generation;
        main.postDelayed(() -> { if (revision == generation) connect(); }, 3000);
    }

    private void updateConnection(boolean state) {
        if (connected == state) return;
        connected = state;
        if (running && authorized() && options.optBoolean("notifyConnection", true)) host.connectionNotification(state);
    }

    private final BluetoothGattCallback callbacks = new BluetoothGattCallback() {
        @Override public void onConnectionStateChange(BluetoothGatt connection, int status, int state) { main.post(() -> {
            if (!current(connection)) return;
            if (status != BluetoothGatt.GATT_SUCCESS || state == BluetoothProfile.STATE_DISCONNECTED) disconnected();
            else if (state == BluetoothProfile.STATE_CONNECTED && !connected) {
                updateConnection(true);
                gattOperation(connection, connection::discoverServices);
                main.postDelayed(() -> { if (current(connection) && serial == null) disconnected(); }, 15000);
            }
        }); }

        @Override public void onServicesDiscovered(BluetoothGatt connection, int status) { main.post(() -> {
            if (!current(connection)) return;
            if (status != BluetoothGatt.GATT_SUCCESS) { disconnected(); return; }
            gattOperation(connection, () -> prepareConnection(connection));
        }); }

        @Override public void onCharacteristicWrite(BluetoothGatt connection, BluetoothGattCharacteristic characteristic, int status) { main.post(() -> {
            if (!current(connection) || characteristic != clock) return;
            clock = null;
            event(status == BluetoothGatt.GATT_SUCCESS ? "clock_set" : "clock_write_failed");
            gattOperation(connection, () -> subscribe(connection));
        }); }

        @Override public void onDescriptorWrite(BluetoothGatt connection, BluetoothGattDescriptor descriptor, int status) { main.post(() -> {
            if (!current(connection) || descriptor.getCharacteristic() != measurement || !CCCD.equals(descriptor.getUuid())) return;
            if (status != BluetoothGatt.GATT_SUCCESS) { disconnected(); return; }
            event("notifications_enabled");
            if (kind != Kind.GLUCOSE) {
                String prefix = kind == Kind.THERMOMETER ? "jtm" : "jpo";
                serial = prefix + options.optString("deviceId").replace(":", "").toLowerCase(Locale.ROOT);
                uploadPending();
            } else gattOperation(connection, () -> connection.readCharacteristic(identity));
        }); }

        @Override public void onCharacteristicRead(BluetoothGatt connection, BluetoothGattCharacteristic characteristic, int status) {
            byte[] value = characteristic.getValue();
            serialRead(connection, characteristic, status, value == null ? null : value.clone());
        }
        @Override public void onCharacteristicRead(BluetoothGatt connection, BluetoothGattCharacteristic characteristic, byte[] value, int status) {
            serialRead(connection, characteristic, status, value == null ? null : value.clone());
        }
        @Override public void onCharacteristicChanged(BluetoothGatt connection, BluetoothGattCharacteristic characteristic) {
            byte[] value = characteristic.getValue();
            if (value != null) receive(connection, characteristic, value.clone());
        }
        @Override public void onCharacteristicChanged(BluetoothGatt connection, BluetoothGattCharacteristic characteristic, byte[] value) {
            if (value != null) receive(connection, characteristic, value.clone());
        }
    };

    private boolean current(BluetoothGatt connection) { return connection == gatt && running && authorized(); }

    private void gattOperation(BluetoothGatt connection, java.util.function.BooleanSupplier operation) {
        try { if (!operation.getAsBoolean()) disconnected(); }
        catch (RuntimeException error) { if (current(connection)) disconnected(); }
    }

    private boolean prepareConnection(BluetoothGatt connection) {
        if (kind != Kind.GLUCOSE) {
            if (kind == Kind.THERMOMETER) {
                BluetoothGattService service = connection.getService(JUMPER_SERVICE);
                if (service != null) measurement = service.getCharacteristic(JUMPER_MEASUREMENT);
            }
            if (measurement == null) {
                BluetoothGattService service = connection.getService(JUMPER_LEGACY_SERVICE);
                if (service != null) measurement = service.getCharacteristic(JUMPER_LEGACY_MEASUREMENT);
            }
            return measurement != null && subscribe(connection);
        }
        BluetoothGattService glucose = connection.getService(MEASUREMENT_SERVICE);
        BluetoothGattService information = connection.getService(DEVICE_INFORMATION);
        if (glucose == null || information == null) return false;
        measurement = glucose.getCharacteristic(MEASUREMENT);
        identity = information.getCharacteristic(SERIAL);
        if (measurement == null || identity == null) return false;
        clock = glucose.getCharacteristic(CLOCK);
        if (clock == null || (clock.getProperties() & BluetoothGattCharacteristic.PROPERTY_WRITE) == 0) {
            clock = null;
            event("clock_not_writable");
        } else {
            byte[] bytes = BLEBackgroundGlucose.clockPacket(LocalDateTime.now());
            try {
                if (Build.VERSION.SDK_INT >= 33) {
                    if (connection.writeCharacteristic(clock, bytes, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT) == BluetoothStatusCodes.SUCCESS) return true;
                } else {
                    clock.setWriteType(BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT);
                    clock.setValue(bytes);
                    if (connection.writeCharacteristic(clock)) return true;
                }
            } catch (RuntimeException ignored) { }
            clock = null;
            event("clock_write_failed");
        }
        return subscribe(connection);
    }

    private boolean subscribe(BluetoothGatt connection) {
        BluetoothGattDescriptor descriptor = measurement.getDescriptor(CCCD);
        int properties = measurement.getProperties();
        byte[] enable;
        if ((properties & BluetoothGattCharacteristic.PROPERTY_INDICATE) != 0) enable = BluetoothGattDescriptor.ENABLE_INDICATION_VALUE;
        else if ((properties & BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0) enable = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE;
        else return false;
        if (descriptor == null || !connection.setCharacteristicNotification(measurement, true)) return false;
        if (Build.VERSION.SDK_INT >= 33) return connection.writeDescriptor(descriptor, enable) == BluetoothStatusCodes.SUCCESS;
        descriptor.setValue(enable);
        return connection.writeDescriptor(descriptor);
    }

    private void serialRead(BluetoothGatt connection, BluetoothGattCharacteristic characteristic, int status, byte[] bytes) { main.post(() -> {
        if (!current(connection) || characteristic != identity) return;
        serial = status == BluetoothGatt.GATT_SUCCESS ? BLEBackgroundGlucose.serial(bytes) : null;
        if (serial == null) { event("serial_unavailable"); disconnected(); return; }
        uploadPending();
    }); }

    private void uploadPending() {
        for (ReceivedPacket packet : pending) process(packet);
        pending.clear();
    }

    private void receive(BluetoothGatt connection, BluetoothGattCharacteristic characteristic, byte[] bytes) {
        if (kind == Kind.GLUCOSE && (bytes.length < 15 || bytes[1] != 0)) return;
        if (kind == Kind.THERMOMETER && bytes.length != 5) return;
        if (kind == Kind.OXIMETER && (bytes.length < 3 || (bytes[0] & 255) != 0x81)) return;
        ReceivedPacket packet = new ReceivedPacket(bytes);
        main.post(() -> {
            if (!current(connection) || characteristic != measurement) return;
            if (serial != null) process(packet);
            else if (pending.size() < 4) pending.add(packet);
        });
    }

    private String eventName(String name) { return kind.eventPrefix + "_" + name; }
    private void event(String name) { host.event(eventName(name), new JSONObject()); }

    private void process(ReceivedPacket packet) {
        try {
            switch (kind) {
                case GLUCOSE:
                    upload(BLEBackgroundGlucose.reading(packet.bytes, serial, options, packet.zone));
                    break;
                case THERMOMETER:
                    upload(BLEBackgroundTemperature.reading(packet.bytes, serial, options, packet.time, packet.zone));
                    break;
                case OXIMETER:
                    updateOximeterReading(BLEBackgroundOximeter.reading(packet.bytes, serial, options, packet.time, packet.zone));
                    break;
            }
        } catch (Exception error) { event("upload_failed"); }
    }

    private void updateOximeterReading(JSONObject reading) {
        if (oximeterCandidate == null) {
            if (reading == null) return;
            event("reading_started");
            if (options.optBoolean("notifyStarted", true)) host.oximeterStarted();
        }
        if (reading != null) oximeterCandidate = reading;
        oximeterWakeLock.acquire(5000);
        main.removeCallbacks(oximeterQuietPeriod);
        main.postDelayed(oximeterQuietPeriod, 2000);
    }

    private void finishOximeterReading() {
        JSONObject reading = oximeterCandidate;
        cancelOximeterReading();
        if (running && authorized()) upload(reading);
    }

    private void cancelOximeterReading() {
        if (oximeterCandidate == null) return;
        oximeterCandidate = null;
        main.removeCallbacks(oximeterQuietPeriod);
        if (oximeterWakeLock.isHeld()) oximeterWakeLock.release();
    }

    private void upload(JSONObject reading) {
        if (reading == null) return;
        try {
            event("received");
            if (options.optBoolean("notifyReceived")) {
                String message = "The " + kind.deviceName.toLowerCase(Locale.ROOT) + " sent a live reading.";
                if (kind == Kind.GLUCOSE) message = "EMPECS sent a live reading.";
                host.notification(true, kind.readingName + " reading received", message);
            }
            if (uploads.size() >= 4) { event("upload_busy"); return; }
            reading.put("serial", BLEBackgroundReporting.serialForUpload(reading.getString("serial"), options));
            byte[] body = new JSONObject().put("readings", new JSONArray().put(reading)).toString().getBytes(StandardCharsets.UTF_8);
            Upload upload = new Upload(options, body);
            uploads.add(upload);
            if (wakeLock != null) wakeLock.acquire(35000);
            network.execute(upload);
        } catch (Exception error) { event("upload_failed"); }
    }

    private final class Upload implements Runnable {
        final JSONObject configuration;
        final byte[] body;
        volatile boolean cancelled;
        volatile HttpURLConnection connection;
        Upload(JSONObject configuration, byte[] body) { this.configuration = configuration; this.body = body; }

        void cancel() {
            cancelled = true;
            network.remove(this);
            HttpURLConnection opened = connection;
            if (opened != null) cancellations.execute(opened::disconnect);
        }

        @Override public void run() {
            if (cancelled || expiry(configuration) <= BLEBackgroundService.now()) { main.post(() -> uploads.remove(this)); return; }
            int status = 0;
            BLEBackgroundGlucose.Delivery result = BLEBackgroundGlucose.Delivery.FAILED;
            try {
                connection = BLEBackgroundReporting.request(configuration, body, url -> (HttpURLConnection) url.openConnection());
                if (cancelled || expiry(configuration) <= BLEBackgroundService.now()) return;
                BLEBackgroundReporting.writeBody(connection, body);
                status = connection.getResponseCode();
                try (InputStream response = status >= 400 ? connection.getErrorStream() : connection.getInputStream()) {
                    result = BLEBackgroundGlucose.delivery(status, responseText(response));
                }
            } catch (Exception ignored) {
                // The POST outcome is unknown after a transport failure. The meter may replay it later.
            } finally {
                if (connection != null) connection.disconnect();
                int code = status;
                BLEBackgroundGlucose.Delivery delivery = result;
                main.post(() -> complete(code, delivery));
            }
        }

        void complete(int status, BLEBackgroundGlucose.Delivery result) {
            uploads.remove(this);
            if (cancelled || options != configuration || !authorized()) return;
            String name = result == BLEBackgroundGlucose.Delivery.DUPLICATE ? "upload_duplicate" :
                result == BLEBackgroundGlucose.Delivery.SAVED ? "uploaded" : "upload_failed";
            host.event(eventName(name), BLEBackgroundProtocol.object("status", status));
            if (result == BLEBackgroundGlucose.Delivery.SAVED && configuration.optBoolean("notifyUpload")) {
                host.notification(false, kind.readingName + " reading uploaded",
                    "A new " + kind.readingName.toLowerCase(Locale.ROOT) + " reading has been uploaded.");
            }
            if (result == BLEBackgroundGlucose.Delivery.FAILED && (status == 401 || status == 403)) revoke();
        }
    }

    private static String responseText(InputStream stream) throws Exception {
        if (stream == null) return "";
        ByteArrayOutputStream response = new ByteArrayOutputStream();
        byte[] bytes = new byte[4096];
        int count;
        while ((count = stream.read(bytes)) != -1) {
            if (response.size() + count > 1048576) throw new IllegalArgumentException("Reading response too large.");
            response.write(bytes, 0, count);
        }
        return response.toString("UTF-8");
    }
}

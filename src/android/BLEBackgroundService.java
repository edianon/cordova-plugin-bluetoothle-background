package com.hme.bluetoothle.background;

import android.Manifest;
import android.app.*;
import android.bluetooth.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.os.*;
import android.security.NetworkSecurityPolicy;
import org.json.JSONObject;
import org.json.JSONArray;
import android.util.Log;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.time.ZoneId;
import java.net.HttpURLConnection;
import java.time.Instant;
import java.util.*;
import java.util.concurrent.*;

/** One connectedDevice foreground service; recovery never depends on a WebView. Main-loop BLE state. */
public final class BLEBackgroundService extends Service {
    public static final String RECOVER = "com.hme.bluetoothle.background.RECOVER";
    static BLEBackgroundService instance;
    public boolean restored;
    private BLEBackgroundRecovery recovery;
    private final Map<BLEBackgroundReadingMonitor.Kind, BLEBackgroundReadingMonitor> readingMonitors =
        new EnumMap<>(BLEBackgroundReadingMonitor.Kind.class);
    private BLEBackgroundHistory history;
    private BluetoothGattCharacteristic identityCharacteristic;
    private BLEBackgroundProtocol.Done identityCompletion;
    private int lifetime;
    private boolean identityRequested;
    private int notificationsBeforeIdentity;
    public interface Events { void record(String name, JSONObject details); String appState(); }
    public final class LocalBinder extends Binder { BLEBackgroundService service() { return BLEBackgroundService.this; } }
    private static final String CHANNEL = "bluetoothle_background";
    private static final String UPLOAD_CHANNEL = "bluetoothle_background_uploads";
    private static final String WATCH_DIAGNOSTICS_CHANNEL = "bluetoothle_background_watch_diagnostics";
    private static final int NOTIFICATION = 0x424c45;
    private static final int UPLOAD_NOTIFICATION = 0x424c50;
    private static final int WATCH_DIAGNOSTIC_NOTIFICATION = 0x424c60;
    private static final UUID CCCD = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
    private final Handler main = new Handler(Looper.getMainLooper());
    private final List<BLEBackgroundProtocol.Done> stopWaiters = new ArrayList<>();
    private final ThreadPoolExecutor network = new ThreadPoolExecutor(2, 2, 30, TimeUnit.SECONDS, new ArrayBlockingQueue<>(32));
    private final ThreadPoolExecutor cancellations = new ThreadPoolExecutor(0, 1, 30, TimeUnit.SECONDS,
        new ArrayBlockingQueue<>(32), new ThreadPoolExecutor.DiscardPolicy());
    private final Set<HttpJob> httpJobs = new HashSet<>();
    private JSONObject configuration;
    private boolean watchRevoked;
    private BLEBackgroundProtocol protocol;
    private Events events;
    private BluetoothGatt gatt;
    private BluetoothGattCharacteristic notifyCharacteristic, writeCharacteristic;
    private BLEBackgroundProtocol.Done writeCompletion;
    private boolean running, stopping;
    public boolean monitoring;
    public String startupError;
    private int failures;
    private PowerManager.WakeLock wakeLock;

    @Override public void onCreate() {
        super.onCreate(); instance = this;
        try {
            recovery = BLEBackgroundStore.recovery(this);
            NotificationManager manager = getSystemService(NotificationManager.class);
            manager.createNotificationChannel(new NotificationChannel(CHANNEL, "Background Bluetooth", NotificationManager.IMPORTANCE_LOW));
            Notification notification = notification(null);
            if (Build.VERSION.SDK_INT >= 29) startForeground(NOTIFICATION, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE);
            else startForeground(NOTIFICATION, notification);
            PowerManager power = getSystemService(PowerManager.class);
            wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, getPackageName() + ":BluetoothLEBackground");
            wakeLock.setReferenceCounted(false);
            for (BLEBackgroundReadingMonitor.Kind kind : BLEBackgroundReadingMonitor.Kind.values()) installReadingMonitor(kind);
            IntentFilter filter = new IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED);
            if (Build.VERSION.SDK_INT >= 33) registerReceiver(adapterChanges, filter, Context.RECEIVER_EXPORTED);
            else registerReceiver(adapterChanges, filter);
        } catch (Exception error) { startupError = "Could not start connected-device service: " + error.getClass().getSimpleName(); stopSelf(); }
    }

    private void installReadingMonitor(BLEBackgroundReadingMonitor.Kind kind) {
        boolean glucose = kind == BLEBackgroundReadingMonitor.Kind.GLUCOSE;
        String channel = "bluetoothle_background_" + kind.eventPrefix;
        String device = kind.deviceName;
        int notificationId = kind.notificationId;
        BLEBackgroundReadingMonitor monitor = new BLEBackgroundReadingMonitor(kind, this, main, new BLEBackgroundReadingMonitor.Host() {
            @Override public void event(String name, JSONObject details) { record(name, details); }
            @Override public void notification(boolean diagnostic, String title, String message) {
                postLocalNotification(diagnostic ? channel + "_test" : channel,
                    kind.readingName + (diagnostic ? " diagnostics" : " uploads"), notificationId, UUID.randomUUID().toString(),
                    BLEBackgroundProtocol.object("title", title, "body", message));
            }
            @Override public void oximeterStarted() {
                postLocalNotification(channel + "_started", "Pulse oximeter reading started", notificationId + 2, UUID.randomUUID().toString(),
                    BLEBackgroundProtocol.object("title", "Pulse oximeter reading started",
                        "body", "Your reading will be uploaded after you remove your finger from the pulse oximeter."));
            }
            @Override public void connectionNotification(boolean connected) {
                String title = device + (connected ? " connected" : " disconnected");
                String name = glucose ? "EMPECS" : "The " + device.toLowerCase(Locale.ROOT);
                String message = connected ? name + " is connected over Bluetooth." : name + " Bluetooth connection ended.";
                postLocalNotification(channel + "_connection", device + " connection", notificationId + 1,
                    UUID.randomUUID().toString(), BLEBackgroundProtocol.object("title", title, "body", message));
            }
            @Override public void revoked() { if (!watchArmed() && !readingArmed() && !readingOwnsBluetooth()) stopSelf(); }
        }, wakeLock, cancellations);
        readingMonitors.put(kind, monitor);
        try { monitor.configure(BLEBackgroundStore.reading(this, kind)); }
        catch (Exception error) { record(kind.eventPrefix + "_recovery_unavailable", new JSONObject()); }
    }
    private Notification notification(JSONObject config) {
        JSONObject options = config == null ? null : config.optJSONObject("android");
        String title = options == null ? "Background Bluetooth" : options.optString("notificationTitle", "Background Bluetooth");
        String text = options == null ? "Bluetooth monitoring is enabled" : options.optString("notificationText", "Bluetooth monitoring is enabled");
        Notification.Builder builder = new Notification.Builder(this, CHANNEL)
            .setSmallIcon(getResources().getIdentifier("ble_background_notification", "drawable", getPackageName()))
            .setContentTitle(title).setContentText(text).setOngoing(true).setCategory(Notification.CATEGORY_SERVICE)
            .setShowWhen(false).setOnlyAlertOnce(true);
        Intent launch = getPackageManager().getLaunchIntentForPackage(getPackageName());
        if (launch != null) builder.setContentIntent(PendingIntent.getActivity(this, 0, launch, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
        return builder.build();
    }
    @Override public IBinder onBind(Intent intent) { return new LocalBinder(); }
    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if (startupError != null) return START_NOT_STICKY;
        if (intent == null || RECOVER.equals(intent.getAction())) {
            if (!recovery.active(now()) && !readingArmed()) { revoke(); stopSelf(); return START_NOT_STICKY; }
            try {
                if (configuration == null && recovery.active(now())) { configure(recovery.configuration(), null); restored = true; }
                // A boot delivery must never reclaim a foreground page's BLE ownership.
                if (events == null && !running) activate();
            } catch (Exception error) { revoke(); if (!readingArmed()) return START_NOT_STICKY; else if (events == null) activate(false); }
        }
        // START_STICKY only requests OS restart. The encrypted state/boot path provide recovery policy.
        return recovery.active(now()) || readingArmed() ? START_STICKY : START_NOT_STICKY;
    }
    static double now() { return System.currentTimeMillis() / 1000.0; }
    public JSONObject configuration() { return configuration; }
    public boolean ownsBluetooth() { return running || stopping || gatt != null || readingOwnsBluetooth(); }
    boolean readingArmed() { return readingMonitors.values().stream().anyMatch(BLEBackgroundReadingMonitor::armed); }
    private boolean readingOwnsBluetooth() { return readingMonitors.values().stream().anyMatch(BLEBackgroundReadingMonitor::ownsBluetooth); }
    void configureReading(BLEBackgroundReadingMonitor.Kind kind, JSONObject options) { readingMonitors.get(kind).configure(options); }
    private boolean watchArmed() { return configuration != null && authorized(); }
    public void attach(Events sink) { events = sink; }
    public void detach(Events sink) { if (events == sink) events = null; }
    private boolean authorized() { return !watchRevoked && configuration != null && (!configuration.has("restoration") || recovery.active(now())); }
    public void revoke() {
        watchRevoked = true;
        try { recovery.revoke(); } catch (Exception error) { record("recovery_clear_failed", new JSONObject()); }
        lifetime++;
        if (history != null) history.cancel(); history = null;
        for (HttpJob job : new ArrayList<>(httpJobs)) job.cancel("Recovery revoked.");
        suspendWatch(error -> { if (error == null && !readingArmed() && !readingOwnsBluetooth()) stopSelf(); });
    }
    public void refreshExpiry() {
        if (configuration == null || !configuration.has("restoration")) return;
        if (!authorized()) {
            if (running || recovery.snapshot().optBoolean("armed")) revoke();
            return;
        }
        int revision = ++lifetime;
        long delay = Math.max(1, (long)((Math.min(configuration.optJSONObject("restoration").optDouble("expiresAt"),
            recovery.session() == null ? 0 : recovery.session().optDouble("expiresAt")) - now()) * 1000));
        main.postDelayed(() -> {
            if (revision != lifetime) return;
            if (!authorized()) { record("recovery_expired", new JSONObject()); revoke(); }
            else refreshExpiry();
        }, Math.min(delay, 60000));
    }
    public void configure(JSONObject options, Events sink) throws Exception {
        if (running || gatt != null || stopping) throw new IllegalStateException("Suspend native ownership before configuring.");
        configuration = BLEBackgroundProtocol.validate(options); events = sink;
        watchRevoked = false;
        JSONObject configured = configuration;
        protocol = new BLEBackgroundProtocol(configuration, new BLEBackgroundProtocol.Host() {
            @Override public void event(String name, JSONObject details) { record(name, details); }
            @Override public void write(byte[] bytes, int timeout, BLEBackgroundProtocol.Done done) { writeAck(bytes, timeout, done); }
            @Override public void deliver(JSONObject incident, BLEBackgroundProtocol.Done done) {
                postIncident(configured.optJSONObject("reporting"), incident, (error, status, response) -> {
                    done.complete(error);
                    if (configuration != configured || !running || stopping || !authorized()) return;
                    JSONObject notifications = recovery.localNotifications(now());
                    if (notifications == null) return;
                    JSONObject message = null;
                    if (status == 503) message = notifications.optJSONObject("incidentDeliveryUnavailable");
                    else if (error == null && status >= 200 && status < 300) message = notifications.optJSONObject("incidentDelivery");
                    if (message != null) postLocalNotification(UPLOAD_CHANNEL, "Watch data uploads",
                        UPLOAD_NOTIFICATION, incident.optString("incidentId"), message);
                });
            }
        });
        if (configuration.has("restoration")) {
            protocol.restoreIncidents(recovery.snapshot().optJSONObject("incidents"));
            protocol.persistence = incidents -> recovery.saveIncidents(incidents, now());
        }
        protocol.validatedFrame = bytes -> {
            if (!authorized()) return;
            if (history != null) history.receive(bytes);
            else {
                int changed = BLEBackgroundHistory.notificationKind(bytes);
                if (changed == BLEBackgroundHistory.STEPS) {
                    JSONObject historyOptions = recovery.history(now());
                    if (historyOptions == null || historyOptions.optJSONObject("steps") == null) {
                        stepsDiagnostic("queue", "Background step upload is not configured.", 0);
                    } else if (identityRequested && identityCharacteristic == null) {
                        stepsDiagnostic("queue", "The watch identity could not be read.", 0);
                    } else {
                        stepsDiagnostic("queue", null, 0);
                    }
                }
                notificationsBeforeIdentity |= changed;
            }
        };
        protocol.receivedFrame = this::observeWatchNotification;
        refreshExpiry();
        getSystemService(NotificationManager.class).notify(NOTIFICATION, notification(configuration));
    }
    private void record(String name, JSONObject details) {
        // Only matched incidents / bounded ACK retries need a CPU allowance; unrelated notifications do not hold it.
        if (("notification_received".equals(name) || "acknowledgement_queued".equals(name)) && wakeLock != null) wakeLock.acquire(35000);
        if (events != null) events.record(name, details);
        else Log.i("BLEBackground", "event=" + name + " state=background");
    }
    private BluetoothAdapter adapter() { BluetoothManager manager = getSystemService(BluetoothManager.class); return manager == null ? null : manager.getAdapter(); }
    private boolean canConnect() { return Build.VERSION.SDK_INT < 31 || checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED; }
    public void activate() { activate(true); }
    public void activate(boolean includeWatch) {
        for (BLEBackgroundReadingMonitor monitor : readingMonitors.values()) monitor.activate();
        if (!includeWatch || protocol == null || stopping || running || !authorized()) return;
        running = true; failures = 0; refreshExpiry(); connect();
    }
    private void connect() {
        if (!running || stopping || gatt != null || !authorized()) return;
        try {
            if (!canConnect() || adapter() == null || !adapter().isEnabled()) { record("bluetooth_unavailable", new JSONObject()); return; }
            record("device_connecting", new JSONObject());
            BluetoothGatt next = adapter().getRemoteDevice(configuration.optString("deviceId")).connectGatt(this, false, callbacks, BluetoothDevice.TRANSPORT_LE);
            if (next == null) { connectionFailed("connectGatt returned no connection."); return; }
            gatt = next;
            main.postDelayed(() -> { if (gatt == next && !monitoring && !stopping) connectionFailed("Connection/subscription timed out."); }, 15000);
        } catch (RuntimeException error) { connectionFailed("Bluetooth connection failed: " + error.getClass().getSimpleName()); }
    }
    private void connectionFailed(String error) {
        record("gatt_failed", BLEBackgroundProtocol.object("error", error));
        try { closeGatt(error); } catch (RuntimeException failure) { record("teardown_failed", BLEBackgroundProtocol.object("error", "Could not close GATT.")); return; }
        if (stopping) { finishStop(null); return; }
        failures++;
        if (running && failures < configuration.optInt("maxConnectionFailures", 3)) main.postDelayed(this::connect, 2000);
        else if (running && authorized()) {
            record("connection_retry_limit", new JSONObject());
            // Keep an enabled listener recoverable after a watch comes back into range.
            // This is GATT reconnection, not a periodic process-waking scan or alarm.
            main.postDelayed(() -> { if (running && !stopping && gatt == null && authorized()) { failures = 0; connect(); } }, 60000);
        }
    }
    private void closeGatt(String error) {
        BluetoothGatt previous = gatt;
        // close() disposes the client before any queued ACK may advance or ownership is released.
        if (previous != null) previous.close();
        gatt = null; monitoring = false; notifyCharacteristic = null; writeCharacteristic = null;
        if (history != null) history.cancel(); history = null;
        cancelStepRequests();
        identityCharacteristic = null; identityRequested = false;
        notificationsBeforeIdentity = 0;
        BLEBackgroundProtocol.Done identityDone = identityCompletion; identityCompletion = null;
        if (identityDone != null) identityDone.complete(error);
        if (protocol != null) protocol.resetStream();
        BLEBackgroundProtocol.Done done = writeCompletion; writeCompletion = null;
        if (done != null) done.complete(error);
    }
    public void suspend(BLEBackgroundProtocol.Done done) {
        boolean released = true;
        for (BLEBackgroundReadingMonitor monitor : readingMonitors.values()) released &= monitor.suspend();
        String readerError = released ? null : "Could not close a background reading GATT client.";
        suspendWatch(error -> done.complete(error == null ? readerError : error));
    }
    private void suspendWatch(BLEBackgroundProtocol.Done done) {
        running = false;
        if (history != null) history.cancel(); history = null;
        cancelStepRequests();
        stopWaiters.add(done);
        if (stopping) return;
        stopping = true;
        if (gatt == null) { finishStop(null); return; }
        BluetoothGatt previous = gatt;
        try {
            previous.disconnect();
            main.postDelayed(() -> {
                if (!stopping || gatt != previous) return;
                try { closeGatt("Monitoring suspended."); finishStop(null); }
                catch (RuntimeException error) { finishStop("Native GATT close failed. Retry suspend before foreground BLE."); }
            }, 5000);
        } catch (RuntimeException error) {
            try { closeGatt("Monitoring suspended."); finishStop(null); }
            catch (RuntimeException failure) { finishStop("Native GATT close failed. Retry suspend before foreground BLE."); }
        }
    }
    private void finishStop(String error) {
        stopping = false;
        record("background_monitor_stopped", error == null ? new JSONObject() : BLEBackgroundProtocol.object("error", error));
        List<BLEBackgroundProtocol.Done> callbacks = new ArrayList<>(stopWaiters); stopWaiters.clear();
        for (BLEBackgroundProtocol.Done callback : callbacks) callback.complete(error);
    }
    private void writeAck(byte[] bytes, int timeout, BLEBackgroundProtocol.Done done) {
        if (!running || stopping || !monitoring || gatt == null || writeCharacteristic == null || !authorized()) { done.complete("Notifications are not ready."); return; }
        if (writeCompletion != null) { done.complete("Another native GATT write is pending."); return; }
        if (wakeLock != null) wakeLock.acquire(35000);
        BluetoothGatt current = gatt; writeCompletion = done;
        try {
            boolean accepted;
            if (Build.VERSION.SDK_INT >= 33) accepted = current.writeCharacteristic(writeCharacteristic, bytes, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT) == BluetoothStatusCodes.SUCCESS;
            else { writeCharacteristic.setWriteType(BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT); writeCharacteristic.setValue(bytes); accepted = current.writeCharacteristic(writeCharacteristic); }
            if (!accepted) { connectionFailed("Acknowledgement write was rejected."); return; }
            main.postDelayed(() -> {
                if (gatt == current && writeCompletion == done) connectionFailed("Acknowledgement write timed out; connection retired before retry.");
            }, timeout);
        } catch (RuntimeException error) { connectionFailed("Acknowledgement write failed: " + error.getClass().getSimpleName()); }
    }
    private boolean current(BluetoothGatt value) { return value == gatt; }
    private final BluetoothGattCallback callbacks = new BluetoothGattCallback() {
        @Override public void onConnectionStateChange(BluetoothGatt value, int status, int state) { main.post(() -> {
            if (!current(value)) return;
            if (stopping && state == BluetoothProfile.STATE_DISCONNECTED) {
                try { closeGatt("Monitoring suspended."); finishStop(null); } catch (RuntimeException error) { finishStop("Could not close native GATT."); } return;
            }
            if (!running || stopping) return;
            if (status != BluetoothGatt.GATT_SUCCESS || state == BluetoothProfile.STATE_DISCONNECTED) { record("device_disconnected", BLEBackgroundProtocol.object("status", status)); connectionFailed("GATT disconnected (status " + status + ")."); return; }
            if (state == BluetoothProfile.STATE_CONNECTED) {
                record("device_connected", new JSONObject());
                try { if (!value.discoverServices()) connectionFailed("Service discovery rejected."); }
                catch (RuntimeException error) { connectionFailed("Service discovery unavailable."); }
            }
        }); }
        @Override public void onServicesDiscovered(BluetoothGatt value, int status) { main.post(() -> {
            if (!current(value) || !running || stopping) return;
            try {
                BluetoothGattService service = value.getService(BLEBackgroundProtocol.uuid(configuration.optString("serviceUuid")));
                if (status != BluetoothGatt.GATT_SUCCESS || service == null) { connectionFailed("Configured service not found."); return; }
                notifyCharacteristic = service.getCharacteristic(BLEBackgroundProtocol.uuid(configuration.optString("notifyCharacteristicUuid")));
                writeCharacteristic = service.getCharacteristic(BLEBackgroundProtocol.uuid(configuration.optString("writeCharacteristicUuid")));
                if (notifyCharacteristic == null || writeCharacteristic == null || (writeCharacteristic.getProperties() & BluetoothGattCharacteristic.PROPERTY_WRITE) == 0) { connectionFailed("Configured characteristics require notifications and Write with response."); return; }
                int properties = notifyCharacteristic.getProperties();
                byte[] enable = (properties & BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0 ? BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE : BluetoothGattDescriptor.ENABLE_INDICATION_VALUE;
                BluetoothGattDescriptor descriptor = notifyCharacteristic.getDescriptor(CCCD);
                if ((properties & (BluetoothGattCharacteristic.PROPERTY_NOTIFY | BluetoothGattCharacteristic.PROPERTY_INDICATE)) == 0 || descriptor == null || !value.setCharacteristicNotification(notifyCharacteristic, true)) { connectionFailed("Cannot enable notifications."); return; }
                boolean accepted;
                if (Build.VERSION.SDK_INT >= 33) accepted = value.writeDescriptor(descriptor, enable) == BluetoothStatusCodes.SUCCESS;
                else { descriptor.setValue(enable); accepted = value.writeDescriptor(descriptor); }
                if (!accepted) connectionFailed("Subscription write rejected.");
            } catch (RuntimeException error) { connectionFailed("Service/subscription setup failed: " + error.getClass().getSimpleName()); }
        }); }
        @Override public void onDescriptorWrite(BluetoothGatt value, BluetoothGattDescriptor descriptor, int status) { main.post(() -> {
            if (!current(value) || !running || stopping || descriptor.getCharacteristic() != notifyCharacteristic || !CCCD.equals(descriptor.getUuid())) return;
            if (status != BluetoothGatt.GATT_SUCCESS) { connectionFailed("Subscription failed (status " + status + ")."); return; }
            monitoring = true; failures = 0; record("notifications_enabled", new JSONObject());
            startHistoryIdentity(value);
        }); }
        @Override public void onCharacteristicRead(BluetoothGatt value, BluetoothGattCharacteristic characteristic, int status) {
            byte[] bytes = characteristic.getValue(); identityRead(value, characteristic, status, bytes == null ? null : bytes.clone());
        }
        @Override public void onCharacteristicRead(BluetoothGatt value, BluetoothGattCharacteristic characteristic, byte[] bytes, int status) {
            identityRead(value, characteristic, status, bytes == null ? null : bytes.clone());
        }
        @Override public void onCharacteristicWrite(BluetoothGatt value, BluetoothGattCharacteristic characteristic, int status) { main.post(() -> {
            if (!current(value) || characteristic != writeCharacteristic || writeCompletion == null) return;
            if (status != BluetoothGatt.GATT_SUCCESS) { connectionFailed("Acknowledgement failed (status " + status + ")."); return; }
            BLEBackgroundProtocol.Done done = writeCompletion; writeCompletion = null; done.complete(null);
        }); }
        @Override public void onCharacteristicChanged(BluetoothGatt value, BluetoothGattCharacteristic characteristic) {
            // API 26–32: copy before posting because characteristic values are mutable.
            byte[] bytes = characteristic.getValue(); if (bytes != null) receive(value, characteristic, bytes.clone());
        }
        @Override public void onCharacteristicChanged(BluetoothGatt value, BluetoothGattCharacteristic characteristic, byte[] bytes) { receive(value, characteristic, bytes.clone()); }
    };
    private void receive(BluetoothGatt value, BluetoothGattCharacteristic characteristic, byte[] bytes) { main.post(() -> {
        if (!current(value) || !running || stopping || !monitoring || characteristic != notifyCharacteristic || !authorized()) return;
        try {
            protocol.receive(bytes, System.currentTimeMillis(), value.getDevice().getAddress(), characteristic.getService().getUuid(), characteristic.getUuid(),
                BLEBackgroundProtocol.object("receivedAt", Instant.now().toString(), "receivedAppState", "background"));
        } catch (RuntimeException error) { record("packet_rejected", BLEBackgroundProtocol.object("reason", "Bluetooth permission or context unavailable.")); }
    }); }
    private void startHistoryIdentity(BluetoothGatt value) {
        JSONObject options = recovery.history(now());
        if (options == null || identityRequested) return;
        identityRequested = true;
        int serialPolicy = getResources().getIdentifier("ble_background_urion_serial_from_device_address", "bool", getPackageName());
        if ("deviceAddress".equals(options.optString("androidSerialSource")) ||
            (serialPolicy != 0 && getResources().getBoolean(serialPolicy))) {
            String serial = null;
            try {
                String address = value.getDevice().getAddress();
                if (options.optString("deviceId").equalsIgnoreCase(address)) serial = BLEBackgroundHistory.serialFromAddress(address);
            } catch (SecurityException ignored) {
                // Permission can be revoked between subscription and identity lookup.
            }
            if (serial == null) record("history_identity_unavailable", new JSONObject());
            else startHistory(value, serial);
            return;
        }
        BluetoothGattService service = value.getService(BLEBackgroundProtocol.uuid("180A"));
        identityCharacteristic = service == null ? null : service.getCharacteristic(BLEBackgroundProtocol.uuid("2A23"));
        if (identityCharacteristic == null) return; // SOS remains available when System ID is absent.
        BluetoothGattCharacteristic characteristic = identityCharacteristic;
        protocol.enqueueOperation(() -> current(value) && running && authorized(), done -> {
            identityCompletion = done;
            try { if (!value.readCharacteristic(characteristic)) finishIdentity("System ID read rejected."); }
            catch (RuntimeException error) { finishIdentity("System ID unavailable."); }
            main.postDelayed(() -> {
                if (current(value) && identityCompletion == done) {
                    // A timed-out ATT read cannot safely overlap a subsequent write; retire the connection.
                    connectionFailed("System ID read timed out.");
                }
            }, 8000);
        }, error -> { if (error != null) record("history_identity_unavailable", new JSONObject()); });
    }
    private void finishIdentity(String error) {
        BLEBackgroundProtocol.Done done = identityCompletion; identityCompletion = null; identityCharacteristic = null;
        if (error != null && (notificationsBeforeIdentity & BLEBackgroundHistory.STEPS) != 0)
            stepsDiagnostic("read", "The watch identity could not be read.", 0);
        if (done != null) done.complete(error);
    }
    private void identityRead(BluetoothGatt value, BluetoothGattCharacteristic characteristic, int status, byte[] bytes) { main.post(() -> {
        if (!current(value) || characteristic != identityCharacteristic || identityCompletion == null) return;
        String serial = status == BluetoothGatt.GATT_SUCCESS ? BLEBackgroundHistory.serial(bytes) : null;
        finishIdentity(serial == null ? "Invalid System ID." : null);
        if (serial != null) startHistory(value, serial);
    }); }
    private void startHistory(BluetoothGatt value, String serial) {
        if (!current(value) || !running || stopping || !authorized()) return;
        JSONObject historyOptions = recovery.history(now());
        if (historyOptions == null) return;
        history = new BLEBackgroundHistory(new BLEBackgroundHistory.Host() {
            @Override public JSONObject options() { return running && !stopping && current(value) ? recovery.history(BLEBackgroundService.now()) : null; }
            @Override public JSONObject cursor(String watchSerial, int kind) throws Exception { return recovery.cursor(watchSerial, kind); }
            @Override public boolean saveCursor(String watchSerial, int kind, JSONObject reading) { return recovery.saveCursor(watchSerial, kind, reading, BLEBackgroundService.now()); }
            @Override public void write(byte[] command, Runnable started, BLEBackgroundProtocol.Done done) {
                BLEBackgroundHistory attempt = history;
                protocol.enqueueCommand(command, () -> history == attempt && options() != null, started, done);
            }
            @Override public void later(Runnable work, int milliseconds) { main.postDelayed(work, milliseconds); }
            @Override public void upload(JSONObject options, JSONArray readings, BLEBackgroundProtocol.Done done) {
                byte[] body = BLEBackgroundProtocol.object("readings", readings).toString().getBytes(StandardCharsets.UTF_8);
                requestBytes("POST", options, body, HttpRequestKind.WATCH_HISTORY, (error, status, response) -> done.complete(error));
            }
            @Override public void replaceSteps(JSONObject options, JSONObject payload, BLEBackgroundProtocol.Done done) {
                BLEBackgroundHistory attempt = history;
                replaceDailyReading(options, payload, () -> history == attempt && options() != null, done);
            }
            @Override public void notifyUpload(int kind, JSONObject message) {
                if (options() != null && !uploadNotificationMuted(kind)) postUploadNotification(kind, message);
            }
            @Override public void stepsDiagnostic(String stage, String reason, int status) {
                BLEBackgroundService.this.stepsDiagnostic(stage, reason, status);
            }
            @Override public Instant now() { return Instant.now(); }
            @Override public ZoneId phoneZone() { return ZoneId.systemDefault(); }
        }, BLEBackgroundReporting.serialForUpload(serial, historyOptions));
        int earlyNotifications = notificationsBeforeIdentity;
        notificationsBeforeIdentity = 0;
        history.start(earlyNotifications);
    }

    private void postUploadNotification(int kind, JSONObject message) {
        postLocalNotification(UPLOAD_CHANNEL, "Watch data uploads", UPLOAD_NOTIFICATION | kind, null, message);
    }

    private boolean uploadNotificationMuted(int kind) {
        JSONObject notifications = recovery.localNotifications(now());
        JSONArray muted = notifications == null ? null : notifications.optJSONArray("mutedUploads");
        if (muted == null) return false;
        String key = BLEBackgroundHistory.uploadNotificationKey(kind);
        for (int index = 0; index < muted.length(); index++) if (key.equals(muted.optString(index))) return true;
        return false;
    }

    private void observeWatchNotification(byte[] frame) {
        if (frame.length != 16) return;
        int command = frame[0] & 255;
        if (command == 0x51) {
            for (int index = 1; index < 15; index++) if (frame[index] != 0) return;
        } else if (command != 0x73 && command != 0x37) return;
        if (!watchDiagnosticsEnabled()) return;

        BluetoothGatt watch = gatt;
        main.post(() -> {
            if (!current(watch) || !running || stopping || !authorized()) return;
            if (!watchDiagnosticsEnabled()) return;
            StringBuilder hex = new StringBuilder(47);
            for (byte part : frame) {
                if (hex.length() > 0) hex.append(' ');
                hex.append(String.format(Locale.ROOT, "%02X", part & 255));
            }
            postLocalNotification(WATCH_DIAGNOSTICS_CHANNEL, "Watch diagnostics", WATCH_DIAGNOSTIC_NOTIFICATION,
                UUID.randomUUID().toString(),
                BLEBackgroundProtocol.object("title", "Watch notification received (test)", "body", hex.toString()));
        });
    }

    private boolean watchDiagnosticsEnabled() {
        JSONObject notifications = recovery.localNotifications(now());
        if (notifications != null) return notifications.optBoolean("diagnosticUrionFrames");
        JSONObject historyOptions = recovery.history(now());
        return historyOptions != null && historyOptions.optBoolean("diagnosticWatchNotifications");
    }

    private void stepsDiagnostic(String stage, String reason, int status) {
        stepsDiagnostic(stage, reason, status, null);
    }
    private void stepsDiagnostic(String stage, String reason, int status, String outcome) {
        JSONObject notifications = recovery.localNotifications(now());
        if (notifications != null && notifications.has("stepDiagnostics")) {
            if (!notifications.optBoolean("stepDiagnostics")) return;
        } else if (!watchDiagnosticsEnabled()) return;
        record(reason == null ? "steps_history_progress" : "steps_history_stopped",
            BLEBackgroundProtocol.object("stage", stage, "reason", reason, "status", status, "outcome", outcome));
        if (reason == null || !running || stopping) return;
        String body = reason;
        if (status != 0) body += " HTTP " + status + ".";
        postLocalNotification(WATCH_DIAGNOSTICS_CHANNEL, "Watch diagnostics", WATCH_DIAGNOSTIC_NOTIFICATION,
            UUID.randomUUID().toString(), BLEBackgroundProtocol.object("title", "Watch steps upload (test)", "body", body));
    }

    private void postLocalNotification(String channel, String channelName, int id, String tag, JSONObject message) {
        if (events != null && !"background".equals(events.appState())) return;
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission("android.permission.POST_NOTIFICATIONS") != PackageManager.PERMISSION_GRANTED) return;
        try {
            NotificationManager manager = getSystemService(NotificationManager.class);
            if (manager == null || !manager.areNotificationsEnabled()) return;
            manager.createNotificationChannel(new NotificationChannel(channel, channelName, NotificationManager.IMPORTANCE_DEFAULT));
            String body = message.getString("body");
            Notification.Builder notification = new Notification.Builder(this, channel)
                .setSmallIcon(getResources().getIdentifier("ble_background_notification", "drawable", getPackageName()))
                .setContentTitle(message.getString("title"))
                .setContentText(body)
                .setStyle(new Notification.BigTextStyle().bigText(body))
                .setAutoCancel(true)
                .setOnlyAlertOnce(true);
            Intent launch = getPackageManager().getLaunchIntentForPackage(getPackageName());
            if (launch != null) notification.setContentIntent(PendingIntent.getActivity(this, 0, launch,
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
            manager.notify(tag, id, notification.build());
        } catch (Exception ignored) {
            // Notification delivery does not affect BLE or upload processing.
        }
    }
    private final BroadcastReceiver adapterChanges = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            if (!BluetoothAdapter.ACTION_STATE_CHANGED.equals(intent.getAction())) return;
            boolean available = canConnect() && adapter() != null && adapter().isEnabled();
            for (BLEBackgroundReadingMonitor monitor : readingMonitors.values()) monitor.adapterChanged(available);
            if (!running) return;
            try {
                if (canConnect() && adapter() != null && adapter().isEnabled()) { failures = 0; connect(); }
                else { closeGatt("Bluetooth disabled or permission unavailable."); record("bluetooth_unavailable", new JSONObject()); }
            } catch (RuntimeException error) { record("bluetooth_unavailable", new JSONObject()); }
        }
    };
    private enum HttpRequestKind { SOS, WATCH_HISTORY, STEP_REPLACEMENT }
    private interface HttpReply { void complete(String error, int status, byte[] response); }
    private final class HttpJob {
        final HttpRequestKind kind;
        volatile HttpURLConnection connection;
        volatile boolean cancelled;
        Future<?> work;
        boolean finished;
        HttpReply completion;
        HttpJob(HttpRequestKind kind) { this.kind = kind; }
        void finish(String error, int status, byte[] response) {
            if (finished) return;
            finished = true;
            httpJobs.remove(this);
            completion.complete(error, status, response);
        }
        void cancel(String error) {
            cancelled = true;
            if (work != null) work.cancel(true);
            HttpURLConnection current = connection;
            // disconnect() may contend with a socket read; it must never hold up BLE callbacks on main.
            if (current != null) cancellations.execute(current::disconnect);
            finish(error, 0, null);
        }
    }
    private void cancelStepRequests() {
        for (HttpJob job : new ArrayList<>(httpJobs)) {
            if (job.kind == HttpRequestKind.STEP_REPLACEMENT) job.cancel("Step replacement lost the watch connection.");
        }
    }
    private void postIncident(JSONObject reporting, JSONObject incident, HttpReply completion) {
        if (reporting == null) { completion.complete("Reporting is not configured.", 0, null); return; }
        final byte[] body;
        try { body = BLEBackgroundReporting.body(reporting, incident, events == null ? "background" : events.appState()); }
        catch (Exception error) { completion.complete("Preflight is unavailable with reporting.body.", 0, null); return; }
        requestBytes("POST", reporting, body, HttpRequestKind.SOS, completion);
    }
    private void requestBytes(String method, JSONObject reporting, byte[] body, HttpRequestKind kind, HttpReply completion) {
        if (!authorized()) { completion.complete("Recovery expired or disabled.", 0, null); return; }
        final JSONObject requestConfiguration = configuration;
        final double credentialExpiry = configuration.has("restoration") ? Math.min(
            configuration.optJSONObject("restoration").optDouble("expiresAt"), recovery.session().optDouble("expiresAt")) : Double.POSITIVE_INFINITY;
        if (wakeLock != null) wakeLock.acquire(reporting.optInt("timeoutMs", 8000) + 1000L);
        HttpJob job = new HttpJob(kind); job.completion = completion; httpJobs.add(job);
        main.postDelayed(() -> { if (!job.finished) job.cancel("HTTP request timed out; delivery is unconfirmed."); }, reporting.optInt("timeoutMs", 8000));
        try {
            job.work = network.submit(() -> {
                String error = null;
                int status = 0;
                byte[] response = null;
                try {
                    if (job.cancelled) return;
                    if (now() >= credentialExpiry) throw new SecurityException("Credential expired.");
                    BLEBackgroundReporting.Transport transport = url -> {
                        if ("http".equalsIgnoreCase(url.getProtocol()) && !NetworkSecurityPolicy.getInstance().isCleartextTrafficPermitted(url.getHost())) throw new SecurityException("Cleartext networking not permitted.");
                        return (HttpURLConnection)url.openConnection();
                    };
                    job.connection = body == null ? BLEBackgroundReporting.request(reporting, method, transport) :
                        BLEBackgroundReporting.request(reporting, body, transport);
                    if (job.cancelled || Thread.currentThread().isInterrupted()) { job.connection.disconnect(); return; }
                    if (now() >= credentialExpiry) { job.connection.disconnect(); throw new SecurityException("Credential expired."); }
                    if (kind == HttpRequestKind.SOS) status = BLEBackgroundReporting.send(job.connection, body);
                    else {
                        try {
                            if (body != null) BLEBackgroundReporting.writeBody(job.connection, body);
                            status = job.connection.getResponseCode();
                            boolean historyAuthRejected = kind == HttpRequestKind.WATCH_HISTORY && (status == 401 || status == 403);
                            if (!historyAuthRejected && (body != null || ("GET".equals(method) && status >= 200 && status < 300))) {
                                InputStream stream = status >= 400 ? job.connection.getErrorStream() : job.connection.getInputStream();
                                if (stream != null) response = readResponse(stream);
                            }
                        } finally { job.connection.disconnect(); }
                    }
                    if (kind != HttpRequestKind.STEP_REPLACEMENT && (status == 401 || status == 403)) {
                        error = "HTTP " + status;
                        main.post(() -> {
                            if (job.cancelled || job.finished || configuration != requestConfiguration) return;
                            record("recovery_credentials_rejected", new JSONObject()); revoke();
                        });
                    } else if (kind == HttpRequestKind.WATCH_HISTORY) {
                        String responseText = response == null ? null : new String(response, StandardCharsets.UTF_8);
                        if (BLEBackgroundGlucose.delivery(status, responseText) == BLEBackgroundGlucose.Delivery.FAILED)
                            error = "Watch history upload was rejected.";
                    } else if (kind == HttpRequestKind.SOS && (status < 200 || status >= 300)) error = "HTTP " + status;
                } catch (Exception failure) { error = "HTTP delivery failed: " + failure.getClass().getSimpleName(); }
                final String result = error;
                final int responseStatus = status;
                final byte[] responseBody = response;
                main.post(() -> job.finish(result, responseStatus, responseBody));
            });
        } catch (RejectedExecutionException error) { job.finish("HTTP delivery capacity exceeded.", 0, null); }
    }
    private static byte[] readResponse(InputStream stream) throws IOException {
        ByteArrayOutputStream output = new ByteArrayOutputStream();
        try (InputStream input = stream) {
            byte[] buffer = new byte[4096];
            for (int count; (count = input.read(buffer)) != -1;) {
                if (output.size() + count > 1_048_576) throw new IOException("HTTP response too large.");
                output.write(buffer, 0, count);
            }
        }
        return output.toByteArray();
    }
    private void replaceDailyReading(JSONObject options, JSONObject payload, java.util.function.BooleanSupplier current,
        BLEBackgroundProtocol.Done done) {
        try {
            stepsDiagnostic("lookup", null, 0);
            requestBytes("GET", BLEBackgroundSteps.lookup(options, payload), null, HttpRequestKind.STEP_REPLACEMENT, (error, status, response) -> {
                if (!current.getAsBoolean()) { done.complete("Step replacement cancelled."); return; }
                if (error != null || status < 200 || status >= 300) {
                    stepsDiagnostic("lookup", "Could not look up the existing step total.", status);
                    done.complete("Step history lookup failed.");
                    return;
                }
                try {
                    List<String> ids = BLEBackgroundSteps.replacementIds(new JSONObject(new String(response, StandardCharsets.UTF_8)), payload);
                    deleteDailyReadings(options, payload, ids.iterator(), current, done);
                } catch (Exception invalid) {
                    stepsDiagnostic("lookup", "The step history response was invalid.", status);
                    done.complete("Invalid step history response.");
                }
            });
        } catch (Exception invalid) {
            stepsDiagnostic("lookup", "The step history lookup is not configured correctly.", 0);
            done.complete("Invalid step history configuration.");
        }
    }
    private void deleteDailyReadings(JSONObject options, JSONObject payload, Iterator<String> ids,
        java.util.function.BooleanSupplier current, BLEBackgroundProtocol.Done done) {
        if (!current.getAsBoolean()) { done.complete("Step replacement cancelled."); return; }
        if (!ids.hasNext()) {
            byte[] body = BLEBackgroundProtocol.object("readings", new JSONArray().put(payload)).toString().getBytes(StandardCharsets.UTF_8);
            requestBytes("POST", options, body, HttpRequestKind.STEP_REPLACEMENT, (error, status, response) -> {
                if (!current.getAsBoolean()) { done.complete("Step replacement cancelled."); return; }
                String outcome = error == null ? BLEBackgroundSteps.uploadOutcome(status, response) : null;
                String failure = outcome == null ? "Could not upload the step total." : null;
                stepsDiagnostic("upload", failure, status, outcome);
                done.complete(failure);
            });
            return;
        }
        try {
            requestBytes("DELETE", BLEBackgroundSteps.deletion(options, ids.next()), null, HttpRequestKind.STEP_REPLACEMENT, (error, status, response) -> {
                if (!current.getAsBoolean()) { done.complete("Step replacement cancelled."); return; }
                if (status < 100 || status > 599) {
                    stepsDiagnostic("delete", "No HTTP response to the step deletion.", 0);
                    done.complete("Step reading deletion received no response.");
                    return;
                }
                stepsDiagnostic("delete", null, status);
                deleteDailyReadings(options, payload, ids, current, done);
            });
        } catch (Exception invalid) {
            stepsDiagnostic("delete", "The step deletion is not configured correctly.", 0);
            done.complete("Invalid step deletion configuration.");
        }
    }
    @Override public void onDestroy() {
        running = false; lifetime++; instance = null; events = null;
        for (BLEBackgroundReadingMonitor monitor : readingMonitors.values()) monitor.destroy();
        try { closeGatt("Service stopped."); finishStop(null); } catch (RuntimeException error) { finishStop("Native GATT close failed."); }
        for (HttpJob job : new ArrayList<>(httpJobs)) job.cancel("Service stopped; delivery is unconfirmed.");
        network.shutdownNow(); cancellations.shutdown(); main.removeCallbacksAndMessages(null);
        try { unregisterReceiver(adapterChanges); } catch (IllegalArgumentException ignored) { }
        if (wakeLock != null && wakeLock.isHeld()) wakeLock.release();
        stopForeground(STOP_FOREGROUND_REMOVE);
        super.onDestroy();
    }
}

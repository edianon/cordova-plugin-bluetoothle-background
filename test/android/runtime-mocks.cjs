'use strict';
// Tiny deterministic Android boundary doubles. Production Service/Receiver/Protocol/History/Recovery
// are compiled unchanged; only Android effects and the Keystore adapter are replaced for JVM execution.
module.exports = {
'android/Manifest.java': `package android; public final class Manifest { public static final class permission { public static final String BLUETOOTH_CONNECT="connect"; } }`,
'android/os/Build.java': `package android.os; public final class Build { public static final class VERSION { public static int SDK_INT=36; } }`,
'android/os/IBinder.java': `package android.os; public interface IBinder { }`,
'android/os/Binder.java': `package android.os; public class Binder implements IBinder { }`,
'android/os/Looper.java': `package android.os; public final class Looper { public static Looper getMainLooper() { return new Looper(); } }`,
'android/os/Handler.java': `package android.os; import java.util.*; public class Handler {
    private static final class Work { long at; Runnable work; Work(long at,Runnable work){this.at=at;this.work=work;} }
    private static final List<Work> tasks=new java.util.concurrent.CopyOnWriteArrayList<>(); private static long time;
    public Handler(Looper looper){} public boolean post(Runnable work){return postDelayed(work,0);}
    public boolean postDelayed(Runnable work,long delay){tasks.add(new Work(time+delay,work));return true;}
    public void removeCallbacks(Runnable work){tasks.removeIf(task->task.work==work);}
    public void removeCallbacksAndMessages(Object token){tasks.clear();}
    public static void idle(){ int turns=0; while(true){Work next=null; for(Work task:tasks) if(task.at<=time && (next==null || task.at<next.at)) next=task;
        if(next==null)return; if(++turns>10000)throw new AssertionError("timer loop"); tasks.remove(next);next.work.run();} }
    public static void advance(long delay){time+=delay;idle();} public static void reset(){tasks.clear();time=0;}
}`,
'android/os/UserManager.java': `package android.os; public class UserManager { public boolean unlocked=true; public boolean isUserUnlocked(){return unlocked;} }`,
'android/os/PowerManager.java': `package android.os; public class PowerManager { public static final int PARTIAL_WAKE_LOCK=1; public WakeLock newWakeLock(int type,String tag){return new WakeLock();}
    public static class WakeLock { boolean held; public void setReferenceCounted(boolean value){} public void acquire(long timeout){held=true;} public boolean isHeld(){return held;} public void release(){held=false;} } }`,
'android/content/pm/PackageManager.java': `package android.content.pm; import android.content.Intent; public class PackageManager { public static final int PERMISSION_GRANTED=0; public Intent getLaunchIntentForPackage(String name){return new Intent();} }`,
'android/content/pm/ServiceInfo.java': `package android.content.pm; public class ServiceInfo { public static final int FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE=16; }`,
'android/content/res/Resources.java': `package android.content.res; public class Resources {
    public static boolean hostUsesAddressSerial;
    public int getIdentifier(String name,String type,String packageName){return "bool".equals(type) && !hostUsesAddressSerial ? 0 : 1;}
    public boolean getBoolean(int resourceId){return hostUsesAddressSerial;}
}`,
'android/content/Intent.java': `package android.content; public class Intent { public static final String ACTION_BOOT_COMPLETED="android.intent.action.BOOT_COMPLETED";
    private String action; public Intent(){} public Intent(Context context,Class<?> type){} public Intent setAction(String value){action=value;return this;} public String getAction(){return action;} }`,
'android/content/IntentFilter.java': `package android.content; public class IntentFilter { public IntentFilter(String action){} }`,
'android/content/BroadcastReceiver.java': `package android.content; public abstract class BroadcastReceiver { public abstract void onReceive(Context context,Intent intent); }`,
'android/content/Context.java': `package android.content; import java.util.*; import android.content.pm.PackageManager; import android.content.res.Resources;
    public class Context { public static final int RECEIVER_EXPORTED=2; public final Map<Class<?>,Object> systems=new HashMap<>(); public int starts; public Intent lastStart; public boolean denyStart, denied, notificationsDenied;
    public <T> T getSystemService(Class<T> type){return type.cast(systems.get(type));} public String getPackageName(){return "example.mock";}
    public Resources getResources(){return new Resources();} public PackageManager getPackageManager(){return new PackageManager();}
    public int checkSelfPermission(String permission){return denied||(notificationsDenied&&"android.permission.POST_NOTIFICATIONS".equals(permission))?-1:0;}
    public void startForegroundService(Intent intent){if(denyStart)throw new IllegalStateException("start denied"); starts++;lastStart=intent;}
    public Intent registerReceiver(BroadcastReceiver receiver,IntentFilter filter){return null;} public Intent registerReceiver(BroadcastReceiver receiver,IntentFilter filter,int flags){return null;}
    public void unregisterReceiver(BroadcastReceiver receiver){} }
`,
'android/app/Service.java': `package android.app; import android.content.*; import android.os.*;
    public class Service extends Context { public static final int START_NOT_STICKY=2,START_STICKY=1,STOP_FOREGROUND_REMOVE=1; public boolean stopped; public int foreground;
    public void onCreate(){} public void onDestroy(){} public IBinder onBind(Intent intent){return null;} public int onStartCommand(Intent intent,int flags,int id){return 0;}
    public void stopSelf(){stopped=true;} public void startForeground(int id,Notification notification){foreground++;} public void startForeground(int id,Notification notification,int type){foreground++;} public void stopForeground(int flags){} }
`,
'android/app/Notification.java': `package android.app; import android.content.Context; public class Notification { public static final String CATEGORY_SERVICE="service"; public String channel,title,text;
    public static class BigTextStyle { public BigTextStyle bigText(String value){return this;} }
    public static class Builder { private final Notification notification=new Notification(); public Builder(Context context,String channel){notification.channel=channel;} public Builder setSmallIcon(int value){return this;} public Builder setContentTitle(String value){notification.title=value;return this;}
    public Builder setContentText(String value){notification.text=value;return this;} public Builder setOngoing(boolean value){return this;} public Builder setCategory(String value){return this;} public Builder setShowWhen(boolean value){return this;}
    public Builder setOnlyAlertOnce(boolean value){return this;} public Builder setAutoCancel(boolean value){return this;} public Builder setStyle(BigTextStyle value){return this;} public Builder setContentIntent(PendingIntent value){return this;} public Notification build(){return notification;} } }
`,
'android/app/NotificationManager.java': `package android.app; import java.util.*; public class NotificationManager { public static final int IMPORTANCE_LOW=2,IMPORTANCE_DEFAULT=3; public final List<Notification> delivered=new ArrayList<>(); public final List<String> tags=new ArrayList<>(); public boolean areNotificationsEnabled(){return true;} public void createNotificationChannel(NotificationChannel channel){} public void notify(int id,Notification notification){notify(null,id,notification);} public void notify(String tag,int id,Notification notification){tags.add(tag);delivered.add(notification);} }`,
'android/app/NotificationChannel.java': `package android.app; public class NotificationChannel { public NotificationChannel(String id,String name,int importance){} }`,
'android/app/PendingIntent.java': `package android.app; import android.content.*; public class PendingIntent { public static final int FLAG_UPDATE_CURRENT=1,FLAG_IMMUTABLE=2; public static PendingIntent getActivity(Context context,int request,Intent intent,int flags){return new PendingIntent();} }`,
'android/security/NetworkSecurityPolicy.java': `package android.security; public class NetworkSecurityPolicy { public static NetworkSecurityPolicy getInstance(){return new NetworkSecurityPolicy();} public boolean isCleartextTrafficPermitted(String host){return false;} }`,
'android/util/Log.java': `package android.util; public final class Log { public static int i(String tag,String message){return 0;} public static int w(String tag,String message){return 0;} }`,
'android/bluetooth/BluetoothStatusCodes.java': `package android.bluetooth; public final class BluetoothStatusCodes { public static final int SUCCESS=0; }`,
'android/bluetooth/BluetoothProfile.java': `package android.bluetooth; public interface BluetoothProfile { int STATE_CONNECTED=2,STATE_DISCONNECTED=0; }`,
'android/bluetooth/BluetoothManager.java': `package android.bluetooth; public class BluetoothManager { public final BluetoothAdapter adapter=new BluetoothAdapter(); public BluetoothAdapter getAdapter(){return adapter;} }`,
'android/bluetooth/BluetoothAdapter.java': `package android.bluetooth; import java.util.*; public class BluetoothAdapter {
    public static final String ACTION_STATE_CHANGED="adapter"; public boolean enabled=true; public BluetoothDevice device=new BluetoothDevice();
    public final Map<String,BluetoothDevice> devices=new HashMap<>(); public boolean isEnabled(){return enabled;}
    public BluetoothDevice getRemoteDevice(String address){device=devices.computeIfAbsent(address, key->new BluetoothDevice());device.address=address;return device;} }`,
'android/bluetooth/BluetoothDevice.java': `package android.bluetooth; import android.content.Context; public class BluetoothDevice { public static final int TRANSPORT_LE=2; public String address; public int connections;
    public BluetoothGatt gatt; public BluetoothGatt connectGatt(Context context,boolean auto,BluetoothGattCallback callbacks,int transport){connections++;gatt=new BluetoothGatt(this,callbacks);return gatt;} public String getAddress(){return address;} }`,
'android/bluetooth/BluetoothGatt.java': `package android.bluetooth; import java.util.*; public class BluetoothGatt { public static final int GATT_SUCCESS=0; public final BluetoothDevice device; public final BluetoothGattCallback callbacks;
    public boolean failClose,closed,disconnected; public int discoveries,subscriptions,reads; public final List<byte[]> writes=new ArrayList<>(); public final Map<UUID,BluetoothGattService> services=new HashMap<>();
    BluetoothGatt(BluetoothDevice device,BluetoothGattCallback callbacks){this.device=device;this.callbacks=callbacks;} public void close(){if(failClose)throw new IllegalStateException("close failed");closed=true;}
    public void disconnect(){disconnected=true;} public BluetoothDevice getDevice(){return device;} public boolean discoverServices(){discoveries++;return true;}
    public BluetoothGattService getService(UUID uuid){return services.get(uuid);} public boolean setCharacteristicNotification(BluetoothGattCharacteristic characteristic,boolean value){return true;}
    public int writeDescriptor(BluetoothGattDescriptor descriptor,byte[] value){subscriptions++;return 0;} public boolean writeDescriptor(BluetoothGattDescriptor descriptor){subscriptions++;return true;}
    public int writeCharacteristic(BluetoothGattCharacteristic characteristic,byte[] value,int type){writes.add(value.clone());return 0;} public boolean writeCharacteristic(BluetoothGattCharacteristic characteristic){writes.add(characteristic.getValue());return true;}
    public boolean readCharacteristic(BluetoothGattCharacteristic characteristic){reads++;return true;}
}`,
'android/bluetooth/BluetoothGattService.java': `package android.bluetooth; import java.util.*; public class BluetoothGattService { private final UUID uuid; public final Map<UUID,BluetoothGattCharacteristic> characteristics=new HashMap<>();
    public BluetoothGattService(UUID uuid){this.uuid=uuid;} public UUID getUuid(){return uuid;} public BluetoothGattCharacteristic getCharacteristic(UUID uuid){return characteristics.get(uuid);} }`,
'android/bluetooth/BluetoothGattCharacteristic.java': `package android.bluetooth; import java.util.*; public class BluetoothGattCharacteristic { public static final int PROPERTY_WRITE=8,PROPERTY_NOTIFY=16,PROPERTY_INDICATE=32,WRITE_TYPE_DEFAULT=2;
    public final BluetoothGattService service; public final UUID uuid; private byte[] value; public int properties=24; public BluetoothGattCharacteristic(BluetoothGattService service,UUID uuid){this.service=service;this.uuid=uuid;service.characteristics.put(uuid,this);}
    public BluetoothGattService getService(){return service;} public UUID getUuid(){return uuid;} public int getProperties(){return properties;} public byte[] getValue(){return value;}
    public void setValue(byte[] bytes){value=bytes;} public void setWriteType(int type){} public BluetoothGattDescriptor getDescriptor(UUID uuid){return new BluetoothGattDescriptor(this,uuid);} }
`,
'android/bluetooth/BluetoothGattDescriptor.java': `package android.bluetooth; import java.util.*; public class BluetoothGattDescriptor { public static final byte[] ENABLE_NOTIFICATION_VALUE={1,0},ENABLE_INDICATION_VALUE={2,0};
    private final BluetoothGattCharacteristic characteristic; private final UUID uuid; public BluetoothGattDescriptor(BluetoothGattCharacteristic characteristic,UUID uuid){this.characteristic=characteristic;this.uuid=uuid;}
    public BluetoothGattCharacteristic getCharacteristic(){return characteristic;} public UUID getUuid(){return uuid;} public void setValue(byte[] bytes){} }
`,
'android/bluetooth/BluetoothGattCallback.java': `package android.bluetooth; public abstract class BluetoothGattCallback {
    public void onConnectionStateChange(BluetoothGatt value,int status,int state){} public void onServicesDiscovered(BluetoothGatt value,int status){} public void onDescriptorWrite(BluetoothGatt value,BluetoothGattDescriptor descriptor,int status){}
    public void onCharacteristicRead(BluetoothGatt value,BluetoothGattCharacteristic characteristic,int status){} public void onCharacteristicRead(BluetoothGatt value,BluetoothGattCharacteristic characteristic,byte[] bytes,int status){}
    public void onCharacteristicWrite(BluetoothGatt value,BluetoothGattCharacteristic characteristic,int status){} public void onCharacteristicChanged(BluetoothGatt value,BluetoothGattCharacteristic characteristic){} public void onCharacteristicChanged(BluetoothGatt value,BluetoothGattCharacteristic characteristic,byte[] bytes){} }
`,
'com/hme/bluetoothle/background/BLEBackgroundStore.java': `package com.hme.bluetoothle.background; import android.content.Context;
    public final class BLEBackgroundStore { public static BLEBackgroundRecovery current; public static BLEBackgroundRecovery recovery(Context context) throws Exception {return current;}
    public static org.json.JSONObject glucoseOptions, thermometerOptions, oximeterOptions;
    public static org.json.JSONObject reading(Context context,BLEBackgroundReadingMonitor.Kind kind){
        switch(kind) {
            case GLUCOSE: return BLEBackgroundReadingMonitor.valid(glucoseOptions);
            case THERMOMETER: return BLEBackgroundReadingMonitor.valid(thermometerOptions);
            case OXIMETER: return BLEBackgroundReadingMonitor.valid(oximeterOptions);
        }
        throw new AssertionError(kind);
    }
    public static void saveReading(Context context,BLEBackgroundReadingMonitor.Kind kind,org.json.JSONObject options){
        switch(kind) {
            case GLUCOSE: glucoseOptions=options; break;
            case THERMOMETER: thermometerOptions=options; break;
            case OXIMETER: oximeterOptions=options; break;
        }
    } }
`
};

package com.hme.bluetoothle.background;

import android.app.*;
import android.bluetooth.*;
import android.content.*;
import android.os.*;
import org.json.*;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicInteger;

/** Runs the production Android service and boot receiver against boundary doubles, never a device. */
public final class ServiceRuntimeTests {
    private static int checks;
    private static final String ADDRESS = "01:02:03:04:05:06";
    private static final UUID SERVICE = BLEBackgroundProtocol.uuid("AB00"), NOTIFY = BLEBackgroundProtocol.uuid("AB01"), WRITE = BLEBackgroundProtocol.uuid("AB02");
    private static final AtomicInteger posts = new AtomicInteger();
    private static final List<JSONObject> bodies = new CopyOnWriteArrayList<>();
    private static final BlockingQueue<Integer> codes = new LinkedBlockingQueue<>();
    private static JSONObject obj(Object... pairs) { return BLEBackgroundProtocol.object(pairs); }
    private static void check(boolean value,String message) { checks++; if(!value) throw new AssertionError(message); }
    private static JSONObject session() { return obj("accountId","runtime-account","expiresAt", System.currentTimeMillis()/1000.0+3600); }
    private static JSONObject config(JSONObject session) {
        return obj("deviceId",ADDRESS,"serviceUuid","AB00","notifyCharacteristicUuid","AB01","writeCharacteristicUuid","AB02",
            "packetLength",16,"checksum","sum8","restoration",session,
            "rules",new JSONArray().put(obj("id","sos","match",obj("offset",0,"bytes",new JSONArray().put(0x51)),"acknowledgement",obj("mode","echo"))),
            "reporting",obj("url","https://example.invalid/sos","headers",obj("x-auth-token","synthetic"),"body",obj("subject","synthetic")));
    }
    private static BLEBackgroundRecovery setup(RecoveryHistoryTests.Memory storage,boolean history) throws Exception {
        BLEBackgroundRecovery recovery = new BLEBackgroundRecovery(storage); JSONObject session = session();
        recovery.setSession(session,0); recovery.configure(config(session),0); recovery.arm(0);
        if(history) recovery.setHistory(obj("session",session,"deviceId",ADDRESS,"url","https://example.invalid/readings","headers",obj("x-auth-token","synthetic"),
            "device","device","source","source","readingType","bp","poReadingType","po"),0);
        BLEBackgroundStore.current=recovery; return recovery;
    }
    private static void systems(Context context) {
        context.systems.put(NotificationManager.class,new NotificationManager()); context.systems.put(PowerManager.class,new PowerManager());
        context.systems.put(BluetoothManager.class,new BluetoothManager()); context.systems.put(UserManager.class,new UserManager());
    }
    private static BLEBackgroundService service() { Handler.reset(); BLEBackgroundService service = new BLEBackgroundService(); systems(service); service.onCreate(); return service; }
    private static BluetoothGatt recover(BLEBackgroundService service) {
        check(service.onStartCommand(null,0,1)==Service.START_STICKY,"Null-intent OS restart reloads eligible configuration and requests sticky mode");
        BluetoothGatt gatt = service.getSystemService(BluetoothManager.class).adapter.device.gatt;
        check(gatt!=null,"Native recovery connects with no WebView"); return gatt;
    }
    private static BluetoothGattCharacteristic[] subscribe(BluetoothGatt gatt,boolean identity) {
        BluetoothGattService communication = new BluetoothGattService(SERVICE); gatt.services.put(SERVICE,communication);
        BluetoothGattCharacteristic notify = new BluetoothGattCharacteristic(communication,NOTIFY);
        BluetoothGattCharacteristic write = new BluetoothGattCharacteristic(communication,WRITE);
        BluetoothGattCharacteristic systemID = null;
        if(identity) { BluetoothGattService information = new BluetoothGattService(BLEBackgroundProtocol.uuid("180A")); gatt.services.put(information.getUuid(),information);
            systemID = new BluetoothGattCharacteristic(information,BLEBackgroundProtocol.uuid("2A23")); }
        gatt.callbacks.onConnectionStateChange(gatt,0,BluetoothProfile.STATE_CONNECTED); Handler.idle();
        gatt.callbacks.onServicesDiscovered(gatt,0); Handler.idle();
        check(gatt.discoveries==1 && gatt.subscriptions==1,"Recovered connection discovers services and subscribes once");
        gatt.callbacks.onDescriptorWrite(gatt,notify.getDescriptor(BLEBackgroundProtocol.uuid("2902")),0); Handler.idle();
        return new BluetoothGattCharacteristic[]{notify,write,systemID};
    }
    private static void receive(BluetoothGatt gatt,BluetoothGattCharacteristic notify,byte[] frame) { gatt.callbacks.onCharacteristicChanged(gatt,notify,BLEBackgroundHistory.checksum(frame)); Handler.idle(); }
    private static void awaitPosts(int expected) throws Exception {
        long deadline=System.nanoTime()+TimeUnit.SECONDS.toNanos(3);
        while(posts.get()<expected && System.nanoTime()<deadline) { Handler.idle(); Thread.sleep(1); }
        Handler.idle(); check(posts.get()>=expected,"Mock HTTP completed");
        // Ensure the worker has posted its main-loop completion after getResponseCode().
        for(int index=0;index<20;index++){Thread.sleep(1);Handler.idle();}
    }
    private static void recoveryAndBoot() throws Exception {
        RecoveryHistoryTests.Memory memory = new RecoveryHistoryTests.Memory(); setup(memory,false);
        BLEBackgroundService first=service(); BluetoothGatt old=recover(first); subscribe(old,false);
        check(first.monitoring && first.foreground==1,"Recovered listener has visible connected-device FGS"); first.onDestroy();
        BLEBackgroundStore.current=new BLEBackgroundRecovery(memory);
        BLEBackgroundService second=service(); BluetoothGatt current=recover(second); subscribe(current,false);
        check(old.closed && second.restored && current!=old,"Process restart opens a fresh client from saved state"); second.onDestroy();
        setup(memory,false); BLEBackgroundStore.current.revoke();
        JSONObject preparedSession=session(); BLEBackgroundStore.current.setSession(preparedSession,0); BLEBackgroundStore.current.configure(config(preparedSession),0);
        BLEBackgroundService prepared=service(); prepared.configure(config(preparedSession),null);
        check(!prepared.stopped && prepared.onStartCommand(new Intent(),0,1)==Service.START_NOT_STICKY,"Initial service preparation does not enable saved recovery before start succeeds");
        BLEBackgroundStore.current.arm(0);
        check(prepared.onStartCommand(new Intent(),0,2)==Service.START_STICKY,"Durable arm updates OS restart mode without opening foreground GATT");
        check(prepared.getSystemService(BluetoothManager.class).adapter.device.connections==0,"Foreground preparation keeps GATT for measurements"); prepared.onDestroy();
        Context context=new Context(); systems(context); BLEBackgroundRecoveryReceiver receiver=new BLEBackgroundRecoveryReceiver();
        context.getSystemService(UserManager.class).unlocked=false;
        receiver.onReceive(context,new Intent().setAction(Intent.ACTION_BOOT_COMPLETED)); check(context.starts==0,"Locked boot never reads credentials or starts monitoring");
        context.getSystemService(UserManager.class).unlocked=true;
        receiver.onReceive(context,new Intent().setAction(Intent.ACTION_BOOT_COMPLETED)); check(context.starts==1 && BLEBackgroundService.RECOVER.equals(context.lastStart.getAction()),"Post-unlock boot receiver requests native recovery");
        context.denyStart=true; receiver.onReceive(context,new Intent().setAction(Intent.ACTION_BOOT_COMPLETED)); check(context.starts==1,"OS background-start denial is contained without restart loop");
        context.denyStart=false; BLEBackgroundStore.current.revoke(); receiver.onReceive(context,new Intent().setAction(Intent.ACTION_BOOT_COMPLETED)); check(context.starts==1,"Disabled preference cannot be re-enabled by boot");
        BLEBackgroundService disabled=service(); check(disabled.onStartCommand(null,0,1)==Service.START_NOT_STICKY && disabled.stopped,"Disabled sticky restart stops itself"); disabled.onDestroy();
        setup(memory,false); BLEBackgroundService expired=service(); BluetoothGatt expiredGatt=recover(expired); subscribe(expiredGatt,false);
        BLEBackgroundStore.current.setSession(obj("accountId","runtime-account","expiresAt",1),System.currentTimeMillis()/1000.0);
        expired.refreshExpiry();
        check(expiredGatt.disconnected && !BLEBackgroundStore.current.active(System.currentTimeMillis()/1000.0),"Credential expiration revokes an already-running native listener"); expired.onDestroy();
        setup(memory,false); BLEBackgroundService denied=service(); denied.denied=true; denied.onStartCommand(null,0,1);
        check(denied.getSystemService(BluetoothManager.class).adapter.device.connections==0,"Missing Bluetooth permission never opens GATT"); denied.onDestroy();
    }
    private static void nativeSOSHistoryAndRevocation() throws Exception {
        RecoveryHistoryTests.Memory memory = new RecoveryHistoryTests.Memory(); setup(memory,true);
        BLEBackgroundService service=service(); BluetoothGatt gatt=recover(service); BluetoothGattCharacteristic[] characteristics=subscribe(gatt,true);
        check(gatt.reads==1 && gatt.writes.isEmpty(),"History reads native System ID before commands");
        gatt.callbacks.onCharacteristicRead(gatt,characteristics[2],new byte[]{1,2,3,0,0,6,7,8},0); Handler.idle();
        check(gatt.writes.size()==1 && gatt.writes.get(0)[0]==0x14,"System ID success starts BP page");
        int before=posts.get(); receive(gatt,characteristics[0],new byte[]{0x51,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0});
        receive(gatt,characteristics[0],new byte[]{0x51,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0}); awaitPosts(before+1);
        check(posts.get()==before+1 && gatt.writes.size()==1,"Repeated SOS claims one authenticated POST while history ATT write is active");
        gatt.callbacks.onCharacteristicWrite(gatt,characteristics[1],0); Handler.idle();
        check(gatt.writes.get(1)[0]==0x51,"SOS ACK follows in-flight history command with no overlapping ATT write");
        gatt.callbacks.onCharacteristicWrite(gatt,characteristics[1],0); Handler.idle();
        byte[] bp=BLEBackgroundHistory.command(0x14,1794873000); bp[5]=80;bp[6]=120;bp[7]=70;receive(gatt,characteristics[0],bp);
        receive(gatt,characteristics[0],BLEBackgroundHistory.command(0x14,0xffffffffL)); awaitPosts(before+2);
        JSONObject upload=bodies.get(bodies.size()-1).getJSONArray("readings").getJSONObject(0);
        check("bpw080706030201".equals(upload.optString("serial")) && "bp".equals(upload.optString("readingType")),"Native upload uses System ID identity and BP metadata");
        check(BLEBackgroundStore.current.cursor("bpw080706030201",BLEBackgroundHistory.BP).optLong("timestamp")==1794873000,"Production HTTP 2xx completion persists raw cursor");
        check(gatt.writes.get(gatt.writes.size()-1)[0]==0x2d,"Independent PO reader follows BP upload");
        service.onDestroy(); BLEBackgroundStore.current=new BLEBackgroundRecovery(memory); service=service(); gatt=recover(service); characteristics=subscribe(gatt,false);
        before=posts.get();receive(gatt,characteristics[0],new byte[]{0x51,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0});
        check(posts.get()==before && gatt.writes.size()==1,"Immediate SOS retransmission after production service restart is acknowledged without duplicate submission");
        gatt.failClose=true; memory.failDelete=true; service.revoke(); Handler.advance(5000);
        check(service.ownsBluetooth() && !BLEBackgroundStore.current.active(System.currentTimeMillis()/1000.0),"Failed teardown retains ownership but revokes monitoring authorization");
        before=posts.get();receive(gatt,characteristics[0],new byte[]{0x51,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0});check(posts.get()==before,"Revoked service rejects notifications even when GATT close fails");
        memory.failDelete=false;gatt.failClose=false;service.revoke();Handler.advance(5000);check(!service.ownsBluetooth(),"Explicit teardown retry releases GATT");service.onDestroy();
    }
    private static void authenticationFailure() throws Exception {
        RecoveryHistoryTests.Memory memory=new RecoveryHistoryTests.Memory();setup(memory,false);
        BLEBackgroundService service=service();BluetoothGatt gatt=recover(service);BluetoothGattCharacteristic[] characteristics=subscribe(gatt,false);
        codes.add(401);int before=posts.get();receive(gatt,characteristics[0],new byte[]{0x51,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0});awaitPosts(before+1);
        check(!BLEBackgroundStore.current.active(System.currentTimeMillis()/1000.0),"HTTP authentication rejection revokes native recovery");service.onDestroy();
    }
    public static void main(String[] args) throws Exception {
        URL.setURLStreamHandlerFactory(protocol -> {
            if(!"https".equals(protocol))return null;
            return new URLStreamHandler(){@Override protected URLConnection openConnection(URL url) {
                if(!"example.invalid".equals(url.getHost()))throw new AssertionError("Unexpected endpoint");
                return new HttpURLConnection(url){final ByteArrayOutputStream output=new ByteArrayOutputStream();
                    @Override public void connect(){} @Override public void disconnect(){} @Override public boolean usingProxy(){return false;}
                    @Override public OutputStream getOutputStream(){return output;}
                    @Override public int getResponseCode(){try{bodies.add(new JSONObject(output.toString(StandardCharsets.UTF_8)));}catch(JSONException error){throw new AssertionError(error);} posts.incrementAndGet();Integer code=codes.poll();return code==null?201:code;}
                    @Override public InputStream getInputStream(){return new ByteArrayInputStream("{\"errorFound\":true,\"duplicate_reading\":true}".getBytes(StandardCharsets.UTF_8));}
                    @Override public InputStream getErrorStream(){return getInputStream();}
                };
            }};
        });
        recoveryAndBoot();nativeSOSHistoryAndRevocation();authenticationFailure();
        System.out.println(checks+" production Android service/boot checks passed with mocked Android/BLE/storage/HTTP boundaries.");
    }
}

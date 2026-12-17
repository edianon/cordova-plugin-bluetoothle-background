package com.hme.bluetoothle.background;

import android.app.*;
import android.bluetooth.*;
import android.content.*;
import android.content.res.Resources;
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
    private static final List<String> requests = new CopyOnWriteArrayList<>();
    private static final BlockingQueue<Integer> codes = new LinkedBlockingQueue<>();
    private static final BlockingQueue<String> watchHistoryResponses = new LinkedBlockingQueue<>();
    private static volatile String stepPostResponse;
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
    private static void addressSerialHistory(boolean hostPolicy) throws Exception {
        BLEBackgroundRecovery recovery = setup(new RecoveryHistoryTests.Memory(), true);
        Resources.hostUsesAddressSerial = hostPolicy;
        if (!hostPolicy) {
            JSONObject options = recovery.history(System.currentTimeMillis() / 1000.0);
            options.put("androidSerialSource", "deviceAddress");
            options.put("serialPrefix", "smtest");
            recovery.setHistory(options, System.currentTimeMillis() / 1000.0);
        }
        BLEBackgroundService service = service();
        BluetoothGatt gatt = recover(service);
        BluetoothGattCharacteristic[] characteristics = subscribe(gatt, false);
        check(gatt.reads == 0 && gatt.writes.size() == 1 && gatt.writes.get(0)[0] == 0x14,
            "address mode starts BP history on a watch with no System ID characteristic");
        gatt.callbacks.onCharacteristicWrite(gatt, characteristics[1], 0);
        Handler.idle();
        int before = posts.get();
        byte[] bp = BLEBackgroundHistory.command(0x14, 1794873000);
        bp[5] = 80; bp[6] = 120; bp[7] = 70;
        receive(gatt, characteristics[0], bp);
        receive(gatt, characteristics[0], BLEBackgroundHistory.command(0x14, 0xffffffffL));
        awaitPosts(before + 1);
        JSONObject upload = bodies.get(bodies.size() - 1).getJSONArray("readings").getJSONObject(0);
        String uploadSerial = hostPolicy ? "bpw010203040506" : "smtestbpw010203040506";
        check(uploadSerial.equals(upload.optString("serial")), "BP adds the test prefix to the address-derived upload serial");
        check(recovery.cursor(uploadSerial, BLEBackgroundHistory.BP).optLong("timestamp") == 1794873000,
            "the serial sent to the server also keys the upload cursor");
        if (!hostPolicy) check(recovery.cursor("bpw010203040506", BLEBackgroundHistory.BP).optLong("timestamp") == 0,
            "A test upload does not advance the production cursor");
        service.onDestroy();
        Resources.hostUsesAddressSerial = false;
    }
    private static void authenticationFailure() throws Exception {
        RecoveryHistoryTests.Memory memory=new RecoveryHistoryTests.Memory();setup(memory,false);
        BLEBackgroundService service=service();BluetoothGatt gatt=recover(service);BluetoothGattCharacteristic[] characteristics=subscribe(gatt,false);
        codes.add(401);int before=posts.get();receive(gatt,characteristics[0],new byte[]{0x51,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0});awaitPosts(before+1);
        check(!BLEBackgroundStore.current.active(System.currentTimeMillis()/1000.0),"HTTP authentication rejection revokes native recovery");service.onDestroy();
    }
    private static void watchHistoryUploadResponses() throws Exception {
        JSONArray duplicate = new JSONArray().put(obj("message", "DUPLICATE reading"));
        JSONArray rejected = new JSONArray().put(obj("error", "possible_malformed_reading"));
        JSONArray mixed = new JSONArray().put(duplicate.get(0)).put(rejected.get(0));
        String duplicateReply = obj("rawResponse", obj("errorFound", duplicate)).toString();
        verifyWatchHistoryResponse(409, duplicateReply, false, 1794873000, true);
        verifyWatchHistoryResponse(200, obj("errorFound", rejected).toString(), false, 0, true);
        verifyWatchHistoryResponse(200, obj("errorFound", mixed).toString(), true, 1794873000, true);
        verifyWatchHistoryResponse(401, duplicateReply, false, 0, false);
    }

    private static void verifyWatchHistoryResponse(int status, String response, boolean batch, long expectedCursor,
                                                   boolean remainsAuthorized) throws Exception {
        BLEBackgroundRecovery recovery = setup(new RecoveryHistoryTests.Memory(), true);
        JSONObject options = recovery.history(System.currentTimeMillis() / 1000.0);
        options.put("url", "https://example.invalid/watch-history-test");
        recovery.setHistory(options, 0);
        BLEBackgroundService service = service();
        BluetoothGatt gatt = recover(service);
        BluetoothGattCharacteristic[] characteristics = subscribe(gatt, true);
        gatt.callbacks.onCharacteristicRead(gatt, characteristics[2], new byte[]{1, 2, 3, 0, 0, 6, 7, 8}, 0);
        Handler.idle();
        gatt.callbacks.onCharacteristicWrite(gatt, characteristics[1], 0);
        Handler.idle();
        int before = posts.get();
        int readingCount = batch ? 3 : 1;
        for (int index = readingCount - 1; index >= 0; index--) {
            byte[] reading = BLEBackgroundHistory.command(0x14, 1794873000 + index);
            reading[5] = 80; reading[6] = 120; reading[7] = 70;
            receive(gatt, characteristics[0], reading);
        }
        if (batch) {
            codes.add(201);
            watchHistoryResponses.add("{}");
        }
        codes.add(status);
        watchHistoryResponses.add(response);
        receive(gatt, characteristics[0], BLEBackgroundHistory.command(0x14, 0xffffffffL));
        awaitPosts(before + (batch ? 2 : 1));
        check(bodies.get(bodies.size() - 1).getJSONArray("readings").length() == (batch ? 2 : 1),
            "History retains oldest-first and batch uploads");
        check(recovery.cursor("bpw080706030201", BLEBackgroundHistory.BP).optLong("timestamp") == expectedCursor,
            "Watch history cursor reflects confirmed delivery for HTTP " + status + " " + response);
        check(recovery.active(System.currentTimeMillis() / 1000.0) == remainsAuthorized,
            "History auth rejection still revokes credentials even when the response contains duplicate");
        service.onDestroy();
        watchHistoryResponses.clear();
    }

    private static void uploadNotifications() throws Exception {
        BLEBackgroundRecovery recovery = setup(new RecoveryHistoryTests.Memory(), false);
        JSONObject message = obj("title", "Watch data uploaded", "body", "Blood pressure uploaded");
        recovery.setHistory(obj("session", recovery.session(), "deviceId", ADDRESS, "url", "https://example.invalid/readings",
            "headers", obj("x-auth-token", "synthetic"), "device", "device", "source", "source", "readingType", "bp",
            "uploadNotifications", obj("bloodPressure", message)), 0);
        BLEBackgroundService service = service();
        BluetoothGatt gatt = recover(service);
        BluetoothGattCharacteristic[] characteristics = subscribe(gatt, true);
        gatt.callbacks.onCharacteristicRead(gatt, characteristics[2], new byte[]{1,2,3,0,0,6,7,8}, 0);
        Handler.idle();
        NotificationManager manager = service.getSystemService(NotificationManager.class);
        int postCount = posts.get();
        for (int attempt = 0; attempt < 6; attempt++) {
            if (attempt > 0) receive(gatt, characteristics[0], BLEBackgroundHistory.command(0x73, 2));
            check(gatt.writes.size() == attempt + 1, "BP notification queues a native read");
            gatt.callbacks.onCharacteristicWrite(gatt, characteristics[1], 0);
            Handler.idle();
            byte[] reading = BLEBackgroundHistory.command(0x14, 1794873000 + attempt);
            reading[5] = 80; reading[6] = 120; reading[7] = 70;
            receive(gatt, characteristics[0], reading);
            if (attempt == 2) codes.add(503);
            service.notificationsDenied = attempt == 3;
            if (attempt >= 4) {
                JSONObject update = BLEBackgroundProtocol.copy(recovery.session());
                JSONArray muted = new JSONArray();
                if (attempt == 4) muted.put("bloodPressure");
                update.put("localNotifications", obj("mutedUploads", muted));
                recovery.setSession(update, 0);
            }
            receive(gatt, characteristics[0], BLEBackgroundHistory.command(0x14, 0xffffffffL));
            awaitPosts(++postCount);
            long notifications = manager.delivered.stream().filter(notification -> "bluetoothle_background_uploads".equals(notification.channel)).count();
            long expected = 1;
            if (attempt == 0) expected = 0;
            if (attempt == 5) expected = 2;
            check(notifications == expected, "Only successful, permitted and unmuted watch-triggered uploads post a confirmation");
        }
        Notification confirmation = manager.delivered.get(manager.delivered.size() - 1);
        check(confirmation.title.equals(message.getString("title")) && confirmation.text.equals(message.getString("body")),
            "Native Android notification uses the opt-in text");
        service.onDestroy();
    }
    private static void watchDiagnostics() throws Exception {
        BLEBackgroundRecovery recovery = setup(new RecoveryHistoryTests.Memory(), false);
        JSONObject options = obj("session", recovery.session(), "deviceId", ADDRESS, "url", "https://example.invalid/readings",
            "headers", obj("x-auth-token", "synthetic"), "device", "device", "source", "source", "readingType", "bp");
        recovery.setHistory(options, 0);
        BLEBackgroundService service = service();
        BluetoothGatt gatt = recover(service);
        BluetoothGattCharacteristic notify = subscribe(gatt, false)[0];
        NotificationManager manager = service.getSystemService(NotificationManager.class);
        List<Notification> alerts = manager.delivered;
        int initialCount = alerts.size();

        receive(gatt, notify, BLEBackgroundHistory.command(0x37, 0));
        check(alerts.size() == initialCount, "Diagnostics are silent by default");
        options.put("diagnosticWatchNotifications", true);
        recovery.setHistory(options, 0);
        int postCount = posts.get();
        byte[] changed = BLEBackgroundHistory.command(0x73, 4);
        changed[15] = 0;
        gatt.callbacks.onCharacteristicChanged(gatt, notify, Arrays.copyOf(changed, 8));
        Handler.idle();
        check(alerts.size() == initialCount, "A partial characteristic value does not alert");
        byte[] bundle = new byte[8 + 16 + 16];
        System.arraycopy(changed, 8, bundle, 0, 8);
        System.arraycopy(BLEBackgroundHistory.command(0x07, 0), 0, bundle, 8, 16);
        System.arraycopy(BLEBackgroundHistory.command(0x37, 0), 0, bundle, 24, 16);
        gatt.callbacks.onCharacteristicChanged(gatt, notify, bundle);
        Handler.idle();
        receive(gatt, notify, BLEBackgroundHistory.command(0x14, 0));
        check(posts.get() == postCount && alerts.size() == initialCount + 2,
            "Watch frames alert independently of an upload, and reading replies are silent");
        Notification diagnostic = alerts.get(initialCount);
        check(diagnostic.channel.equals("bluetoothle_background_watch_diagnostics") &&
            diagnostic.title.equals("Watch notification received (test)") &&
            diagnostic.text.equals("73 04 00 00 00 00 00 00 00 00 00 00 00 00 00 00"),
            "The Android diagnostic shows the entire raw frame on its own channel, including an invalid checksum");
        check(!manager.tags.get(initialCount).equals(manager.tags.get(initialCount + 1)), "Bundled diagnostics have distinct notification tags");
        service.notificationsDenied = true;
        receive(gatt, notify, BLEBackgroundHistory.command(0x37, 0));
        check(alerts.size() == initialCount + 2, "Denied notification permission suppresses diagnostics");
        service.onDestroy();
    }

    private static void backgroundSOSAlerts() throws Exception {
        for (int status : new int[]{201, 503, 500}) {
            RecoveryHistoryTests.Memory memory = new RecoveryHistoryTests.Memory();
            BLEBackgroundRecovery recovery = new BLEBackgroundRecovery(memory);
            JSONObject scope = session();
            JSONObject message = obj("title", "Watch SOS sent", "body", "The server received the SOS report from your watch.");
            JSONObject unavailable = obj("title", "Watch SOS", "body", "SOS alert sent but service is not yet available");
            JSONObject sessionOptions = BLEBackgroundProtocol.copy(scope);
            sessionOptions.put("localNotifications", obj("diagnosticUrionFrames", true, "incidentDelivery", message,
                "incidentDeliveryUnavailable", unavailable));
            recovery.setSession(sessionOptions, 0);
            recovery.configure(config(scope), 0);
            recovery.arm(0);
            BLEBackgroundStore.current = new BLEBackgroundRecovery(memory);

            BLEBackgroundService service = service();
            BluetoothGatt gatt = recover(service);
            BluetoothGattCharacteristic[] characteristics = subscribe(gatt, false);
            List<Notification> alerts = service.getSystemService(NotificationManager.class).delivered;
            int initialCount = alerts.size();
            int postCount = posts.get();
            codes.add(status);
            receive(gatt, characteristics[0], BLEBackgroundHistory.command(0x51, 0));
            awaitPosts(postCount + 1);
            check(gatt.writes.size() == 1 && (gatt.writes.get(0)[0] & 255) == 0x51, "SOS still acknowledges without configured history");
            check(alerts.size() == initialCount + (status == 500 ? 1 : 2), "Only 2xx and 503 produce a delivery alert");
            check(alerts.get(initialCount).text.startsWith("51 00 "), "The raw receipt alert is available without configured history");
            if (status == 201) check(alerts.get(initialCount + 1).title.equals("Watch SOS sent"), "The SOS success alert uses the configured message");
            if (status == 503) {
                Notification alert = alerts.get(initialCount + 1);
                check(alert.title.equals(unavailable.getString("title")) && alert.text.equals(unavailable.getString("body")),
                    "HTTP 503 shows the configured service unavailable message");
            }
            service.onDestroy();
        }
    }

    private static void backgroundStepReplacement() throws Exception {
        for (String scenario : Arrays.asList("firstReading", "lookupFailure", "deleteSuccess", "alreadyDeleted", "serverError",
                "second400", "noDeleteResponse", "duplicate409", "duplicate200", "mixedErrors", "postFailure")) {
            int lookupStatus = "lookupFailure".equals(scenario) ? 503 : 200;
            boolean hasMatches = !scenario.equals("firstReading") && lookupStatus == 200;
            int secondDeleteStatus = 204, postStatus = 200;
            stepPostResponse = "";
            if (scenario.equals("alreadyDeleted")) secondDeleteStatus = 404;
            if (scenario.equals("serverError")) secondDeleteStatus = 503;
            if (scenario.equals("second400") || scenario.equals("duplicate409")) secondDeleteStatus = 400;
            if (scenario.equals("noDeleteResponse")) secondDeleteStatus = -1;
            if (scenario.equals("duplicate409")) postStatus = 409;
            if (scenario.equals("postFailure")) postStatus = 500;
            JSONArray errors = new JSONArray().put(obj("error", "duplicate_reading"));
            if (scenario.equals("mixedErrors")) errors.put(obj("error", "possible_malformed_reading"));
            if (scenario.equals("duplicate200") || scenario.equals("mixedErrors")) stepPostResponse = obj("errorFound", errors).toString();
            if (scenario.equals("duplicate409")) stepPostResponse = obj("rawResponse", obj("errorFound", errors)).toString();
            boolean expectPost = lookupStatus == 200 && secondDeleteStatus > 0;
            boolean expectAccepted = expectPost && !scenario.equals("mixedErrors") && !scenario.equals("postFailure");
            BLEBackgroundRecovery recovery = setup(new RecoveryHistoryTests.Memory(), false);
            JSONObject scope = BLEBackgroundProtocol.copy(recovery.session());
            scope.put("localNotifications", obj("diagnosticUrionFrames", true));
            recovery.setSession(scope, 0);
            JSONObject headers = obj("x-auth-token", "synthetic");
            String historyPath = hasMatches ? "/step-history-existing" : "/step-history";
            recovery.setHistory(obj("session", recovery.session(), "deviceId", ADDRESS, "url", "https://example.invalid/readings",
                "headers", headers, "device", "device", "source", "source", "readingType", "bp",
                "steps", obj("readingType", "activity", "historyUrl", "https://example.invalid" + historyPath, "historyHeaders", headers),
                "uploadNotifications", obj("steps", obj("title", "Watch data uploaded", "body", "Steps uploaded."))), 0);
            BLEBackgroundService service = service();
            BluetoothGatt gatt = recover(service);
            BluetoothGattCharacteristic[] characteristics = subscribe(gatt, true);
            gatt.callbacks.onCharacteristicRead(gatt, characteristics[2], new byte[]{1, 2, 3, 0, 0, 6, 7, 8}, 0);
            Handler.idle();
            gatt.callbacks.onCharacteristicWrite(gatt, characteristics[1], 0);
            Handler.idle();
            receive(gatt, characteristics[0], BLEBackgroundHistory.command(0x14, 0xffffffffL));
            List<Notification> alerts = service.getSystemService(NotificationManager.class).delivered;
            int initialCount = alerts.size();
            int requestsBefore = posts.get(), bodiesBefore = bodies.size();
            receive(gatt, characteristics[0], BLEBackgroundHistory.command(0x73, 4));
            check(gatt.writes.size() == 2 && gatt.writes.get(1)[0] == 0x07, "A valid step trigger requests today's activity");
            gatt.callbacks.onCharacteristicWrite(gatt, characteristics[1], 0);
            Handler.idle();
            codes.add(lookupStatus);
            if (hasMatches) { codes.add(204); codes.add(secondDeleteStatus); }
            if (expectPost) codes.add(postStatus);
            receive(gatt, characteristics[0], new byte[]{7, 1, 0, 0x26, 0x12, 0x03, 0, 0x10, 0, 0, 0, 0, 0, 0, 0, 0});
            receive(gatt, characteristics[0], new byte[]{7, 0, 0, 0x26, 0x12, 0x03, 0, 0x10, 0, 0, 23, 0, 0, 0, 48, 0});
            List<String> expected = new ArrayList<>();
            expected.add("GET " + historyPath);
            if (hasMatches) { expected.add("DELETE /readings/matching"); expected.add("DELETE /readings/second"); }
            if (expectPost) expected.add("POST /readings");
            awaitPosts(requestsBefore + expected.size());
            check(requests.subList(requestsBefore, requests.size()).equals(expected),
                "Only exact daily matches receive DELETEs, and a missing response stops the POST: " + scenario);
            check(alerts.size() == initialCount + 2, "Step receipt and workflow outcome appear independently");
            Notification outcome = alerts.get(initialCount + 1);
            check(bodies.size() == bodiesBefore + (expectPost ? 1 : 0), "One POST per attempted upload");
            if (expectAccepted) {
                check(outcome.title.equals("Watch data uploaded"), "Accepted step upload: " + scenario);
            } else {
                String reason = "Could not upload the step total. HTTP " + postStatus + ".";
                if (lookupStatus == 503) reason = "Could not look up the existing step total. HTTP 503.";
                if (secondDeleteStatus == -1) reason = "No HTTP response to the step deletion.";
                check(outcome.title.equals("Watch steps upload (test)") && outcome.text.equals(reason), "Correct failure stage: " + scenario);
            }
            service.onDestroy();
        }
    }

    private static void backgroundGlucoseWithoutWatch() throws Exception {
        setup(new RecoveryHistoryTests.Memory(), false).revoke();
        BLEBackgroundStore.glucoseOptions = obj("deviceId", ADDRESS, "session", session(), "patientId", "runtime-account",
            "url", "https://example.invalid/glucose", "headers", obj("x-auth-token", "synthetic"),
            "serialPrefix", "smtest",
            "device", "EMPECS", "readingType", "gl", "source", "mobile", "notifyReceived", true, "notifyUpload", true);
        BLEBackgroundService service = service();
        BluetoothGatt gatt = recover(service);
        BluetoothGattService measurement = new BluetoothGattService(BLEBackgroundProtocol.uuid("1808"));
        BluetoothGattService information = new BluetoothGattService(BLEBackgroundProtocol.uuid("180A"));
        gatt.services.put(measurement.getUuid(), measurement);
        gatt.services.put(information.getUuid(), information);
        BluetoothGattCharacteristic glucose = new BluetoothGattCharacteristic(measurement, BLEBackgroundProtocol.uuid("2A18"));
        glucose.properties = BluetoothGattCharacteristic.PROPERTY_INDICATE;
        BluetoothGattCharacteristic clock = new BluetoothGattCharacteristic(measurement, BLEBackgroundProtocol.uuid("2A08"));
        BluetoothGattCharacteristic serial = new BluetoothGattCharacteristic(information, BLEBackgroundProtocol.uuid("2A25"));
        gatt.callbacks.onConnectionStateChange(gatt, 0, BluetoothProfile.STATE_CONNECTED); Handler.idle();
        gatt.callbacks.onConnectionStateChange(gatt, 0, BluetoothProfile.STATE_CONNECTED); Handler.idle();
        NotificationManager notifications = service.getSystemService(NotificationManager.class);
        check(gatt.discoveries == 1 && notifications.delivered.size() == 1 &&
            notifications.delivered.get(0).title.equals("Glucose meter connected"), "A confirmed connection posts one alert by default");
        gatt.callbacks.onServicesDiscovered(gatt, 0); Handler.idle();
        check(gatt.subscriptions == 0 && gatt.writes.size() == 1 && gatt.writes.get(0).length == 7,
            "EMPECS writes the phone clock before subscribing");
        gatt.callbacks.onCharacteristicWrite(gatt, clock, 0); Handler.idle();
        check(gatt.subscriptions == 1 && gatt.writes.size() == 1, "EMPECS subscribes after the clock write without a RACP request");
        gatt.callbacks.onDescriptorWrite(gatt, glucose.getDescriptor(BLEBackgroundProtocol.uuid("2902")), 0); Handler.idle();
        byte[] packet = {0x42, 0, 0, (byte) 0xea, 7, 12, 14, 10, 15, 59, 0, 0, 110, (byte) 0xb0, 0};
        int before = posts.get();
        gatt.callbacks.onCharacteristicChanged(gatt, glucose, packet); Handler.idle();
        check(gatt.reads == 1 && posts.get() == before, "Live packet awaits meter serial");
        stepPostResponse = "{}";
        gatt.callbacks.onCharacteristicRead(gatt, serial, new byte[]{'M', '1'}, 0); Handler.idle();
        awaitPosts(before + 1);
        JSONObject reading = bodies.get(bodies.size() - 1).getJSONArray("readings").getJSONObject(0);
        check(reading.getString("serial").equals("smtestM1") && reading.getJSONObject("readingValue").getInt("glucose") == 110,
            "Native upload uses the live meter value and serial in the foreground payload format");
        check(notifications.delivered.size() == 3 && notifications.delivered.get(1).title.equals("Glucose reading received") &&
            notifications.delivered.get(2).title.equals("Glucose reading uploaded") &&
            notifications.delivered.get(2).text.equals("A new glucose reading has been uploaded."),
            "Receipt and new upload each post their enabled notification");
        stepPostResponse = "{\"message\":\"DUPLICATE reading\"}";
        codes.add(409);
        gatt.callbacks.onCharacteristicChanged(gatt, glucose, packet); Handler.idle();
        awaitPosts(before + 2);
        check(notifications.delivered.size() == 4 && notifications.delivered.get(3).title.equals("Glucose reading received"), "Duplicate reports reception only");
        packet[1] = 4;
        gatt.callbacks.onCharacteristicChanged(gatt, glucose, packet); Handler.idle();
        check(posts.get() == before + 2 && notifications.delivered.size() == 4, "Stored packet produces no upload or alert");
        gatt.callbacks.onConnectionStateChange(gatt, 0, BluetoothProfile.STATE_DISCONNECTED); Handler.idle();
        gatt.callbacks.onConnectionStateChange(gatt, 0, BluetoothProfile.STATE_DISCONNECTED); Handler.idle();
        check(gatt.closed && notifications.delivered.size() == 5 &&
            notifications.delivered.get(4).title.equals("Glucose meter disconnected"), "A lost connection posts one disconnect alert by default");
        service.activate();
        BluetoothGatt reconnected = service.getSystemService(BluetoothManager.class).adapter.device.gatt;
        reconnected.callbacks.onConnectionStateChange(reconnected, 0, BluetoothProfile.STATE_CONNECTED); Handler.idle();
        service.suspend(error -> check(error == null, "Glucose releases GATT on foreground handoff"));
        check(reconnected.closed && !service.ownsBluetooth() && notifications.delivered.size() == 6,
            "Foreground handoff releases ownership silently");
        service.configureReading(BLEBackgroundReadingMonitor.Kind.GLUCOSE,
            new JSONObject(BLEBackgroundStore.glucoseOptions.toString()).put("notifyConnection", false));
        service.activate();
        BluetoothGatt muted = service.getSystemService(BluetoothManager.class).adapter.device.gatt;
        muted.callbacks.onConnectionStateChange(muted, 0, BluetoothProfile.STATE_CONNECTED); Handler.idle();
        muted.callbacks.onConnectionStateChange(muted, 0, BluetoothProfile.STATE_DISCONNECTED); Handler.idle();
        check(notifications.delivered.size() == 6, "Disabling connection alerts mutes connect and disconnect");
        service.onDestroy();
        BLEBackgroundStore.glucoseOptions = null;
        stepPostResponse = null;
    }

    private static void backgroundTemperatureWithoutWatch() throws Exception {
        setup(new RecoveryHistoryTests.Memory(), false).revoke();
        String address = "11:22:33:44:AB:CD";
        JSONObject options = obj("deviceId", address, "session", session(), "patientId", "runtime-account",
            "url", "https://example.invalid/temperature", "headers", obj("x-auth-token", "synthetic"),
            "device", "jumper", "readingType", "temperature", "source", "mobile", "notifyReceived", true, "notifyUpload", true);
        check(BLEBackgroundReadingMonitor.valid(new JSONObject(options.toString()).put("deviceId", "wrong")) == null,
            "Reject an invalid Android Bluetooth address");
        for (boolean legacy : new boolean[]{false, true}) {
            BLEBackgroundStore.thermometerOptions = legacy ?
                new JSONObject(options.toString()).put("serial", "ignored").put("serialPrefix", "smtest") : options;
            BLEBackgroundService service = service();
            BluetoothGatt gatt = recover(service);
            UUID serviceId = BLEBackgroundProtocol.uuid(legacy ? "cdeacb80-5235-4c07-8846-93a37ee6b86d" : "FFF0");
            UUID characteristic = BLEBackgroundProtocol.uuid(legacy ? "cdeacb81-5235-4c07-8846-93a37ee6b86d" : "FFF3");
            BluetoothGattService measurement = new BluetoothGattService(serviceId);
            gatt.services.put(serviceId, measurement);
            BluetoothGattCharacteristic thermometer = new BluetoothGattCharacteristic(measurement, characteristic);
            gatt.callbacks.onConnectionStateChange(gatt, 0, BluetoothProfile.STATE_CONNECTED);
            gatt.callbacks.onServicesDiscovered(gatt, 0);
            Handler.idle();
            check(gatt.subscriptions == 1 && gatt.reads == 0 && gatt.writes.isEmpty(),
                "Thermometer subscribes to the live characteristic without reading serial or writing to GATT");
            int before = posts.get();
            byte[] valid = {(byte) 0xaa, 0x33, 0x0e, 0x24, 0x0f};
            gatt.callbacks.onCharacteristicChanged(gatt, thermometer, valid);
            Handler.idle();
            check(posts.get() == before, "Early temperature waits for subscription confirmation");
            stepPostResponse = "{}";
            gatt.callbacks.onDescriptorWrite(gatt, thermometer.getDescriptor(BLEBackgroundProtocol.uuid("2902")), 0);
            Handler.idle();
            awaitPosts(before + 1);
            JSONObject reading = bodies.get(bodies.size() - 1).getJSONArray("readings").getJSONObject(0);
            String uploadSerial = legacy ? "smtestjtm11223344abcd" : "jtm11223344abcd";
            check(reading.getString("serial").equals(uploadSerial) && reading.getString("manual").equals("false") &&
                reading.getString("device").equals("jumper") && reading.getString("timezone").equals(java.time.ZoneId.systemDefault().getId()) &&
                reading.getJSONObject("readingValue").getDouble("temperature") == 36.2 && reading.getJSONArray("value").getDouble(0) == 36.2,
                "Native payload matches the foreground temperature reading");
            java.time.Instant.parse(reading.getString("date"));
            NotificationManager manager = service.getSystemService(NotificationManager.class);
            List<Notification> alerts = manager.delivered;
            check(alerts.size() == 3 && alerts.get(0).title.equals("Thermometer connected") &&
                alerts.get(1).title.equals("Temperature reading received") &&
                alerts.get(2).text.equals("A new temperature reading has been uploaded."),
                "Connection, testing receipt and stored reading post separate alerts");
            gatt.callbacks.onCharacteristicChanged(gatt, thermometer, new byte[]{(byte) 0xaa, 0x55, 0x0e, 0x24, 0x31});
            gatt.callbacks.onCharacteristicChanged(gatt, thermometer, new byte[]{(byte) 0xaa, 0x33, 0x0e, 0x24, 0x00});
            Handler.idle();
            check(posts.get() == before + 1 && alerts.size() == 3, "Object mode and invalid checksums produce no upload or alert");
            stepPostResponse = "{\"message\":\"DUPLICATE reading\"}";
            codes.add(409);
            gatt.callbacks.onCharacteristicChanged(gatt, thermometer, valid);
            Handler.idle();
            awaitPosts(before + 2);
            check(alerts.size() == 4 && alerts.get(3).title.equals("Temperature reading received"), "A duplicate is delivered silently");
            gatt.callbacks.onConnectionStateChange(gatt, 0, BluetoothProfile.STATE_DISCONNECTED);
            Handler.idle();
            check(gatt.closed && alerts.get(alerts.size() - 1).title.equals("Thermometer disconnected"), "A lost thermometer connection alerts and releases its GATT client");
            service.onDestroy();
        }
        setup(new RecoveryHistoryTests.Memory(), false);
        BLEBackgroundStore.thermometerOptions = options;
        BLEBackgroundStore.glucoseOptions = new JSONObject(options.toString()).put("deviceId", "22:33:44:55:66:77");
        BLEBackgroundService shared = service();
        BluetoothGatt watch = recover(shared);
        BluetoothAdapter adapter = shared.getSystemService(BluetoothManager.class).adapter;
        BluetoothGatt temperatureGatt = adapter.devices.get(address).gatt;
        BluetoothGatt glucoseGatt = adapter.devices.get("22:33:44:55:66:77").gatt;
        check(watch != temperatureGatt && watch != glucoseGatt && temperatureGatt != glucoseGatt,
            "Watch, glucose and temperature use separate connections in one service");
        subscribe(watch, false);
        shared.configureReading(BLEBackgroundReadingMonitor.Kind.THERMOMETER, null);
        check(temperatureGatt.closed && !watch.closed && !glucoseGatt.closed && shared.ownsBluetooth(),
            "Revoking only the thermometer leaves the watch and glucose connected");
        shared.suspend(error -> check(error == null, "The shared foreground handoff succeeds"));
        watch.callbacks.onConnectionStateChange(watch, 0, BluetoothProfile.STATE_DISCONNECTED);
        Handler.idle();
        check(watch.closed && glucoseGatt.closed && !shared.ownsBluetooth(), "Foreground handoff closes every remaining GATT client");
        shared.onDestroy();
        BLEBackgroundStore.glucoseOptions = null;
        BLEBackgroundStore.thermometerOptions = null;
        stepPostResponse = null;
    }

    private static void backgroundOximeterFinalReading() throws Exception {
        setup(new RecoveryHistoryTests.Memory(), false).revoke();
        BLEBackgroundStore.oximeterOptions = obj("deviceId", "11:22:33:44:AB:CD", "session", session(), "patientId", "runtime-account",
            "url", "https://example.invalid/oxygen", "headers", obj("x-auth-token", "synthetic"),
            "serialPrefix", "smtest",
            "device", "jumper", "readingType", "oxygen", "source", "mobile", "notifyReceived", true, "notifyUpload", true);
        BLEBackgroundService service = service();
        BluetoothGatt gatt = recover(service);
        UUID serviceId = BLEBackgroundProtocol.uuid("cdeacb80-5235-4c07-8846-93a37ee6b86d");
        BluetoothGattService measurement = new BluetoothGattService(serviceId);
        gatt.services.put(serviceId, measurement);
        BluetoothGattCharacteristic oximeter = new BluetoothGattCharacteristic(measurement,
            BLEBackgroundProtocol.uuid("cdeacb81-5235-4c07-8846-93a37ee6b86d"));
        gatt.callbacks.onConnectionStateChange(gatt, 0, BluetoothProfile.STATE_CONNECTED);
        gatt.callbacks.onServicesDiscovered(gatt, 0);
        gatt.callbacks.onDescriptorWrite(gatt, oximeter.getDescriptor(BLEBackgroundProtocol.uuid("2902")), 0);
        Handler.idle();
        check(gatt.subscriptions == 1 && gatt.reads == 0 && gatt.writes.isEmpty(), "Jumper oximeter subscribes to live data");
        int before = posts.get();
        List<Notification> alerts = service.getSystemService(NotificationManager.class).delivered;
        byte[] invalidPacket = {(byte) 0x81, 0, 0};
        gatt.callbacks.onCharacteristicChanged(gatt, oximeter, invalidPacket);
        Handler.idle();
        Handler.advance(2000);
        check(alerts.size() == 1 && posts.get() == before, "Invalid samples stay silent");
        gatt.callbacks.onCharacteristicChanged(gatt, oximeter, new byte[]{(byte) 0x81, 80, 96});
        Handler.idle();
        check(alerts.size() == 2 && alerts.get(1).title.equals("Pulse oximeter reading started") &&
            alerts.get(1).text.equals("Your reading will be uploaded after you remove your finger from the pulse oximeter."),
            "The first sample posts the finger-removal instructions");
        for (int index = 0; index < 4; index++) {
            Handler.advance(450);
            gatt.callbacks.onCharacteristicChanged(gatt, oximeter, invalidPacket);
            Handler.idle();
        }
        Handler.advance(200);
        check(posts.get() == before && alerts.size() == 2, "Out-of-range samples keep an active stream open");
        byte[] finalPacket = {(byte) 0x81, 83, 98};
        gatt.callbacks.onCharacteristicChanged(gatt, oximeter, finalPacket);
        Handler.idle();
        Handler.advance(1500);
        gatt.callbacks.onCharacteristicChanged(gatt, oximeter, invalidPacket);
        Handler.idle();
        Handler.advance(1999);
        check(posts.get() == before && alerts.size() == 2, "New samples delay upload and produce no extra start notification");
        gatt.callbacks.onCharacteristicChanged(gatt, oximeter, new byte[]{(byte) 0x80, 0, 0});
        Handler.idle();
        stepPostResponse = "{}";
        Handler.advance(1);
        awaitPosts(before + 1);
        JSONObject reading = bodies.get(bodies.size() - 1).getJSONArray("readings").getJSONObject(0);
        check(reading.getString("serial").equals("smtestjpo11223344abcd") && reading.getJSONArray("value").getInt(0) == 98 &&
            reading.getJSONArray("value").getInt(1) == 83 && reading.getJSONObject("readingValue").getInt("spo2") == 98 &&
            reading.getJSONObject("readingValue").getInt("pulseRate") == 83, "Only the last pair is posted under the address-derived serial");
        check(alerts.size() == 4 && alerts.get(2).title.equals("Blood oxygen reading received") &&
            alerts.get(3).title.equals("Blood oxygen reading uploaded"), "Final receipt and upload are reported once");
        gatt.callbacks.onCharacteristicChanged(gatt, oximeter, finalPacket);
        Handler.idle();
        check(alerts.size() == 5 && alerts.get(4).title.equals("Pulse oximeter reading started"), "A new stream gets a new prompt");
        gatt.callbacks.onConnectionStateChange(gatt, 0, BluetoothProfile.STATE_DISCONNECTED);
        Handler.idle();
        Handler.advance(2000);
        check(posts.get() == before + 1 && alerts.get(alerts.size() - 1).title.equals("Pulse oximeter disconnected"),
            "An interrupted stream is discarded at disconnect");
        service.onDestroy();

        BLEBackgroundStore.oximeterOptions.put("notifyStarted", false);
        BLEBackgroundService mutedService = service();
        BluetoothGatt mutedGatt = recover(mutedService);
        mutedGatt.services.put(serviceId, measurement);
        mutedGatt.callbacks.onConnectionStateChange(mutedGatt, 0, BluetoothProfile.STATE_CONNECTED);
        mutedGatt.callbacks.onServicesDiscovered(mutedGatt, 0);
        mutedGatt.callbacks.onDescriptorWrite(mutedGatt, oximeter.getDescriptor(BLEBackgroundProtocol.uuid("2902")), 0);
        mutedGatt.callbacks.onCharacteristicChanged(mutedGatt, oximeter, finalPacket);
        Handler.idle();
        Handler.advance(2000);
        awaitPosts(before + 2);
        List<Notification> mutedAlerts = mutedService.getSystemService(NotificationManager.class).delivered;
        check(mutedAlerts.size() == 3 && mutedAlerts.get(2).title.equals("Blood oxygen reading uploaded"),
            "Turning off the prompt still allows diagnostic receipt and upload confirmation");
        mutedService.onDestroy();
        BLEBackgroundStore.oximeterOptions = null;
        stepPostResponse = null;
    }

    public static void main(String[] args) throws Exception {
        URL.setURLStreamHandlerFactory(protocol -> {
            if(!"https".equals(protocol))return null;
            return new URLStreamHandler(){@Override protected URLConnection openConnection(URL url) {
                if(!"example.invalid".equals(url.getHost()))throw new AssertionError("Unexpected endpoint");
                return new HttpURLConnection(url){final ByteArrayOutputStream output=new ByteArrayOutputStream();
                    @Override public void connect(){} @Override public void disconnect(){} @Override public boolean usingProxy(){return false;}
                    @Override public OutputStream getOutputStream(){return output;}
                    @Override public int getResponseCode() throws IOException {
                        try {
                            if (output.size() > 0) bodies.add(new JSONObject(output.toString(StandardCharsets.UTF_8)));
                        } catch (JSONException error) { throw new AssertionError(error); }
                        requests.add(getRequestMethod() + " " + url.getPath());
                        posts.incrementAndGet();
                        Integer code = codes.poll();
                        if (code != null && code == -1) throw new SocketTimeoutException();
                        return code == null ? 201 : code;
                    }
                    @Override public InputStream getInputStream() {
                        if ("/watch-history-test".equals(url.getPath())) {
                            String body = watchHistoryResponses.remove();
                            return new ByteArrayInputStream(body.getBytes(StandardCharsets.UTF_8));
                        }
                        String body = "{}";
                        if (stepPostResponse != null && "POST".equals(getRequestMethod())) body = stepPostResponse;
                        if ("GET".equals(getRequestMethod())) {
                            JSONArray rows = new JSONArray();
                            if ("/step-history-existing".equals(url.getPath())) {
                                String date = "";
                                for (String field : url.getQuery().split("&")) {
                                    if (field.startsWith("start_date=")) {
                                        date = URLDecoder.decode(field.substring("start_date=".length()), StandardCharsets.UTF_8);
                                    }
                                }
                                rows.put(obj("deviceSerial", "bpw080706030201", "readingId", "matching", "date", date));
                                rows.put(obj("deviceSerial", "bpw080706030201", "readingId", "second", "date", date));
                                rows.put(obj("deviceSerial", "other-watch", "readingId", "other-device", "date", date));
                                rows.put(obj("deviceSerial", "bpw080706030201", "readingId", "other-day", "date", "2000-01-01T00:00:00Z"));
                            }
                            body = obj("data", rows).toString();
                        }
                        return new ByteArrayInputStream(body.getBytes(StandardCharsets.UTF_8));
                    }
                    @Override public InputStream getErrorStream(){return getInputStream();}
                };
            }};
        });
        recoveryAndBoot();nativeSOSHistoryAndRevocation();addressSerialHistory(false);addressSerialHistory(true);
        authenticationFailure();watchHistoryUploadResponses();uploadNotifications();watchDiagnostics();
        backgroundSOSAlerts();
        backgroundStepReplacement();
        backgroundGlucoseWithoutWatch();
        backgroundTemperatureWithoutWatch();
        backgroundOximeterFinalReading();
        System.out.println(checks+" production Android service/boot checks passed with mocked Android/BLE/storage/HTTP boundaries.");
    }
}

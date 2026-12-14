package com.hme.bluetoothle.background;

import org.json.*;
import java.time.*;
import java.util.*;

/** Synthetic watch records, process snapshots, storage failures and controlled HTTP completions. */
public final class RecoveryHistoryTests {
    private static int checks;
    private static final double NOW = 1794873600;
    private static final String WATCH = "01:02:03:04:05:06";
    private static JSONObject obj(Object... pairs) { return BLEBackgroundProtocol.object(pairs); }
    private static void check(boolean value, String message) { checks++; if (!value) throw new AssertionError(message); }
    private static JSONObject session(String account) { return obj("accountId", account, "expiresAt", NOW + 10000); }
    private static JSONObject config() {
        return obj("deviceId", WATCH, "serviceUuid", "AB00", "notifyCharacteristicUuid", "AB01", "writeCharacteristicUuid", "AB02",
            "packetLength", 16, "checksum", "sum8", "restoration", session("A"),
            "rules", new JSONArray().put(obj("id", "sos", "match", obj("offset", 0, "bytes", new JSONArray().put(0x51)), "quietPeriodMs", 10000,
                "acknowledgement", obj("mode", "echo", "maxAttempts", 3))), "reporting", obj("url", "https://example.invalid/sos"));
    }
    private static JSONObject options() {
        return obj("deviceId", WATCH, "session", session("A"), "url", "https://example.invalid/readings", "headers", obj("x-auth-token", "synthetic"),
            "device", "6a91bf3586b3230b001b25d7", "source", "5be9a0e03d320b73e5f7aa71", "readingType", "5bb306382598931ffbd1b624", "poReadingType", "5bb306382598931ffbd1b626");
    }
    static final class Memory implements BLEBackgroundRecovery.Storage {
        JSONObject state = obj(), cursors = obj(); boolean blocked, failSave, failDelete, failCursor;
        @Override public JSONObject load() { return blocked ? obj() : BLEBackgroundProtocol.copy(state); }
        @Override public void save(JSONObject value) throws Exception { if (failSave) throw new Exception("storage unavailable"); state = BLEBackgroundProtocol.copy(value); blocked = false; }
        @Override public void invalidate() throws Exception { blocked = true; if (failDelete) throw new Exception("delete failed"); state = obj(); }
        @Override public JSONObject loadCursors() { return BLEBackgroundProtocol.copy(cursors); }
        @Override public void saveCursors(JSONObject value) throws Exception { if (failCursor) throw new Exception("cursor unavailable"); cursors = BLEBackgroundProtocol.copy(value); }
    }
    private static BLEBackgroundRecovery armed(Memory storage) throws Exception {
        BLEBackgroundRecovery recovery = new BLEBackgroundRecovery(storage); recovery.setSession(session("A"), NOW); recovery.configure(config(), NOW); recovery.arm(NOW); recovery.setHistory(options(), NOW); return recovery;
    }
    private static void recovery() throws Exception {
        Memory storage = new Memory(); BLEBackgroundRecovery recovery = armed(storage);
        check(new BLEBackgroundRecovery(storage).active(NOW), "Process restart restores saved enabled state and credential scope");
        check(new BLEBackgroundRecovery(storage).history(NOW) != null, "Reboot/unlock can reload authenticated history without JS");
        check(!recovery.active(NOW + 10001), "Expired credentials reject recovery independently of preference");
        check(recovery.history(NOW + 10001) == null, "Expired history configuration cannot upload");
        recovery.revoke(); check(!new BLEBackgroundRecovery(storage).active(NOW), "Disable prevents process and reboot recovery");
        recovery = armed(storage); recovery.setSession(session("B"), NOW);
        check(!recovery.active(NOW) && recovery.configuration() == null, "Account change revokes old watch/request");
        recovery = armed(storage); recovery.setSession(null, NOW);
        check(!new BLEBackgroundRecovery(storage).active(NOW) && recovery.history(NOW) == null, "Logout clears credentials and history");
        recovery = armed(storage); recovery.setSession(obj("accountId", "A", "expiresAt", NOW - 1), NOW);
        check(!recovery.active(NOW), "Expired session notification disarms immediately");
        recovery = armed(storage); storage.failDelete = true;
        try { recovery.revoke(); throw new AssertionError("expected failed deletion"); } catch (Exception expected) { checks++; }
        check(!recovery.active(NOW) && !new BLEBackgroundRecovery(storage).active(NOW), "Failed deletion stays revoked in memory and persistent tombstone");
        storage.failDelete = false; recovery = armed(storage); storage.failSave = true;
        check(!recovery.saveIncidents(obj(), NOW), "Incident persistence failure is explicit"); storage.failSave = false;
        recovery.setSession(obj("accountId", "A", "expiresAt", NOW + 20000), NOW);
        check(!recovery.active(NOW), "Replacement credential scope requires fresh request preparation");
        check(!BLEBackgroundRecovery.canRestore(obj("armed", true, "session", session("B"), "configuration", config()), NOW), "Mismatched account cannot recover");
        check(!BLEBackgroundRecovery.validSession(obj("accountId", "A", "expiresAt", "4000000000"), NOW), "String expiry is invalid");
        recovery = armed(storage);
        JSONObject row = obj("timestamp", 123, "payload", obj("readingValue", obj("spo2", 96)));
        check(recovery.saveCursor("bpwfirst", BLEBackgroundHistory.PO, row, NOW), "Successful PO request cursor saved");
        check(recovery.cursor("bpwfirst", BLEBackgroundHistory.PO).optInt("spo2") == 96, "PO value is persisted with timestamp");
        check(recovery.cursor("bpwfirst", BLEBackgroundHistory.BP).length() == 0 && recovery.cursor("bpwsecond", BLEBackgroundHistory.PO).length() == 0, "Independent watch/type progress");
        recovery.setSession(session("B"), NOW);
        check(recovery.cursor("bpwfirst", BLEBackgroundHistory.PO).length() == 0, "Independent account progress");
        recovery.setSession(session("A"), NOW);
        check(recovery.cursor("bpwfirst", BLEBackgroundHistory.PO).optLong("timestamp") == 123, "Switching accounts preserves each account's cursor");
        recovery = armed(storage); recovery.saveIncidents(obj("test-claim", true), NOW); recovery.configure(config(), NOW); recovery.arm(NOW);
        check(recovery.snapshot().getJSONObject("incidents").optBoolean("test-claim"), "Compatible foreground reconfiguration retains durable claims");
        JSONObject reordered = config(); JSONObject rule = reordered.getJSONArray("rules").getJSONObject(0);
        JSONObject reorderedRule = obj("acknowledgement", rule.getJSONObject("acknowledgement"), "quietPeriodMs", 10000, "match", rule.getJSONObject("match"), "id", "sos");
        reordered.put("rules", new JSONArray().put(reorderedRule)); recovery.configure(reordered, NOW); recovery.arm(NOW);
        check(recovery.snapshot().getJSONObject("incidents").optBoolean("test-claim"), "JSON key order cannot reset a compatible incident claim");
        recovery.revoke(); recovery.configure(config(), NOW); recovery.arm(NOW);
        check(!recovery.snapshot().has("incidents"), "Explicit disable clears claims for a deliberate re-enable");
        JSONObject invalid = options().put("url", "http://example.invalid/readings");
        try { BLEBackgroundHistory.validateOptions(invalid); throw new AssertionError("expected HTTPS"); } catch (IllegalArgumentException expected) { checks++; }
    }
    private static byte[] bp(long timestamp, int systolic, int diastolic, int pulse) {
        byte[] bytes = BLEBackgroundHistory.command(0x14, timestamp); bytes[5] = (byte)diastolic; bytes[6] = (byte)systolic; bytes[7] = (byte)pulse; return BLEBackgroundHistory.checksum(bytes);
    }
    private static byte[] index(int count, int interval) { byte[] bytes = new byte[16]; bytes[0] = 0x2d; bytes[2] = (byte)count; bytes[3] = (byte)interval; return BLEBackgroundHistory.checksum(bytes); }
    private static byte[] oxygen(LocalDate day, int... samples) {
        long timestamp = day.atStartOfDay(BLEBackgroundHistory.MANILA).toEpochSecond();
        byte[] bytes = new byte[16]; bytes[0] = 0x2d; bytes[1] = 1;
        for (int i = 0; i < 4; i++) bytes[2 + i] = (byte)(timestamp >>> (8 * i));
        for (int i = 0; i < samples.length; i++) bytes[6 + i] = (byte)samples[i];
        return BLEBackgroundHistory.checksum(bytes);
    }
    private static void parsing() throws Exception {
        check("bpw080706030201".equals(BLEBackgroundHistory.serial(new byte[]{1,2,3,0,0,6,7,8})), "Native System ID layout");
        check(BLEBackgroundHistory.serial(new byte[8]) == null && BLEBackgroundHistory.serial(new byte[]{1,2,3,4,0,6,7,8}) == null, "Invalid/all-zero System ID rejected");
        BLEBackgroundHistory.BloodPressure bp = new BLEBackgroundHistory.BloodPressure(100);
        byte[] command = bp.beginPage(); check(command[0] == 0x14 && command[6] == 50 && command[5] == 0, "BP first page format");
        bp.receive(bp(300, 122, 80, 70)); bp.receive(bp(200, 121, 79, 71)); bp.receive(bp(100, 120, 78, 72)); bp.receive(bp(0xffffffffL,0,0,0));
        List<JSONObject> rows = bp.readings("bpwtest", options(), ZoneId.of("Asia/Manila"));
        check(rows.size() == 2 && rows.get(0).optLong("timestamp") == 200, "BP oldest-first and strict cursor cutoff");
        JSONObject payload = rows.get(0).getJSONObject("payload");
        check(payload.getJSONObject("readingValue").optInt("systolic") == 121 && payload.getJSONObject("readingValue").optInt("diastolic") == 79, "BP field ordering");
        check("false".equals(payload.optString("manual")) && payload.getJSONArray("value").length() == 3, "Upload contract preserves string manual and values");
        bp = new BLEBackgroundHistory.BloodPressure(0); bp.beginPage();
        for (int i = 0; i < 50; i++) bp.receive(bp(1000 - i,120,80,70));
        check(bp.result == BLEBackgroundHistory.Result.NEXT_PAGE, "BP full page requests another");
        command = bp.beginPage(); check(command[5] == 1 && BLEBackgroundHistory.uint32(command, 1) == 951, "BP next page uses raw timestamp anchor");
        for (int i = 0; i < 50; i++) bp.receive(bp(951,120,80,70));
        check(bp.result == BLEBackgroundHistory.Result.FAILED, "BP repeated page fails without progress");
        bp = new BLEBackgroundHistory.BloodPressure(0); bp.beginPage(); bp.receive(bp(100,120,80,70)); bp.receive(bp(101,120,80,70));
        check(bp.result == BLEBackgroundHistory.Result.FAILED && bp.readings("x", options(), ZoneId.of("UTC")).isEmpty(), "Out-of-order BP fails and discards attempt");
        bp = new BLEBackgroundHistory.BloodPressure(0);
        for (int page = 0; page < 10; page++) { bp.beginPage(); for (int i = 0; i < 50; i++) bp.receive(bp(10000 - page * 50 - i,120,80,70)); }
        check(bp.result == BLEBackgroundHistory.Result.FAILED, "BP ten-page bound");
        LocalDate today = Instant.ofEpochSecond((long)NOW).atZone(BLEBackgroundHistory.MANILA).toLocalDate();
        BLEBackgroundHistory.Oxygen po = new BLEBackgroundHistory.Oxygen(0,0,Instant.ofEpochSecond((long)NOW));
        for (int day = 0; day < 30; day++) {
            command = po.beginPage();
            LocalDate requested = Instant.ofEpochSecond(BLEBackgroundHistory.uint32(command,1)).atZone(BLEBackgroundHistory.MANILA).toLocalDate();
            check(requested.equals(today.minusDays(29 - day)), "PO thirty-day Manila window " + day);
            if (day < 29) po.receive(new byte[]{0x2d,(byte)255,0,0,0,0,0,0,0,0,0,0,0,0,0,0});
            else { po.receive(index(2,60)); po.receive(oxygen(today,96,0,97)); }
        }
        rows = po.readings("bpwtest", options(), ZoneId.of("UTC"));
        long midnight = today.atStartOfDay(BLEBackgroundHistory.MANILA).toEpochSecond();
        check(rows.size() == 2 && rows.get(1).optLong("timestamp") == midnight + 7200, "Zero PO samples missing, index supplies hourly interval");
        po = new BLEBackgroundHistory.Oxygen(midnight,96,Instant.ofEpochSecond((long)NOW)); po.beginPage(); po.receive(index(2,30)); po.receive(oxygen(today,98,99));
        rows = po.readings("s", options(), ZoneId.of("UTC"));
        check(rows.size() == 2 && rows.get(0).optLong("timestamp") == midnight && rows.get(1).optLong("timestamp") == midnight + 1800, "PO same timestamp changed value eligible and response interval honored");
        po = new BLEBackgroundHistory.Oxygen(midnight,96,Instant.ofEpochSecond((long)NOW)); po.beginPage(); po.receive(index(2,60)); po.receive(oxygen(today,96));
        check(po.readings("s",options(),ZoneId.of("UTC")).isEmpty(), "Unchanged PO at latest timestamp suppressed");
        po = new BLEBackgroundHistory.Oxygen(midnight,0,Instant.ofEpochSecond((long)NOW)); po.beginPage(); po.receive(index(2,60)); po.receive(oxygen(today.minusDays(1),99));
        check(po.result == BLEBackgroundHistory.Result.FAILED, "PO wrong-day response fails");
        long raw = ZonedDateTime.of(2026,11,17,10,30,0,0,BLEBackgroundHistory.MANILA).toEpochSecond();
        check("2026-11-17T02:30:00.000Z".equals(BLEBackgroundHistory.adjustedDate(raw, BLEBackgroundHistory.MANILA)), "Manila phone conversion");
        check("2026-11-17T10:30:00.000Z".equals(BLEBackgroundHistory.adjustedDate(raw, ZoneId.of("UTC"))), "UTC phone reinterprets clock components");
        check("2026-11-17T15:30:00.000Z".equals(BLEBackgroundHistory.adjustedDate(raw, ZoneId.of("America/New_York"))), "Phone DST offset conversion");
    }
    private static final class HistoryHost implements BLEBackgroundHistory.Host {
        JSONObject options = RecoveryHistoryTests.options();
        final List<byte[]> writes = new ArrayList<>(); final List<Runnable> timers = new ArrayList<>();
        final List<JSONArray> uploads = new ArrayList<>(); final List<BLEBackgroundProtocol.Done> replies = new ArrayList<>();
        final Map<Integer,JSONObject> cursors = new HashMap<>(); boolean cursorFailure;
        final List<JSONObject> replacements = new ArrayList<>();
        @Override public JSONObject options() { return options == null ? null : BLEBackgroundProtocol.copy(options); }
        @Override public JSONObject cursor(String serial,int kind) { return cursors.getOrDefault(kind,obj()); }
        @Override public boolean saveCursor(String serial,int kind,JSONObject reading) { if (cursorFailure) return false; cursors.put(kind,reading); return true; }
        @Override public void write(byte[] command,Runnable started,BLEBackgroundProtocol.Done done) { writes.add(command); started.run(); done.complete(null); }
        @Override public void later(Runnable work,int milliseconds) { if (milliseconds == 0) work.run(); else timers.add(work); }
        @Override public void upload(JSONObject options,JSONArray readings,BLEBackgroundProtocol.Done done) { uploads.add(readings); replies.add(done); }
        @Override public void replaceSteps(JSONObject options, JSONObject payload, BLEBackgroundProtocol.Done done) { replacements.add(payload); replies.add(done); }
        @Override public Instant now() { return Instant.ofEpochSecond((long)NOW); }
        @Override public ZoneId phoneZone() { return ZoneId.of("UTC"); }
    }
    private static byte[] stepsFrame(int index) {
        byte[] frame = new byte[]{7, (byte)index, 0, 0x26, 0x12, 0x02, 0, 0x10, (byte)0xb8, 0, (byte)168, 0, 0, 0x0c, 0x30, 0};
        if (index == 1) frame[14] = 1;
        return BLEBackgroundHistory.checksum(frame);
    }
    private static void steps() throws Exception {
        byte[] changed = BLEBackgroundHistory.checksum(new byte[]{0x73, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0});
        HistoryHost host = new HistoryHost();
        host.options.remove("poReadingType");
        BLEBackgroundHistory history = new BLEBackgroundHistory(host, "bpwtest");
        history.start(); history.receive(changed); history.receive(bp(0xffffffffL, 0, 0, 0));
        check(host.writes.size() == 1 && host.replacements.isEmpty(), "Existing config ignores step notifications");
        host.options.put("steps", obj("readingType", "steps", "historyUrl", "https://example.invalid/history",
            "historyHeaders", obj("x-auth-token", "test", "App-Client-Key", "test")));
        BLEBackgroundHistory.validateOptions(host.options);
        history = new BLEBackgroundHistory(host, "bpwtest");
        history.start(); history.receive(changed); history.receive(changed);
        check(host.writes.size() == 2, "Queued step notifications do not interrupt BP");
        history.receive(bp(0xffffffffL, 0, 0, 0));
        check(host.writes.size() == 3 && host.writes.get(2)[0] == 7 && host.writes.get(2)[1] == 0, "Read today's summary once after BP");
        history.receive(stepsFrame(1));
        check(host.replacements.isEmpty(), "One frame cannot start replacement");
        history.receive(stepsFrame(0));
        JSONObject payload = host.replacements.get(0);
        check(payload.getJSONArray("value").toString().equals("[4280,65704,3120]") &&
            payload.getString("date").equals("2026-12-02T00:00:00.000Z") && payload.getString("readingType").equals("steps"),
            "Step payload uses paired calories, meters and local midnight in UTC");
        JSONArray rows = new JSONArray()
            .put(obj("date", "2026-12-02T08:00:00+08:00", "deviceSerial", "bpwtest", "readingId", "matching"))
            .put(obj("date", payload.getString("date"), "deviceSerial", "other", "readingId", "other-watch"))
            .put(obj("date", "2026-12-02T01:00:00Z", "deviceSerial", "bpwtest", "readingId", "other-time"));
        check(BLEBackgroundSteps.replacementIds(obj("data", rows), payload).equals(Arrays.asList("matching")), "Exact day and serial identify the replacement");
        check(BLEBackgroundSteps.deletion(host.options, "matching").getString("url").equals("https://example.invalid/readings/matching") &&
            BLEBackgroundSteps.lookup(host.options, payload).getString("url").contains("metric=Activity%20Steps"),
            "Use independently configured history and upload/delete routes");
        host.replies.get(0).complete("HTTP 503");
        check(host.cursors.isEmpty() && host.uploads.isEmpty(), "Step replacement failure leaves BP/PO cursors alone");
        history.receive(changed); host.timers.get(host.timers.size() - 1).run();
        int writes = host.writes.size();
        history.receive(stepsFrame(0)); history.receive(stepsFrame(1)); history.receive(changed);
        check(host.writes.size() == writes && host.replacements.size() == 1, "Late steps data cannot start or complete another command on the same connection");
    }
    private static void upload() throws Exception {
        HistoryHost host = new HistoryHost(); BLEBackgroundHistory history = new BLEBackgroundHistory(host,"bpwtest"); history.start();
        history.receive(bp(300,120,80,70)); history.receive(bp(200,121,81,71)); history.receive(bp(100,122,82,72)); history.receive(bp(0xffffffffL,0,0,0));
        check(host.uploads.size() == 1 && host.uploads.get(0).length() == 1 && host.cursors.isEmpty(), "Send oldest alone before saving progress");
        host.replies.get(0).complete(null);
        check(host.uploads.size() == 2 && host.uploads.get(1).length() == 2 && host.cursors.get(BLEBackgroundHistory.BP).optLong("timestamp") == 100, "First success saves only first cursor then sends remaining batch");
        host.replies.get(1).complete("HTTP 500");
        check(host.cursors.get(BLEBackgroundHistory.BP).optLong("timestamp") == 100 && host.writes.get(1)[0] == 0x2d, "Failed BP batch preserves first cursor and permits PO");
        host = new HistoryHost(); history = new BLEBackgroundHistory(host,"bpwtest"); history.start(); history.receive(bp(200,120,80,70)); history.receive(bp(100,120,80,70)); history.receive(bp(0xffffffffL,0,0,0));
        host.replies.get(0).complete(null); host.replies.get(1).complete(null);
        check(host.cursors.get(BLEBackgroundHistory.BP).optLong("timestamp") == 200, "Successful batch advances to latest raw timestamp");
        host = new HistoryHost(); history = new BLEBackgroundHistory(host,"bpwtest"); history.start(); history.receive(bp(100,120,80,70)); history.receive(bp(0xffffffffL,0,0,0));
        history.cancel(); host.replies.get(0).complete(null);
        check(host.cursors.isEmpty(), "Late HTTP completion after suspend/logout cannot save progress");
        host = new HistoryHost(); history = new BLEBackgroundHistory(host,"bpwtest"); history.start(); host.timers.get(0).run();
        int writes = host.writes.size(); history.receive(BLEBackgroundHistory.checksum(new byte[]{0x73,2,0,0,0,0,0,0,0,0,0,0,0,0,0,0})); history.receive(bp(0xffffffffL,0,0,0));
        check(host.writes.size() == writes && host.uploads.isEmpty(), "Timed-out BP blocked for connection; late BP cannot complete PO");
        host = new HistoryHost(); history = new BLEBackgroundHistory(host,"bpwtest"); history.start(); host.cursorFailure = true;
        history.receive(bp(200,120,80,70)); history.receive(bp(100,120,80,70)); history.receive(bp(0xffffffffL,0,0,0)); host.replies.get(0).complete(null);
        check(host.uploads.size() == 1, "Cursor persistence failure ends type before batch");
        host = new HistoryHost();
        LocalDate today = host.now().atZone(BLEBackgroundHistory.MANILA).toLocalDate();
        long midnight = today.atStartOfDay(BLEBackgroundHistory.MANILA).toEpochSecond();
        host.cursors.put(BLEBackgroundHistory.PO, obj("timestamp", midnight, "spo2", 96));
        history = new BLEBackgroundHistory(host,"bpwtest"); history.start(); history.receive(bp(0xffffffffL,0,0,0));
        history.receive(index(2,60)); history.receive(bp(200,120,80,70)); history.receive(oxygen(today,98,99));
        check(host.uploads.size() == 1 && host.uploads.get(0).length() == 1 && host.uploads.get(0).getJSONObject(0).optString("readingType").equals("5bb306382598931ffbd1b626"), "PO response matching and oldest-first use independent metadata");
        host.replies.get(0).complete(null); host.replies.get(1).complete(null);
        check(host.cursors.get(BLEBackgroundHistory.PO).optLong("timestamp") == midnight + 3600 && !host.cursors.containsKey(BLEBackgroundHistory.BP), "PO successful batch advances only PO progress");
    }
    private static final class ProtocolHost implements BLEBackgroundProtocol.Host {
        final List<Integer> writes = new ArrayList<>(); final List<BLEBackgroundProtocol.Done> replies = new ArrayList<>(); int deliveries;
        @Override public void event(String event,JSONObject details) { }
        @Override public void write(byte[] bytes,int timeout,BLEBackgroundProtocol.Done done) { writes.add(bytes[0] & 255); replies.add(done); }
        @Override public void deliver(JSONObject incident,BLEBackgroundProtocol.Done done) { deliveries++; }
    }
    private static void receive(BLEBackgroundProtocol protocol,long time) { protocol.receive(BLEBackgroundHistory.checksum(new byte[]{0x51,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0}),time,WATCH,BLEBackgroundProtocol.uuid("AB00"),BLEBackgroundProtocol.uuid("AB01"),obj()); }
    private static void incidentsAndPriority() throws Exception {
        Memory memory = new Memory(); BLEBackgroundRecovery recovery = armed(memory);
        ProtocolHost host = new ProtocolHost(); BLEBackgroundProtocol protocol = new BLEBackgroundProtocol(config(),host);
        protocol.persistence = snapshot -> recovery.saveIncidents(snapshot,NOW);
        receive(protocol,100000); check(host.deliveries == 1,"Claim persisted before delivery");
        ProtocolHost restarted = new ProtocolHost(); BLEBackgroundProtocol next = new BLEBackgroundProtocol(config(),restarted); next.restoreIncidents(memory.state.getJSONObject("incidents"));
        receive(next,200000); check(restarted.deliveries == 0 && restarted.writes.size() == 1,"Unresolved process-death claim suppresses duplicate HTTP but permits bounded ACK");
        host.replies.get(0).complete(null); next = new BLEBackgroundProtocol(config(),restarted); next.restoreIncidents(memory.state.getJSONObject("incidents"));
        receive(next,100001); check(restarted.deliveries == 0,"Completed incident retransmission suppressed across relaunch");
        restarted.replies.get(1).complete(null);
        receive(next,120001); check(restarted.deliveries == 1,"Later SOS after quiet period accepted after saved ACK");
        host = new ProtocolHost(); protocol = new BLEBackgroundProtocol(config(),host); memory.failSave = true;
        protocol.persistence = snapshot -> recovery.saveIncidents(snapshot,NOW); receive(protocol,100000);
        check(host.deliveries == 0 && host.writes.isEmpty(),"Failed durable claim neither reports nor dismisses alert");
        memory.failSave = false; receive(protocol,100001); check(host.deliveries == 1 && host.writes.size() == 1,"Retransmission retries unclaimed persistence");
        host = new ProtocolHost(); protocol = new BLEBackgroundProtocol(config(),host);
        protocol.enqueueCommand(new byte[]{0x14},() -> true,() -> {},error -> {});
        protocol.enqueueCommand(new byte[]{0x2d},() -> true,() -> {},error -> {});
        receive(protocol,100000); host.replies.get(0).complete(null);
        check(host.writes.equals(Arrays.asList(0x14,0x51)),"SOS ACK precedes queued history while current ATT write completes");
        host.replies.get(1).complete(null); check(host.writes.equals(Arrays.asList(0x14,0x51,0x2d)),"History resumes on same serialized queue after ACK");
    }
    public static void main(String[] args) throws Exception { recovery(); parsing(); upload(); steps(); incidentsAndPriority(); System.out.println(checks + " Android recovery/history checks passed; mocked persistence/BLE/HTTP only."); }
}

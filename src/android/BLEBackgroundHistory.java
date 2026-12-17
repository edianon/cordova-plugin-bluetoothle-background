package com.hme.bluetoothle.background;

import org.json.JSONArray;
import org.json.JSONObject;
import java.net.URI;
import java.time.*;
import java.time.format.DateTimeFormatter;
import java.util.*;

/** Urion readers and one per-connection history attempt, independent of Android/WebView. */
public final class BLEBackgroundHistory {
    public static final int BP = 1, PO = 2, STEPS = 4;
    public static final ZoneId MANILA = ZoneId.of("Asia/Manila");
    public enum Result { RECEIVING, NEXT_PAGE, COMPLETE, FAILED }
    public interface Host {
        JSONObject options();
        JSONObject cursor(String serial, int kind) throws Exception;
        boolean saveCursor(String serial, int kind, JSONObject reading);
        void write(byte[] command, Runnable started, BLEBackgroundProtocol.Done done);
        void later(Runnable work, int milliseconds);
        void upload(JSONObject options, JSONArray readings, BLEBackgroundProtocol.Done done);
        default void replaceSteps(JSONObject options, JSONObject payload, BLEBackgroundProtocol.Done done) {
            done.complete("Step replacement is unavailable.");
        }
        default void notifyUpload(int kind, JSONObject message) { }
        default void stepsDiagnostic(String stage, String reason, int status) { }
        Instant now();
        ZoneId phoneZone();
    }
    public abstract static class Reader {
        public Result result = Result.RECEIVING;
        final List<JSONObject> records = new ArrayList<>();
        public abstract byte[] beginPage();
        public abstract void receive(byte[] packet);
        public List<JSONObject> readings(String serial, JSONObject options, ZoneId phoneZone) {
            if (result != Result.COMPLETE) return Collections.emptyList();
            records.sort(Comparator.comparingLong(record -> record.optLong("timestamp")));
            List<JSONObject> readings = new ArrayList<>();
            for (JSONObject record : records) {
                long timestamp = record.optLong("timestamp");
                JSONArray values = record.optJSONArray("value");
                JSONObject readingValue;
                if (this instanceof BloodPressure) readingValue = object("systolic", values.optInt(0), "diastolic", values.optInt(1), "pulseRate", values.optInt(2));
                else if (this instanceof BLEBackgroundSteps) readingValue = object("steps", values.optInt(0), "calories", values.optInt(1), "distance", values.optInt(2));
                else readingValue = object("spo2", values.optInt(0), "pulseRate", 0);
                JSONObject payload = object("serial", serial, "device", options.optString("device"), "source", options.optString("source"),
                    "readingType", options.optString("readingType"), "manual", "false", "date", adjustedDate(timestamp, phoneZone),
                    "timezone", phoneZone.getId(), "readingValue", readingValue, "value", values);
                readings.add(object("timestamp", timestamp, "payload", payload));
            }
            return readings;
        }
    }
    private static JSONObject object(Object... pairs) { return BLEBackgroundProtocol.object(pairs); }
    static long uint32(byte[] bytes, int offset) {
        return (bytes[offset] & 255L) | ((bytes[offset + 1] & 255L) << 8) | ((bytes[offset + 2] & 255L) << 16) | ((bytes[offset + 3] & 255L) << 24);
    }
    static byte[] command(int command, long timestamp) {
        byte[] bytes = new byte[16]; bytes[0] = (byte)command;
        for (int index = 0; index < 4; index++) bytes[index + 1] = (byte)(timestamp >>> (index * 8));
        return bytes;
    }
    static byte[] checksum(byte[] bytes) {
        bytes[15] = 0; for (int index = 0; index < 15; index++) bytes[15] += bytes[index]; return bytes;
    }
    public static String serial(byte[] systemID) {
        if (systemID == null || systemID.length != 8 || systemID[3] != 0 || systemID[4] != 0) return null;
        int nonzero = 0; StringBuilder serial = new StringBuilder("bpw");
        for (int index : new int[]{7, 6, 5, 2, 1, 0}) { nonzero |= systemID[index]; serial.append(String.format(Locale.ROOT, "%02x", systemID[index] & 255)); }
        return nonzero == 0 ? null : serial.toString();
    }
    static String serialFromAddress(String address) {
        if (address == null || !address.matches("(?i)([0-9a-f]{2}:){5}[0-9a-f]{2}") ||
            "00:00:00:00:00:00".equals(address) || "FF:FF:FF:FF:FF:FF".equalsIgnoreCase(address)) return null;
        return "bpw" + address.replace(":", "").toLowerCase(Locale.ROOT);
    }
    public static String adjustedDate(long timestamp, ZoneId phoneZone) {
        LocalDateTime clock = LocalDateTime.ofInstant(Instant.ofEpochSecond(timestamp), MANILA);
        return DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.ROOT).withZone(ZoneOffset.UTC).format(clock.atZone(phoneZone).toInstant());
    }
    static void validateEndpoint(String url, JSONObject headers) throws Exception {
        URI uri = new URI(url);
        if (!"https".equalsIgnoreCase(uri.getScheme()) || uri.getHost() == null || uri.getUserInfo() != null || uri.getFragment() != null)
            throw new IllegalArgumentException("History uploads require HTTPS without embedded credentials or a fragment.");
        boolean token = false;
        Iterator<String> names = headers.keys();
        while (names.hasNext()) {
            String name = names.next(); Object value = headers.get(name);
            if (!name.matches("[!#$%&'*+.^_`|~0-9A-Za-z-]+") || !(value instanceof String) || ((String)value).contains("\r") || ((String)value).contains("\n"))
                throw new IllegalArgumentException("History headers must be plain strings without newlines.");
            if ("x-auth-token".equalsIgnoreCase(name) && !((String)value).isEmpty()) token = true;
        }
        if (!token) throw new IllegalArgumentException("History authentication is required.");
    }
    public static void validateOptions(JSONObject options) throws Exception {
        validateEndpoint(options.getString("url"), options.getJSONObject("headers"));
        if (!BLEBackgroundReporting.validSerialPrefix(options))
            throw new IllegalArgumentException("The history serial prefix must be a string.");
        if (options.has("androidSerialSource") && !"deviceAddress".equals(options.opt("androidSerialSource")))
            throw new IllegalArgumentException("Invalid Android history serial source.");
        for (String name : Arrays.asList("device", "readingType", "source"))
            if (!(options.opt(name) instanceof String) || options.optString(name).isEmpty()) throw new IllegalArgumentException("Missing history metadata.");
        if (options.has("poReadingType") && (!(options.opt("poReadingType") instanceof String) || options.optString("poReadingType").isEmpty() ||
            options.optString("poReadingType").equals(options.optString("readingType")))) throw new IllegalArgumentException("Invalid PO reading type.");
        if (options.has("steps")) BLEBackgroundSteps.validate(options);
        if (options.has("diagnosticWatchNotifications") && !(options.opt("diagnosticWatchNotifications") instanceof Boolean))
            throw new IllegalArgumentException("diagnosticWatchNotifications must be a boolean.");
        if (options.has("uploadNotifications")) {
            JSONObject messages = options.getJSONObject("uploadNotifications");
            for (String key : Arrays.asList("bloodPressure", "bloodOxygen", "steps")) {
                if (!messages.has(key)) continue;
                JSONObject message = messages.getJSONObject(key);
                for (String field : Arrays.asList("title", "body")) {
                    Object value = message.opt(field);
                    if (!(value instanceof String) || ((String)value).isEmpty())
                        throw new IllegalArgumentException("Upload notifications require a title and body.");
                }
            }
        }
        if (options.toString().length() > 65536) throw new IllegalArgumentException("History configuration is too large.");
    }
    public static final class BloodPressure extends Reader {
        private final long cutoff;
        private long anchor, oldest;
        private int pages, received;
        private final Set<String> unique = new HashSet<>();
        public BloodPressure(long cutoff) { this.cutoff = cutoff; }
        @Override public byte[] beginPage() {
            pages++; received = 0; oldest = 0xffffffffL; result = Result.RECEIVING;
            byte[] bytes = command(0x14, anchor); bytes[5] = (byte)(anchor == 0 ? 0 : 1); bytes[6] = 50; return checksum(bytes);
        }
        @Override public void receive(byte[] bytes) {
            if (result != Result.RECEIVING || bytes.length != 16) return;
            if ((bytes[0] & 255) == 0x94) { result = Result.FAILED; return; }
            if (bytes[0] != 0x14) return;
            long timestamp = uint32(bytes, 1);
            if (timestamp == 0xffffffffL) { result = Result.COMPLETE; return; }
            if (timestamp == 0 || timestamp > oldest || (anchor != 0 && timestamp > anchor)) { result = Result.FAILED; return; }
            oldest = timestamp;
            JSONObject record = object("timestamp", timestamp, "value", new JSONArray().put(bytes[6] & 255).put(bytes[5] & 255).put(bytes[7] & 255));
            if (timestamp > cutoff && unique.add(record.toString())) records.add(record);
            if (++received < 50) return;
            if (timestamp <= cutoff) { result = Result.COMPLETE; return; }
            if (timestamp == anchor || pages >= 10) { result = Result.FAILED; return; }
            anchor = timestamp; result = Result.NEXT_PAGE;
        }
    }
    public static final class Oxygen extends Reader {
        private final long cutoff;
        private final int uploadedSpO2;
        private final LocalDate lastDay;
        private LocalDate day;
        private int packetCount, interval;
        private final Map<Integer, byte[]> packets = new HashMap<>();
        public Oxygen(long cutoff, int spo2, Instant now) {
            this.cutoff = cutoff; uploadedSpO2 = spo2; lastDay = now.atZone(MANILA).toLocalDate();
            LocalDate first = lastDay.minusDays(29), cutoffDay = Instant.ofEpochSecond(cutoff).atZone(MANILA).toLocalDate();
            day = first.isAfter(cutoffDay) ? first : cutoffDay; if (day.isAfter(lastDay)) day = lastDay;
        }
        @Override public byte[] beginPage() {
            result = Result.RECEIVING; packetCount = 0; packets.clear();
            return checksum(command(0x2d, day.atTime(12, 0).atZone(MANILA).toEpochSecond()));
        }
        private void finishDay() {
            if (day.equals(lastDay)) result = Result.COMPLETE;
            else { day = day.plusDays(1); result = Result.NEXT_PAGE; }
        }
        @Override public void receive(byte[] bytes) {
            if (result != Result.RECEIVING || bytes.length != 16) return;
            if ((bytes[0] & 255) == 0xad) { result = Result.FAILED; return; }
            if (bytes[0] != 0x2d) return;
            int sequence = bytes[1] & 255;
            if (packetCount == 0) {
                if (sequence == 255) { finishDay(); return; }
                if (sequence != 0 || (bytes[2] & 255) < 2 || bytes[3] == 0) { result = Result.FAILED; return; }
                packetCount = bytes[2] & 255; interval = bytes[3] & 255;
            }
            byte[] previous = packets.get(sequence);
            if (sequence >= packetCount || (previous != null && !Arrays.equals(previous, bytes))) { result = Result.FAILED; return; }
            if (sequence == 1 && !Instant.ofEpochSecond(uint32(bytes, 2)).atZone(MANILA).toLocalDate().equals(day)) { result = Result.FAILED; return; }
            packets.put(sequence, bytes.clone());
            if (packets.size() != packetCount) return;
            for (int index = 1; index < packetCount; index++) {
                byte[] data = packets.get(index); int offset = index == 1 ? 6 : 2, sample = index == 1 ? 0 : 9 + (index - 2) * 13;
                for (; offset < 15 && sample * interval < 1440; offset++, sample++) {
                    int oxygen = data[offset] & 255; if (oxygen == 0) continue;
                    long timestamp = day.atStartOfDay(MANILA).toEpochSecond() + sample * interval * 60L;
                    if (timestamp > cutoff || (timestamp == cutoff && oxygen != uploadedSpO2))
                        records.add(object("timestamp", timestamp, "value", new JSONArray().put(oxygen).put(0)));
                }
            }
            finishDay();
        }
    }

    private final Host host;
    private final String serial;
    private int pending, pendingWatchNotifications, blocked, kind, revision, page;
    private Reader reader;
    private boolean writing, accepting, requestedByWatch;
    public BLEBackgroundHistory(Host host, String serial) { this.host = host; this.serial = serial; }
    public void start() { start(0); }
    void start(int earlyNotifications) {
        JSONObject options = host.options();
        pending |= supportedKinds(options) & (BP | PO);
        queueWatchNotifications(earlyNotifications, options);
        run();
    }
    public void cancel() { revision++; pending = 0; pendingWatchNotifications = 0; reader = null; kind = 0; accepting = false; }
    static int notificationKind(byte[] bytes) {
        if (bytes.length != 16 || bytes[0] != 0x73) return 0;
        if (bytes[1] == 2) return BP;
        if (bytes[1] == 3) return PO;
        if (bytes[1] == 4) return STEPS;
        return 0;
    }
    private static int supportedKinds(JSONObject options) {
        if (options == null) return 0;
        int kinds = BP;
        if (options.has("poReadingType")) kinds |= PO;
        if (options.optJSONObject("steps") != null) kinds |= STEPS;
        return kinds;
    }
    private void queueWatchNotifications(int kinds, JSONObject options) {
        int available = kinds & supportedKinds(options) & ~blocked;
        pending |= available;
        pendingWatchNotifications |= available;
    }
    public void receive(byte[] bytes) {
        if (bytes.length != 16) return;
        int changed = notificationKind(bytes);
        if (changed != 0) {
            JSONObject options = host.options();
            if (changed == STEPS) {
                if ((blocked & STEPS) != 0) host.stepsDiagnostic("queue", "The previous watch read failed. Steps can be read after a new connection.", 0);
                else if ((supportedKinds(options) & STEPS) == 0) host.stepsDiagnostic("queue", "Background step upload is not configured.", 0);
                else host.stepsDiagnostic("queue", null, 0);
            }
            queueWatchNotifications(changed, options);
            run();
        } else if (accepting && reader != null) { reader.receive(bytes); advance(); }
    }
    private JSONObject options() {
        JSONObject options = host.options();
        if (options == null) return null;
        if (kind == PO) {
            if (!options.has("poReadingType")) return null;
            options = BLEBackgroundProtocol.copy(options);
            try { options.put("readingType", options.getString("poReadingType")); } catch (Exception error) { return null; }
        }
        if (kind == STEPS) {
            if (options.optJSONObject("steps") == null) return null;
            options = BLEBackgroundProtocol.copy(options);
            try { options.put("readingType", options.getJSONObject("steps").getString("readingType")); }
            catch (Exception error) { return null; }
        }
        return options;
    }
    private void run() {
        if (kind != 0 || (pending & ~blocked) == 0 || host.options() == null) return;
        int available = pending & ~blocked;
        if ((available & BP) != 0) kind = BP;
        else if ((available & PO) != 0) kind = PO;
        else kind = STEPS;
        pending &= ~kind;
        requestedByWatch = (pendingWatchNotifications & kind) != 0;
        pendingWatchNotifications &= ~kind;
        try {
            if (kind == STEPS) reader = new BLEBackgroundSteps();
            else {
                JSONObject cursor = host.cursor(serial, kind);
                if (kind == BP) reader = new BloodPressure(cursor.optLong("timestamp"));
                else reader = new Oxygen(cursor.optLong("timestamp"), cursor.optInt("spo2"), host.now());
            }
            requestPage();
        } catch (Exception error) { finish(false); }
    }
    private void finish(boolean success) {
        if (!success) { pending &= ~kind; pendingWatchNotifications &= ~kind; }
        revision++; kind = 0; reader = null; writing = false; accepting = false;
        host.later(this::run, 0);
    }

    private void finishUpload() {
        JSONObject options = options();
        if (options == null) { finish(false); return; }
        JSONObject messages = options.optJSONObject("uploadNotifications");
        if (requestedByWatch && messages != null) {
            JSONObject message = messages.optJSONObject(uploadNotificationKey(kind));
            if (message != null) host.notifyUpload(kind, message);
        }
        finish(true);
    }
    static String uploadNotificationKey(int kind) {
        if (kind == BP) return "bloodPressure";
        if (kind == PO) return "bloodOxygen";
        return "steps";
    }
    private void failGATT() {
        if (kind == STEPS) {
            String reason = reader != null && reader.result == Result.FAILED ?
                "The watch returned an invalid activity summary." : "The watch activity read did not complete.";
            host.stepsDiagnostic("read", reason, 0);
        }
        blocked |= kind;
        pending &= ~kind;
        finish(false);
    }
    private void requestPage() {
        if (options() == null) { finish(false); return; }
        int attempt = revision, requestedPage = ++page;
        byte[] command = reader.beginPage(); writing = true; accepting = false;
        host.write(command, () -> {
            if (revision != attempt || reader == null || options() == null) return;
            accepting = true;
            if (kind == STEPS) host.stepsDiagnostic("read", null, 0);
            host.later(() -> { if (revision == attempt && page == requestedPage && (writing || (reader != null && reader.result == Result.RECEIVING))) failGATT(); }, 8000);
        }, error -> {
            if (revision != attempt) return;
            writing = false;
            if (error != null) failGATT(); else advance();
        });
    }
    private void advance() {
        if (writing || !accepting || reader == null || reader.result == Result.RECEIVING) return;
        accepting = false;
        if (reader.result == Result.FAILED) { failGATT(); return; }
        if (reader.result == Result.NEXT_PAGE) {
            int attempt = revision; host.later(() -> { if (attempt == revision) requestPage(); }, 0); return;
        }
        JSONObject options = options(); if (options == null) { finish(false); return; }
        List<JSONObject> readings = reader.readings(serial, options, host.phoneZone());
        if (readings.isEmpty()) {
            if (kind == STEPS) host.stepsDiagnostic("read", "The watch returned zero steps.", 0);
            finish(true);
            return;
        }
        if (kind == STEPS) {
            int attempt = revision;
            host.replaceSteps(options, readings.get(0).optJSONObject("payload"), error -> {
                if (attempt != revision) return;
                if (error == null) finishUpload();
                else finish(false);
            });
            return;
        }
        upload(readings, true);
    }
    private void upload(List<JSONObject> readings, boolean first) {
        JSONObject options = options(); if (options == null) { finish(false); return; }
        int attempt = revision; JSONArray payloads = new JSONArray();
        List<JSONObject> sending = first ? readings.subList(0, 1) : readings;
        for (JSONObject reading : sending) payloads.put(reading.optJSONObject("payload"));
        host.upload(options, payloads, error -> {
            if (attempt != revision) return;
            if (error != null || options() == null || !host.saveCursor(serial, kind, sending.get(sending.size() - 1))) { finish(false); return; }
            if (first && readings.size() > 1) upload(new ArrayList<>(readings.subList(1, readings.size())), false);
            else finishUpload();
        });
    }
}

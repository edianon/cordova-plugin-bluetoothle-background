package com.hme.bluetoothle.background;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import org.json.JSONTokener;
import java.net.URI;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.time.LocalDate;
import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

/** Opt-in Urion day summary reader and the host-configured daily reading lookup contract. */
public final class BLEBackgroundSteps extends BLEBackgroundHistory.Reader {
    private final byte[][] frames = new byte[2][];

    @Override public byte[] beginPage() {
        return BLEBackgroundHistory.checksum(BLEBackgroundHistory.command(0x07, 0));
    }

    private static int unsigned(byte value) { return value & 255; }
    private static int bcd(byte value) {
        int high = unsigned(value) >>> 4, low = value & 15;
        if (high > 9 || low > 9) throw new IllegalArgumentException("Invalid watch date.");
        return high * 10 + low;
    }
    private static int uint24(byte[] bytes, int offset) {
        return unsigned(bytes[offset]) << 16 | unsigned(bytes[offset + 1]) << 8 | unsigned(bytes[offset + 2]);
    }

    @Override public void receive(byte[] packet) {
        if (result != BLEBackgroundHistory.Result.RECEIVING || packet.length != 16) return;
        if (unsigned(packet[0]) == 0x87) { result = BLEBackgroundHistory.Result.FAILED; return; }
        if (packet[0] != 0x07 || packet[2] != 0) return;
        int index = unsigned(packet[1]);
        if (index >= frames.length || (frames[index] != null && !Arrays.equals(frames[index], packet))) {
            result = BLEBackgroundHistory.Result.FAILED;
            return;
        }
        frames[index] = packet.clone();
        if (frames[0] == null || frames[1] == null) return;
        byte[] activity = frames[0], sleep = frames[1];
        try {
            for (int offset = 3; offset <= 5; offset++) {
                if (activity[offset] != sleep[offset]) throw new IllegalArgumentException("Mismatched watch dates.");
            }
            LocalDate day = LocalDate.of(2000 + bcd(activity[3]), bcd(activity[4]), bcd(activity[5]));
            int steps = uint24(activity, 6);
            int calories = unsigned(sleep[14]) << 16 | unsigned(activity[9]) << 8 | unsigned(activity[10]);
            if (steps > 0) {
                long timestamp = day.atStartOfDay(BLEBackgroundHistory.MANILA).toEpochSecond();
                records.add(BLEBackgroundProtocol.object("timestamp", timestamp, "value",
                    new JSONArray().put(steps).put(calories).put(uint24(activity, 12))));
            }
            result = BLEBackgroundHistory.Result.COMPLETE;
        } catch (RuntimeException error) {
            result = BLEBackgroundHistory.Result.FAILED;
        }
    }

    static void validate(JSONObject options) throws Exception {
        JSONObject steps = options.getJSONObject("steps");
        Object type = steps.opt("readingType");
        if (!(type instanceof String) || ((String)type).isEmpty() || type.equals(options.opt("readingType")) ||
            type.equals(options.opt("poReadingType"))) throw new IllegalArgumentException("Invalid steps reading type.");
        BLEBackgroundHistory.validateEndpoint(steps.getString("historyUrl"), steps.getJSONObject("historyHeaders"));
        if (new URI(steps.getString("historyUrl")).getRawQuery() != null ||
            new URI(options.getString("url")).getRawQuery() != null)
            throw new IllegalArgumentException("Daily reading URLs must not include query parameters.");
    }

    private static String queryValue(String value) throws Exception {
        return URLEncoder.encode(value, StandardCharsets.UTF_8.name());
    }
    static JSONObject lookup(JSONObject options, JSONObject payload) throws Exception {
        JSONObject steps = options.getJSONObject("steps");
        String date = queryValue(payload.getString("date"));
        String url = steps.getString("historyUrl") + "?metric=Activity%20Steps&start_date=" + date +
            "&end_date=" + date + "&per_page=50&sort=-date";
        return BLEBackgroundProtocol.object("url", url, "headers", steps.getJSONObject("historyHeaders"));
    }
    static List<String> replacementIds(JSONObject response, JSONObject payload) throws Exception {
        JSONArray rows = response.getJSONArray("data");
        String serial = payload.getString("serial");
        java.time.Instant date = OffsetDateTime.parse(payload.getString("date")).toInstant();
        Set<String> ids = new LinkedHashSet<>();
        for (int index = 0; index < rows.length(); index++) {
            JSONObject row = rows.getJSONObject(index);
            if (!serial.equals(row.optString("deviceSerial"))) continue;
            if (!date.equals(OffsetDateTime.parse(row.getString("date")).toInstant())) continue;
            String id = row.getString("readingId");
            if (!id.matches("[A-Za-z0-9_-]{1,128}")) throw new IllegalArgumentException("Invalid reading identifier.");
            ids.add(id);
        }
        return new ArrayList<>(ids);
    }
    static JSONObject deletion(JSONObject options, String id) throws Exception {
        String base = options.getString("url").replaceFirst("/+$", "");
        return BLEBackgroundProtocol.object("url", base + "/" + id, "headers", options.getJSONObject("headers"));
    }

    static String uploadOutcome(int status, byte[] data) {
        if (status < 100 || status > 599) return null;
        String httpOutcome = status >= 200 && status < 300 ? "accepted" : null;
        if (data == null || data.length == 0) return httpOutcome;
        String text = new String(data, StandardCharsets.UTF_8).trim();
        if ("duplicate_reading".equals(text)) return "duplicate_reading";
        Object body;
        try {
            JSONTokener parser = new JSONTokener(text);
            body = parser.nextValue();
            if (parser.nextClean() != 0) return httpOutcome;
        } catch (JSONException malformed) { return httpOutcome; }
        if ("duplicate_reading".equals(body)) return "duplicate_reading";
        if (!(body instanceof JSONObject)) return httpOutcome;
        JSONObject result = (JSONObject)body;
        JSONObject raw = result.optJSONObject("rawResponse");
        Object errors = raw == null ? null : raw.opt("errorFound");
        if (errors == null || errors == JSONObject.NULL) errors = result.opt("errorFound");
        if (errors instanceof JSONArray && ((JSONArray)errors).length() > 0) {
            JSONArray entries = (JSONArray)errors;
            for (int index = 0; index < entries.length(); index++) {
                JSONObject entry = entries.optJSONObject(index);
                if (entry == null || !"duplicate_reading".equals(entry.opt("error"))) return null;
            }
            return "duplicate_reading";
        }
        if ("duplicate_reading".equals(result.opt("error")) || "duplicate_reading".equals(result.opt("code"))) return "duplicate_reading";
        return httpOutcome;
    }
}

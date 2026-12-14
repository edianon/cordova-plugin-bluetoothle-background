package com.hme.bluetoothle.background;

import java.time.DateTimeException;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.Locale;
import org.json.JSONArray;
import org.json.JSONObject;

/** EMPECS live measurement decoding and reading endpoint response handling. */
final class BLEBackgroundGlucose {
    private static final String[] EVENT_NAMES = {"No Event", "", "", "After Meal", "Before Meal", "Control Solution"};

    static String serial(byte[] bytes) {
        if (bytes == null || bytes.length == 0) return null;
        StringBuilder serial = new StringBuilder(bytes.length);
        for (byte value : bytes) {
            int character = value & 255;
            if (Character.isISOControl(character)) return null;
            serial.append((char) character);
        }
        return serial.toString().trim().isEmpty() ? null : serial.toString();
    }

    static byte[] clockPacket(LocalDateTime localTime) {
        int year = localTime.getYear();
        return new byte[]{(byte) year, (byte) (year >> 8), (byte) localTime.getMonthValue(), (byte) localTime.getDayOfMonth(),
            (byte) localTime.getHour(), (byte) localTime.getMinute(), (byte) localTime.getSecond()};
    }

    static JSONObject reading(byte[] bytes, String serial, JSONObject options, ZoneId zone) throws Exception {
        if (bytes.length < 15 || bytes[1] != 0 || (bytes[0] & 2) == 0 || serial == null) return null;
        int mantissa = (bytes[12] & 255) | ((bytes[13] & 15) << 8);
        if (mantissa == 0 || mantissa >= 0x7fe) return null;
        int exponent = (bytes[13] & 0xf0) >>> 4;
        double glucose = (bytes[0] & 4) != 0 ? Math.round(18 * mantissa * Math.pow(10, exponent - 13)) :
            mantissa * Math.pow(10, exponent - 11);
        if (glucose <= 0) return null;
        int event = (bytes[14] & 255) == 164 ? 5 : (bytes[0] & 192) == 0 ? 0 : (bytes[0] & 64) != 0 ? 4 : 3;
        String date;
        try {
            int year = (bytes[3] & 255) | ((bytes[4] & 255) << 8);
            if (year < 1 || year > 9999) return null;
            date = DateTimeFormatter.ISO_INSTANT.format(LocalDateTime.of(year, bytes[5] & 255, bytes[6] & 255,
                bytes[7] & 255, bytes[8] & 255).atZone(zone).toInstant());
        } catch (DateTimeException error) { return null; }
        JSONObject value = BLEBackgroundProtocol.object("glucose", glucose, "event", event, "eventDescription", EVENT_NAMES[event]);
        return BLEBackgroundProtocol.object("serial", serial, "device", options.getString("device"),
            "readingType", options.getString("readingType"), "source", options.getString("source"), "manual", "false",
            "date", date, "timezone", zone.getId(), "readingValue", value, "value", new JSONArray().put(glucose).put(event));
    }

    enum Delivery { SAVED, DUPLICATE, FAILED }

    static Delivery delivery(int status, String body) {
        boolean accepted = status >= 200 && status < 300;
        if (body == null || body.trim().isEmpty()) return accepted ? Delivery.SAVED : Delivery.FAILED;
        JSONObject response;
        try { response = new JSONObject(body); }
        catch (Exception error) {
            if (duplicate(body)) return Delivery.DUPLICATE;
            return accepted ? Delivery.SAVED : Delivery.FAILED;
        }
        JSONObject raw = response.optJSONObject("rawResponse");
        Object errorFound = raw == null || raw.isNull("errorFound") ? response.opt("errorFound") : raw.opt("errorFound");
        if (errorFound instanceof JSONArray && ((JSONArray) errorFound).length() > 0) {
            JSONArray errors = (JSONArray) errorFound;
            for (int index = 0; index < errors.length(); index++) {
                if (!duplicateMessage(errors.opt(index))) return Delivery.FAILED;
            }
            return Delivery.DUPLICATE;
        }
        JSONObject data = response.optJSONObject("data");
        if (duplicateMessage(response) || duplicateMessage(raw) || response.optBoolean("duplicate_reading") ||
            (data != null && data.optInt("duplicateReadings") > 0)) return Delivery.DUPLICATE;
        if (!accepted || !response.optBoolean("success", true) || (raw != null && !raw.optBoolean("success", true)) ||
            hasError(response.opt("error")) || (raw != null && hasError(raw.opt("error"))) || hasError(errorFound)) return Delivery.FAILED;
        Object stored = data == null || data.isNull("readingsStored") ? response.opt("readingsStored") : data.opt("readingsStored");
        return stored instanceof Number && ((Number) stored).intValue() < 1 ? Delivery.FAILED : Delivery.SAVED;
    }

    private static boolean hasError(Object value) {
        if (value == null || value == JSONObject.NULL) return false;
        if (value instanceof Boolean) return (Boolean) value;
        if (value instanceof Number) return ((Number) value).doubleValue() != 0;
        if (value instanceof String) return !((String) value).trim().isEmpty();
        if (value instanceof JSONObject) return ((JSONObject) value).length() > 0;
        if (value instanceof JSONArray) return ((JSONArray) value).length() > 0;
        return true;
    }

    private static boolean duplicateMessage(Object message) {
        if (message instanceof String) return duplicate((String) message);
        if (!(message instanceof JSONObject)) return false;
        JSONObject response = (JSONObject) message;
        return duplicateMessage(response.opt("error")) || duplicate(response.optString("code")) || duplicate(response.optString("message"));
    }

    private static boolean duplicate(String text) { return text.toLowerCase(Locale.ROOT).contains("duplicate"); }

    private BLEBackgroundGlucose() { }
}

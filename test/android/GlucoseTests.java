package com.hme.bluetoothle.background;

import java.time.ZoneId;
import java.time.LocalDateTime;
import java.util.Arrays;
import org.json.JSONObject;

public final class GlucoseTests {
    public static void main(String[] args) throws Exception {
        JSONObject options = new JSONObject().put("device", "device").put("readingType", "type").put("source", "mobile");
        byte[] packet = {0x42, 0, 0, (byte) 0xea, 7, 12, 14, 10, 15, 59, 0, 0, 110, (byte) 0xb0, 0};
        ZoneId zone = ZoneId.of("Asia/Manila");
        JSONObject reading = BLEBackgroundGlucose.reading(packet, BLEBackgroundGlucose.serial(new byte[]{'M', (byte) 0xe9}), options, zone);
        assert reading.getString("serial").equals("M\u00e9");
        assert reading.getString("date").equals("2026-12-14T02:15:00Z");
        assert reading.getJSONArray("value").getDouble(0) == 110;
        assert reading.getJSONObject("readingValue").getString("eventDescription").equals("Before Meal");
        assert BLEBackgroundGlucose.serial(new byte[]{0}) == null;
        byte[] clock = {(byte) 0xea, 7, 12, 14, 10, 15, 59};
        assert Arrays.equals(clock, BLEBackgroundGlucose.clockPacket(LocalDateTime.of(2026, 12, 14, 10, 15, 59)));
        packet[1] = 1;
        assert BLEBackgroundGlucose.reading(packet, "meter", options, zone) == null;
        packet[1] = 0;
        packet[6] = 32;
        assert BLEBackgroundGlucose.reading(packet, "meter", options, zone) == null;
        assert BLEBackgroundGlucose.delivery(200, "{}")== BLEBackgroundGlucose.Delivery.SAVED;
        assert BLEBackgroundGlucose.delivery(409, "{\"message\":\"Duplicate reading\"}") == BLEBackgroundGlucose.Delivery.DUPLICATE;
        assert BLEBackgroundGlucose.delivery(200, "{\"errorFound\":[{\"error\":\"duplicate_reading\"}]}") == BLEBackgroundGlucose.Delivery.DUPLICATE;
        assert BLEBackgroundGlucose.delivery(200, "{\"errorFound\":[{\"error\":\"possible_malformed_reading\"}]}") == BLEBackgroundGlucose.Delivery.FAILED;
        assert BLEBackgroundGlucose.delivery(200, "{\"error\":null,\"data\":{\"readingsStored\":1}}") == BLEBackgroundGlucose.Delivery.SAVED;
        assert BLEBackgroundGlucose.delivery(200, "{\"data\":{\"readingsStored\":0}}") == BLEBackgroundGlucose.Delivery.FAILED;
        System.out.println("EMPECS Android decoder and upload outcomes passed");
    }
}

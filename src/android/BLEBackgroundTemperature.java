package com.hme.bluetoothle.background;

import java.time.Instant;
import java.time.ZoneId;
import java.time.temporal.ChronoUnit;
import org.json.JSONArray;
import org.json.JSONObject;

final class BLEBackgroundTemperature {
    static JSONObject reading(byte[] packet, String serial, JSONObject options, Instant received, ZoneId zone) throws Exception {
        if (packet.length != 5 || (packet[0] & 255) != 0xaa) return null;
        int mode = packet[1] & 255;
        if (mode != 0x22 && mode != 0x33) return null;
        int checksum = (packet[0] + packet[1] + packet[2] + packet[3]) & 255;
        if (checksum != (packet[4] & 255)) return null;
        int value = ((packet[2] & 255) << 8) | (packet[3] & 255);
        // The foreground packet samples are Celsius, even when the display shows Fahrenheit.
        if (value == 0 || (value & 0x8000) != 0) return null;
        double celsius = value / 100.0;
        return BLEBackgroundProtocol.object("serial", serial, "device", options.getString("device"),
            "readingType", options.getString("readingType"), "source", options.getString("source"), "manual", "false",
            "date", received.truncatedTo(ChronoUnit.SECONDS).toString(), "timezone", zone.getId(),
            "readingValue", BLEBackgroundProtocol.object("temperature", celsius), "value", new JSONArray().put(celsius));
    }

    private BLEBackgroundTemperature() { }
}

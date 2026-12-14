package com.hme.bluetoothle.background;

import java.time.Instant;
import java.time.ZoneId;
import java.time.temporal.ChronoUnit;
import org.json.JSONArray;
import org.json.JSONObject;

final class BLEBackgroundOximeter {
    static JSONObject reading(byte[] packet, String serial, JSONObject options, Instant received, ZoneId zone) throws Exception {
        if (packet.length < 3 || (packet[0] & 255) != 0x81) return null;
        int pulseRate = packet[1] & 255;
        int spo2 = packet[2] & 255;
        if (spo2 < 35 || spo2 > 100 || pulseRate < 25 || pulseRate > 250) return null;
        return BLEBackgroundProtocol.object("serial", serial, "device", options.getString("device"),
            "readingType", options.getString("readingType"), "source", options.getString("source"), "manual", "false",
            "date", received.truncatedTo(ChronoUnit.SECONDS).toString(), "timezone", zone.getId(),
            "readingValue", BLEBackgroundProtocol.object("spo2", spo2, "pulseRate", pulseRate),
            "value", new JSONArray().put(spo2).put(pulseRate));
    }

    private BLEBackgroundOximeter() { }
}

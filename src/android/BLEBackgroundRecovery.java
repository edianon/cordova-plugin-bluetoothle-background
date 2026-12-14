package com.hme.bluetoothle.background;

import org.json.JSONObject;
import org.json.JSONArray;
import java.util.Iterator;

/** Native recovery policy. All callers serialize state changes on the main looper. */
public final class BLEBackgroundRecovery {
    public interface Storage {
        JSONObject load() throws Exception;
        void save(JSONObject state) throws Exception;
        void invalidate() throws Exception;
        JSONObject loadCursors() throws Exception;
        void saveCursors(JSONObject cursors) throws Exception;
    }
    private final Storage storage;
    private JSONObject state;
    public BLEBackgroundRecovery(Storage storage) throws Exception {
        this.storage = storage;
        state = storage.load();
        if (state == null) state = new JSONObject();
    }
    public static boolean validSession(JSONObject session, double now) {
        if (session == null || !(session.opt("accountId") instanceof String) || session.optString("accountId").isEmpty() ||
            !(session.opt("expiresAt") instanceof Number)) return false;
        double expiry = session.optDouble("expiresAt");
        return Double.isFinite(expiry) && expiry > now;
    }
    public static boolean canRestore(JSONObject value, double now) {
        if (value == null || !Boolean.TRUE.equals(value.opt("armed"))) return false;
        JSONObject session = value.optJSONObject("session"), config = value.optJSONObject("configuration");
        JSONObject scope = config == null ? null : config.optJSONObject("restoration");
        return validSession(session, now) && validSession(scope, now) &&
            session.optString("accountId").equals(scope.optString("accountId")) && scope.optDouble("expiresAt") <= session.optDouble("expiresAt");
    }
    private static boolean sameSession(JSONObject left, JSONObject right) {
        return left != null && right != null && left.optString("accountId").equals(right.optString("accountId")) &&
            left.optDouble("expiresAt") == right.optDouble("expiresAt");
    }
    public boolean active(double now) { return canRestore(state, now); }
    public JSONObject snapshot() { return BLEBackgroundProtocol.copy(state); }
    public JSONObject configuration() { return state.optJSONObject("configuration"); }
    public JSONObject session() { return state.optJSONObject("session"); }
    private void save(JSONObject next) throws Exception {
        storage.save(next);
        state = next;
    }
    public void revoke() throws Exception {
        JSONObject session = session();
        // In-memory revocation happens even if durable deletion or GATT teardown fails.
        state = new JSONObject();
        if (session != null) state.put("session", session);
        storage.invalidate();
    }
    public boolean setSession(JSONObject session, double now) throws Exception {
        JSONObject previous = session();
        boolean valid = validSession(session, now);
        JSONObject notifications = null;
        if (valid && session.has("localNotifications")) {
            notifications = session.getJSONObject("localNotifications");
            for (String key : new String[]{"diagnosticUrionFrames", "stepDiagnostics"}) {
                if (notifications.has(key) && !(notifications.opt(key) instanceof Boolean))
                    throw new IllegalArgumentException(key + " must be a boolean.");
            }
            if (notifications.has("mutedUploads")) {
                JSONArray mutedUploads = notifications.getJSONArray("mutedUploads");
                for (int index = 0; index < mutedUploads.length(); index++) {
                    Object key = mutedUploads.get(index);
                    if (!"bloodPressure".equals(key) && !"bloodOxygen".equals(key) && !"steps".equals(key) && !"heartRate".equals(key))
                        throw new IllegalArgumentException("Unknown upload notification type.");
                }
            }
            for (String key : new String[]{"incidentDelivery", "incidentDeliveryUnavailable"}) {
                if (!notifications.has(key)) continue;
                JSONObject message = notifications.getJSONObject(key);
                for (String field : new String[]{"title", "body"}) {
                    if (!(message.opt(field) instanceof String) || message.optString(field).isEmpty())
                        throw new IllegalArgumentException("Incident delivery notifications require a title and body.");
                }
            }
        }
        boolean changed = !valid || previous == null || !previous.optString("accountId").equals(session.optString("accountId")) || previous.optDouble("expiresAt") != session.optDouble("expiresAt");
        if (changed) revoke();
        if (valid) state.put("session", BLEBackgroundProtocol.object("accountId", session.optString("accountId"), "expiresAt", session.opt("expiresAt")));
        else state.remove("session");
        if (notifications != null) state.put("localNotifications", BLEBackgroundProtocol.copy(notifications));
        if (state.optBoolean("armed") && !active(now)) { revoke(); changed = true; }
        if (configuration() != null) save(snapshot());
        return changed;
    }
    private static boolean sameValue(Object left, Object right) {
        if (left instanceof JSONObject && right instanceof JSONObject) {
            JSONObject first = (JSONObject)left, second = (JSONObject)right;
            if (first.length() != second.length()) return false;
            Iterator<String> keys = first.keys();
            while (keys.hasNext()) {
                String key = keys.next();
                if (!second.has(key) || !sameValue(first.opt(key), second.opt(key))) return false;
            }
            return true;
        }
        if (left instanceof JSONArray && right instanceof JSONArray) {
            JSONArray first = (JSONArray)left, second = (JSONArray)right;
            if (first.length() != second.length()) return false;
            for (int index = 0; index < first.length(); index++) if (!sameValue(first.opt(index), second.opt(index))) return false;
            return true;
        }
        return java.util.Objects.equals(left, right);
    }
    public void configure(JSONObject configuration, double now) throws Exception {
        JSONObject scope = configuration.optJSONObject("restoration");
        if (!validSession(session(), now) || !validSession(scope, now) ||
            !session().optString("accountId").equals(scope.optString("accountId")) ||
            scope.optDouble("expiresAt") > session().optDouble("expiresAt")) throw new IllegalStateException("Recovery requires a matching unexpired session.");
        JSONObject previous = configuration();
        JSONObject previousScope = previous == null ? null : previous.optJSONObject("restoration");
        boolean sameProtocol = previousScope != null && scope.optString("accountId").equals(previousScope.optString("accountId"));
        for (String key : new String[]{"deviceId", "serviceUuid", "notifyCharacteristicUuid", "writeCharacteristicUuid", "packetLength", "checksum", "rules"}) {
            if (previous == null || !sameValue(previous.opt(key), configuration.opt(key))) sameProtocol = false;
        }
        JSONObject incidents = sameProtocol ? state.optJSONObject("incidents") : null;
        JSONObject notifications = state.optJSONObject("localNotifications");
        revoke();
        JSONObject next = snapshot();
        next.put("configuration", BLEBackgroundProtocol.copy(configuration)).put("armed", false);
        if (incidents != null) next.put("incidents", incidents);
        if (notifications != null) next.put("localNotifications", notifications);
        save(next);
    }
    public void arm(double now) throws Exception {
        JSONObject next = snapshot(); next.put("armed", true);
        if (!canRestore(next, now)) throw new IllegalStateException("Recovery credential expired.");
        save(next);
    }
    public boolean saveIncidents(JSONObject incidents, double now) {
        if (!active(now)) return false;
        try { JSONObject next = snapshot(); next.put("incidents", incidents); save(next); return true; }
        catch (Exception error) { return false; }
    }
    public void setHistory(JSONObject options, double now) throws Exception {
        JSONObject config = configuration();
        if (!active(now) || !config.optString("deviceId").equalsIgnoreCase(options.optString("deviceId")) ||
            !sameSession(session(), options.optJSONObject("session")) || config.optInt("packetLength") != 16 ||
            !"sum8".equals(config.optString("checksum"))) throw new IllegalStateException("History requires the matching armed watch and session.");
        BLEBackgroundHistory.validateOptions(options);
        JSONObject next = snapshot(); next.put("urionBPHistory", BLEBackgroundProtocol.copy(options)); save(next);
    }
    public JSONObject history(double now) {
        if (!active(now)) return null;
        JSONObject options = state.optJSONObject("urionBPHistory");
        if (options == null || !sameSession(session(), options.optJSONObject("session"))) return null;
        return BLEBackgroundProtocol.copy(options);
    }
    public JSONObject localNotifications(double now) {
        return active(now) ? state.optJSONObject("localNotifications") : null;
    }
    public JSONObject cursor(String serial, int kind) throws Exception {
        JSONObject accounts = storage.loadCursors();
        if (accounts == null) return new JSONObject();
        JSONObject account = accounts.optJSONObject(session().optString("accountId"));
        JSONObject watch = account == null ? null : account.optJSONObject(serial);
        JSONObject cursor = watch == null ? null : watch.optJSONObject(String.valueOf(kind));
        return cursor == null ? new JSONObject() : cursor;
    }
    public boolean saveCursor(String serial, int kind, JSONObject reading, double now) {
        if (!active(now)) return false;
        try {
            JSONObject accounts = storage.loadCursors(); if (accounts == null) accounts = new JSONObject();
            String accountId = session().getString("accountId");
            JSONObject account = accounts.optJSONObject(accountId); if (account == null) account = new JSONObject();
            JSONObject watch = account.optJSONObject(serial); if (watch == null) watch = new JSONObject();
            JSONObject cursor = BLEBackgroundProtocol.object("timestamp", reading.getLong("timestamp"));
            if (kind == BLEBackgroundHistory.PO) cursor.put("spo2", reading.getJSONObject("payload").getJSONObject("readingValue").getInt("spo2"));
            watch.put(String.valueOf(kind), cursor); account.put(serial, watch); accounts.put(accountId, account);
            storage.saveCursors(accounts); return true;
        } catch (Exception error) { return false; }
    }
}

package com.hme.bluetoothle.background;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.UserManager;
import android.util.Log;

/** BOOT_COMPLETED is delivered after unlock; no direct-boot credentials or alarm restart loop. */
public final class BLEBackgroundRecoveryReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context context, Intent intent) {
        if (!Intent.ACTION_BOOT_COMPLETED.equals(intent.getAction())) return;
        if (!context.getSystemService(UserManager.class).isUserUnlocked()) return;
        try {
            BLEBackgroundRecovery recovery = BLEBackgroundStore.recovery(context);
            boolean watch = recovery.active(System.currentTimeMillis() / 1000.0);
            if (!watch) recovery.revoke();
            if (!watch) {
                boolean reading = false;
                for (BLEBackgroundReadingMonitor.Kind kind : BLEBackgroundReadingMonitor.Kind.values()) {
                    try { reading |= BLEBackgroundStore.reading(context, kind) != null; }
                    catch (Exception error) { Log.w("BLEBackground", "One saved reading configuration is unavailable."); }
                }
                if (!reading) return;
            }
            context.startForegroundService(new Intent(context, BLEBackgroundService.class).setAction(BLEBackgroundService.RECOVER));
        } catch (Exception error) {
            // OEM policy, restricted battery state, missing permission or secure storage can prevent recovery.
            Log.w("BLEBackground", "Boot recovery unavailable; foreground interaction may be required.");
        }
    }
}

package top.lvleme.lvleme

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.content.ContextCompat

/**
 * Restores [LvLeMeForegroundService] after device reboot or app upgrade when
 * the user previously opted into continuous background guard AND still holds
 * the required location permissions.
 *
 * Strictly wrapped against Android 14+ ForegroundServiceStartNotAllowedException
 * and SecurityException so boot broadcasts never crash the process.
 */
class BootCompletedReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            return
        }

        val appCtx = context.applicationContext
        if (!LvLeMeForegroundService.isGuardEnabled(appCtx)) {
            return
        }

        val collector = DeviceTelemetryCollector(appCtx)
        if (!collector.hasAnyLocationPermission()) {
            return
        }

        // On Android 10+ (especially Android 14+), starting a location foreground
        // service from a background broadcast requires ACCESS_BACKGROUND_LOCATION.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            !collector.hasBackgroundLocationPermission()
        ) {
            return
        }

        val profile = LvLeMeForegroundService.loadPowerProfile(appCtx)
        val svcIntent = Intent(appCtx, LvLeMeForegroundService::class.java).apply {
            putExtra(LvLeMeForegroundService.EXTRA_POWER_PROFILE, profile)
        }
        try {
            ContextCompat.startForegroundService(appCtx, svcIntent)
        } catch (_: SecurityException) {
            // Permission revoked concurrently or background FGS denied by OS.
        } catch (_: IllegalStateException) {
            // Covers Android 12+/14+ ForegroundServiceStartNotAllowedException cleanly.
        } catch (_: Exception) {
        }
    }
}

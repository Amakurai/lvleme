package top.lvleme.lvleme

import android.Manifest
import android.annotation.SuppressLint
import android.app.AppOpsManager
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.os.Process
import android.telephony.TelephonyManager
import androidx.core.content.ContextCompat
import java.util.Calendar

/**
 * Collects transparent on-device status metrics (device model, battery,
 * charging, Wi-Fi SSID / 5G / 4G / Mobile / Offline, daily screen time, persistent
 * unlock count & network switch intervals, and per-app foreground duration via
 * Android UsageStatsManager) strictly after explicit user consent.
 */
class DeviceTelemetryCollector(private val context: Context) {

    private val localStore = TelemetryLocalStore(context)

    fun hasLocationPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.ACCESS_FINE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
    }

    fun hasCoarseLocationPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.ACCESS_COARSE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
    }

    fun hasAnyLocationPermission(): Boolean {
        return hasLocationPermission() || hasCoarseLocationPermission()
    }

    fun hasBackgroundLocationPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.ACCESS_BACKGROUND_LOCATION
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            hasAnyLocationPermission()
        }
    }

    fun hasNotificationPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    fun hasPhoneStatePermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.READ_PHONE_STATE
        ) == PackageManager.PERMISSION_GRANTED
    }

    fun hasActivityRecognitionPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.ACTIVITY_RECOGNITION
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    fun hasUsageStatsPermission(): Boolean {
        val appOps = context.getSystemService(Context.APP_OPS_SERVICE) as? AppOpsManager
            ?: return false
        val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            appOps.unsafeCheckOpNoThrow(
                AppOpsManager.OPSTR_GET_USAGE_STATS,
                Process.myUid(),
                context.packageName
            )
        } else {
            @Suppress("DEPRECATION")
            appOps.checkOpNoThrow(
                AppOpsManager.OPSTR_GET_USAGE_STATS,
                Process.myUid(),
                context.packageName
            )
        }
        return mode == AppOpsManager.MODE_ALLOWED
    }

    fun isBatteryOptimizationIgnored(): Boolean {
        return try {
            val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
            pm?.isIgnoringBatteryOptimizations(context.packageName) ?: false
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Live permission health audit returned by MethodChannel `getPermissionStatus`.
     */
    fun collectPermissionStatus(): Map<String, Boolean> {
        return mapOf(
            "fineLocation" to hasLocationPermission(),
            "backgroundLocation" to hasBackgroundLocationPermission(),
            "notifications" to hasNotificationPermission(),
            "phoneState" to hasPhoneStatePermission(),
            "usageStats" to hasUsageStatsPermission(),
            "batteryOptimizationIgnored" to isBatteryOptimizationIgnored()
        )
    }

    fun collectSnapshot(
        unlockCountToday: Int? = null,
        lastMockDetected: Boolean = TelemetryEventBus.lastMockLocationDetected,
        isWalkingWithPhone: Boolean = TelemetryEventBus.isWalkingWithPhone
    ): Map<String, Any?> {
        val battery = readBatteryStatus()
        val network = readNetworkStatus()
        val usage = readTodayAppUsage()

        val (todayKey, storedUnlockCount, lastUnlockAt) = localStore.getUnlockStatsToday()
        TelemetryEventBus.resetUnlockIfStaleDay(todayKey)
        val busTodayCount = TelemetryEventBus.getUnlockCountForDay(todayKey)
        val candidateCount = if (unlockCountToday != null && TelemetryEventBus.unlockCountDayKey == todayKey) {
            unlockCountToday
        } else {
            busTodayCount
        }
        val persistedUnlockCount = maxOf(candidateCount, storedUnlockCount)
        TelemetryEventBus.syncUnlockStats(todayKey, persistedUnlockCount, lastUnlockAt)

        val netLabel = formatNetworkLabel(network.first, network.second)
        val intervals = localStore.getTodayNetworkIntervals(
            currentLabel = netLabel,
            currentIsWifi = network.first == "wifi"
        )

        val model = "${Build.MANUFACTURER} ${Build.MODEL}".trim()
        val snapshot = mutableMapOf<String, Any?>(
            "device_model" to model,
            "battery_pct" to battery.first,
            "is_charging" to battery.second,
            "network_type" to network.first,
            "wifi_ssid" to network.second,
            "screen_time_minutes" to usage.first,
            "unlock_count" to persistedUnlockCount,
            "last_unlock_at" to lastUnlockAt,
            "is_mock" to lastMockDetected,
            "has_usage_permission" to hasUsageStatsPermission(),
            "has_location_permission" to hasLocationPermission(),
            "has_background_location_permission" to hasBackgroundLocationPermission(),
            "app_usages" to usage.second,
            "network_intervals" to intervals,
            "is_walking_with_phone" to isWalkingWithPhone
        )

        val resolvedLoc = TelemetryEventBus.lastLocation ?: readLastKnownLocation()
        resolvedLoc?.let { loc ->
            snapshot["lat"] = loc.latitude
            snapshot["lng"] = loc.longitude
            snapshot["speed_kmh"] = (loc.speed * 3.6f).toDouble()
        }
        return snapshot
    }

    @SuppressLint("MissingPermission")
    private fun readLastKnownLocation(): Location? {
        if (!hasAnyLocationPermission()) return null
        val lm = context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
            ?: return null
        var best: Location? = null
        val providers = buildList {
            if (hasLocationPermission()) {
                add(LocationManager.GPS_PROVIDER)
            }
            add(LocationManager.NETWORK_PROVIDER)
            add(LocationManager.PASSIVE_PROVIDER)
        }
        for (provider in providers) {
            val candidate = try {
                lm.getLastKnownLocation(provider)
            } catch (_: Exception) {
                null
            }
            if (candidate != null && (best == null || candidate.time > best.time)) {
                best = candidate
            }
        }
        if (best != null) {
            TelemetryEventBus.lastLocation = best
        }
        return best
    }

    fun readBatteryStatus(): Pair<Int, Boolean> {
        val intent = try {
            context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        } catch (_: Exception) {
            null
        }
        val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, 80) ?: 80
        val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        val pct = if (scale > 0) ((level * 100) / scale).coerceIn(0, 100) else 80
        val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL
        return Pair(pct, charging)
    }

    fun readNetworkStatus(): Pair<String, String?> {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return Pair("offline", null)
        val net = try {
            cm.activeNetwork
        } catch (_: Exception) {
            null
        } ?: return Pair("offline", null)
        val caps = try {
            cm.getNetworkCapabilities(net)
        } catch (_: Exception) {
            null
        } ?: return Pair("offline", null)

        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
            val ssid = readWifiSsid()
            return Pair("wifi", ssid)
        }
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) {
            return Pair(detectCellularGeneration(), null)
        }
        return Pair("offline", null)
    }

    fun formatNetworkLabel(networkType: String, wifiSsid: String?): String {
        return when (networkType) {
            "wifi" -> wifiSsid?.takeIf { it.isNotBlank() } ?: "Wi-Fi"
            "mobile5g" -> "5G 流量"
            "mobile4g" -> "4G 流量"
            "mobile" -> "移动流量"
            else -> "离线"
        }
    }

    @SuppressLint("MissingPermission")
    private fun detectCellularGeneration(): String {
        if (!hasPhoneStatePermission()) return "mobile"
        return try {
            val tm = context.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
                ?: return "mobile"
            val dataType = tm.dataNetworkType
            when {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                    dataType == TelephonyManager.NETWORK_TYPE_NR -> "mobile5g"
                dataType == TelephonyManager.NETWORK_TYPE_LTE -> "mobile4g"
                else -> "mobile"
            }
        } catch (_: Exception) {
            "mobile"
        }
    }

    @Suppress("DEPRECATION")
    private fun readWifiSsid(): String? {
        if (!hasLocationPermission()) return null
        return try {
            val wm = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                ?: return null
            val raw = wm.connectionInfo?.ssid?.replace("\"", "")
            if (raw.isNullOrBlank() || raw == "<unknown ssid>") null else raw
        } catch (_: Exception) {
            null
        }
    }

    private fun readTodayAppUsage(): Pair<Int, List<Map<String, Any>>> {
        if (!hasUsageStatsPermission()) {
            return Pair(0, emptyList())
        }
        val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as? UsageStatsManager
            ?: return Pair(0, emptyList())
        val cal = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        val start = cal.timeInMillis
        val end = System.currentTimeMillis()
        val stats = try {
            usm.queryUsageStats(UsageStatsManager.INTERVAL_DAILY, start, end)
        } catch (_: Exception) {
            null
        } ?: return Pair(0, emptyList())

        // Deduplicate & merge duplicate package buckets returned by INTERVAL_DAILY,
        // and sum foreground time across ALL apps (not only top 8) for true daily screen time.
        val mergedForegroundMs = LinkedHashMap<String, Long>()
        for (stat in stats) {
            val pkg = stat.packageName
            val fgMs = stat.totalTimeInForeground
            if (pkg.isNullOrBlank() || fgMs <= 0L) continue
            mergedForegroundMs[pkg] = (mergedForegroundMs[pkg] ?: 0L) + fgMs
        }

        var totalMs = 0L
        for (fgMs in mergedForegroundMs.values) {
            totalMs += fgMs
        }

        val pm = context.packageManager
        val entries = mergedForegroundMs.entries
            .asSequence()
            .filter { it.value >= 60_000L }
            .sortedByDescending { it.value }
            .take(8)
            .map { (pkg, fgMs) ->
                val mins = (fgMs / 60_000L).toInt()
                val label = resolveAppLabel(pm, pkg)
                val isVideo = pkg in VIDEO_SOCIAL_PACKAGES
                mapOf(
                    "package_name" to pkg,
                    "app_name" to label,
                    "duration_minutes" to mins,
                    "open_count" to 1,
                    "is_video_or_social" to isVideo
                )
            }
            .toList()

        return Pair((totalMs / 60_000L).toInt(), entries)
    }

    private fun resolveAppLabel(pm: PackageManager, pkg: String): String {
        KNOWN_APP_NAMES[pkg]?.let { return it }
        return try {
            val info = pm.getApplicationInfo(pkg, 0)
            pm.getApplicationLabel(info).toString()
        } catch (_: Exception) {
            pkg
        }
    }

    companion object {
        private val VIDEO_SOCIAL_PACKAGES = setOf(
            "tv.danmaku.bili",
            "com.ss.android.ugc.aweme",
            "com.ss.android.ugc.aweme.lite",
            "com.xingin.xhs",
            "com.smile.gifmaker"
        )

        private val KNOWN_APP_NAMES = mapOf(
            "com.tencent.mm" to "微信",
            "com.tencent.mobileqq" to "QQ",
            "tv.danmaku.bili" to "哔哩哔哩",
            "com.ss.android.ugc.aweme" to "抖音",
            "com.xingin.xhs" to "小红书",
            "top.lvleme.lvleme" to "绿了么"
        )
    }
}

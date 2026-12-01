package top.lvleme.lvleme

import android.Manifest
import android.annotation.SuppressLint
import android.app.AppOpsManager
import android.app.usage.UsageEvents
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
            "activityRecognition" to hasActivityRecognitionPermission(),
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
        if (end <= start) {
            return Pair(0, emptyList())
        }

        // Prefer precise UsageEvents pairing strictly clamped to [localMidnight, now]
        // so UTC-aligned INTERVAL_DAILY buckets never leak yesterday's screen time
        // between 00:00 and 08:00 in UTC+8 (or any non-UTC timezone).
        readTodayAppUsageFromEvents(usm, start, end)?.let { return it }

        // Safe fallback if queryEvents is unavailable or throws on a vendor ROM;
        // still strictly clamps per-app and total duration to [start, end].
        return readTodayAppUsageFallback(usm, start, end)
    }

    private fun readTodayAppUsageFromEvents(
        usm: UsageStatsManager,
        start: Long,
        end: Long
    ): Pair<Int, List<Map<String, Any>>>? {
        val maxWindowMs = (end - start).coerceAtLeast(0L)
        if (maxWindowMs <= 0L) {
            return Pair(0, emptyList())
        }

        val lookbackStart = (start - PRE_MIDNIGHT_LOOKBACK_MS).coerceAtLeast(0L)
        val usageEvents = try {
            usm.queryEvents(lookbackStart, end)
        } catch (_: Exception) {
            null
        } ?: return null

        val event = UsageEvents.Event()
        val activeComponents = HashMap<String, MutableMap<String, Long>>()
        val pkgSessionStart = HashMap<String, Long>()
        val seenPackages = HashSet<String>()
        val mergedForegroundMs = LinkedHashMap<String, Long>()
        val openCounts = HashMap<String, Int>()
        val mergedIntervals = ArrayList<Pair<Long, Long>>()
        var anyScreenOffSinceStart = false
        var firstResumeAfterStartMs: Long? = null

        fun recordInterval(pkg: String, rawStart: Long, rawEnd: Long) {
            val segStart = maxOf(rawStart, start)
            val segEnd = minOf(rawEnd, end)
            val duration = segEnd - segStart
            if (duration <= 0L) return
            val nextPkgTotal = ((mergedForegroundMs[pkg] ?: 0L) + duration).coerceAtMost(maxWindowMs)
            mergedForegroundMs[pkg] = nextPkgTotal
            mergedIntervals.add(Pair(segStart, segEnd))
        }

        fun closeAllActive(atTs: Long) {
            if (pkgSessionStart.isEmpty()) return
            for ((pkg, sessionStart) in pkgSessionStart) {
                recordInterval(pkg, sessionStart, atTs)
            }
            pkgSessionStart.clear()
            activeComponents.clear()
        }

        try {
            while (usageEvents.hasNextEvent()) {
                if (!usageEvents.getNextEvent(event)) break
                val ts = event.timeStamp
                if (ts > end) continue
                val type = event.eventType

                if (isScreenOffOrShutdownEvent(type)) {
                    closeAllActive(ts)
                    if (ts >= start) {
                        anyScreenOffSinceStart = true
                    }
                    continue
                }

                val pkg = event.packageName
                if (pkg.isNullOrBlank()) continue
                val compKey = event.className ?: ""

                when {
                    isForegroundResumeEvent(type) -> {
                        seenPackages.add(pkg)
                        if (ts >= start && firstResumeAfterStartMs == null) {
                            firstResumeAfterStartMs = ts
                        }
                        val comps = activeComponents.getOrPut(pkg) { LinkedHashMap() }
                        if (comps.isEmpty()) {
                            pkgSessionStart[pkg] = ts
                            if (ts >= start) {
                                openCounts[pkg] = (openCounts[pkg] ?: 0) + 1
                            }
                        }
                        comps[compKey] = ts
                    }
                    isForegroundPauseEvent(type) -> {
                        val comps = activeComponents[pkg]
                        if (comps != null && comps.isNotEmpty()) {
                            val removed = comps.remove(compKey)
                            if (removed == null && (compKey.isEmpty() || comps.size == 1)) {
                                comps.clear()
                            }
                            if (comps.isEmpty()) {
                                activeComponents.remove(pkg)
                                val sessionStart = pkgSessionStart.remove(pkg)
                                if (sessionStart != null) {
                                    recordInterval(pkg, sessionStart, ts)
                                }
                            }
                        } else if (
                            ts > start &&
                            pkg !in seenPackages &&
                            !anyScreenOffSinceStart &&
                            (firstResumeAfterStartMs == null ||
                                ts - firstResumeAfterStartMs <= CROSS_MIDNIGHT_HANDOFF_GRACE_MS)
                        ) {
                            // App was already continuously in foreground before the lookback window.
                            recordInterval(pkg, start, ts)
                            openCounts[pkg] = (openCounts[pkg] ?: 0) + 1
                        }
                        seenPackages.add(pkg)
                    }
                    isActivityStoppedEvent(type) -> {
                        val comps = activeComponents[pkg]
                        if (comps != null && comps.containsKey(compKey)) {
                            comps.remove(compKey)
                            if (comps.isEmpty()) {
                                activeComponents.remove(pkg)
                                val sessionStart = pkgSessionStart.remove(pkg)
                                if (sessionStart != null) {
                                    recordInterval(pkg, sessionStart, ts)
                                }
                            }
                        }
                    }
                }
            }
        } catch (_: Exception) {
            return null
        }

        // Close apps still in foreground at `end` (now); avoid extrapolating an unclosed
        // pre-midnight session if the screen is currently off.
        val interactiveNow = isDeviceInteractive()
        for ((pkg, sessionStart) in pkgSessionStart) {
            if (!interactiveNow && sessionStart < start) {
                continue
            }
            recordInterval(pkg, sessionStart, end)
        }
        pkgSessionStart.clear()
        activeComponents.clear()

        val totalMs = computeUnionDurationMs(mergedIntervals, maxWindowMs)
        return buildUsageResult(mergedForegroundMs, openCounts, totalMs, maxWindowMs)
    }

    private fun readTodayAppUsageFallback(
        usm: UsageStatsManager,
        start: Long,
        end: Long
    ): Pair<Int, List<Map<String, Any>>> {
        val maxWindowMs = (end - start).coerceAtLeast(0L)
        if (maxWindowMs <= 0L) {
            return Pair(0, emptyList())
        }
        val stats = try {
            usm.queryUsageStats(UsageStatsManager.INTERVAL_DAILY, start, end)
        } catch (_: Exception) {
            null
        } ?: return Pair(0, emptyList())

        val mergedForegroundMs = LinkedHashMap<String, Long>()
        for (stat in stats) {
            val pkg = stat.packageName
            val fgMs = stat.totalTimeInForeground
            if (pkg.isNullOrBlank() || fgMs <= 0L) continue
            if (stat.lastTimeUsed in 1L until start) continue
            val nextTotal = ((mergedForegroundMs[pkg] ?: 0L) + fgMs).coerceAtMost(maxWindowMs)
            mergedForegroundMs[pkg] = nextTotal
        }

        var rawTotalMs = 0L
        for (fgMs in mergedForegroundMs.values) {
            rawTotalMs += fgMs
            if (rawTotalMs >= maxWindowMs) {
                rawTotalMs = maxWindowMs
                break
            }
        }
        return buildUsageResult(
            mergedForegroundMs = mergedForegroundMs,
            openCounts = emptyMap(),
            totalMs = rawTotalMs.coerceIn(0L, maxWindowMs),
            maxWindowMs = maxWindowMs
        )
    }

    private fun buildUsageResult(
        mergedForegroundMs: Map<String, Long>,
        openCounts: Map<String, Int>,
        totalMs: Long,
        maxWindowMs: Long
    ): Pair<Int, List<Map<String, Any>>> {
        val maxWindowMinutes = (maxWindowMs / 60_000L).toInt().coerceAtLeast(0)
        val clampedTotalMinutes = (totalMs.coerceIn(0L, maxWindowMs) / 60_000L)
            .toInt()
            .coerceIn(0, maxWindowMinutes)

        val pm = context.packageManager
        val entries = mergedForegroundMs.entries
            .asSequence()
            .filter { it.value >= 60_000L }
            .sortedByDescending { it.value }
            .take(8)
            .map { (pkg, fgMs) ->
                val mins = (fgMs.coerceIn(0L, maxWindowMs) / 60_000L)
                    .toInt()
                    .coerceIn(0, maxWindowMinutes)
                val label = resolveAppLabel(pm, pkg)
                val isVideo = pkg in VIDEO_SOCIAL_PACKAGES
                val opens = (openCounts[pkg] ?: 1).coerceAtLeast(1)
                mapOf(
                    "package_name" to pkg,
                    "app_name" to label,
                    "duration_minutes" to mins,
                    "open_count" to opens,
                    "is_video_or_social" to isVideo
                )
            }
            .toList()

        return Pair(clampedTotalMinutes, entries)
    }

    private fun computeUnionDurationMs(
        intervals: List<Pair<Long, Long>>,
        maxWindowMs: Long
    ): Long {
        if (intervals.isEmpty() || maxWindowMs <= 0L) return 0L
        val sorted = intervals.sortedBy { it.first }
        var total = 0L
        var curStart = sorted[0].first
        var curEnd = sorted[0].second
        for (i in 1 until sorted.size) {
            val (s, e) = sorted[i]
            if (s <= curEnd) {
                if (e > curEnd) curEnd = e
            } else {
                total += (curEnd - curStart)
                curStart = s
                curEnd = e
            }
        }
        total += (curEnd - curStart)
        return total.coerceIn(0L, maxWindowMs)
    }

    private fun isDeviceInteractive(): Boolean {
        return try {
            val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
            pm?.isInteractive ?: true
        } catch (_: Exception) {
            true
        }
    }

    @Suppress("DEPRECATION")
    private fun isForegroundResumeEvent(eventType: Int): Boolean {
        return eventType == UsageEvents.Event.MOVE_TO_FOREGROUND ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                eventType == UsageEvents.Event.ACTIVITY_RESUMED)
    }

    @Suppress("DEPRECATION")
    private fun isForegroundPauseEvent(eventType: Int): Boolean {
        return eventType == UsageEvents.Event.MOVE_TO_BACKGROUND ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                eventType == UsageEvents.Event.ACTIVITY_PAUSED)
    }

    private fun isActivityStoppedEvent(eventType: Int): Boolean {
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            eventType == UsageEvents.Event.ACTIVITY_STOPPED
    }

    private fun isScreenOffOrShutdownEvent(eventType: Int): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            (eventType == UsageEvents.Event.SCREEN_NON_INTERACTIVE ||
                eventType == UsageEvents.Event.KEYGUARD_SHOWN)
        ) {
            return true
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            eventType == UsageEvents.Event.DEVICE_SHUTDOWN
        ) {
            return true
        }
        return false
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
        private const val PRE_MIDNIGHT_LOOKBACK_MS = 6L * 60L * 60L * 1000L
        private const val CROSS_MIDNIGHT_HANDOFF_GRACE_MS = 2_000L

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

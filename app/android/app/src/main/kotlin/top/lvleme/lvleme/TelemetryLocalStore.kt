package top.lvleme.lvleme

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Midnight-reset persistent local store for daily telemetry stats:
 * - Today's screen unlock count
 * - Last screen unlock ISO timestamp
 * - All-day network switch intervals ({label, start, end, is_wifi})
 *
 * Uses a synchronized in-memory cache with write throttling for same-network
 * interval timestamp refreshes so frequent GPS callbacks never re-parse or
 * re-serialize full JSON on the main thread, while still flushing real network
 * transitions, unlock increments, and midnight rollovers immediately.
 */
class TelemetryLocalStore(context: Context) {

    private val prefs = context.applicationContext.getSharedPreferences(
        PREFS_NAME,
        Context.MODE_PRIVATE
    )

    fun getUnlockCountToday(nowMs: Long = System.currentTimeMillis()): Int = synchronized(lock) {
        ensureLoadedAndCurrentDayLocked(nowMs)
        cachedUnlockCount
    }

    fun getLastUnlockAtIso(nowMs: Long = System.currentTimeMillis()): String? = synchronized(lock) {
        ensureLoadedAndCurrentDayLocked(nowMs)
        cachedLastUnlockAt
    }

    /**
     * Atomically returns (dayKey, unlockCountToday, lastUnlockAtIso) after ensuring
     * midnight rollover has been applied.
     */
    fun getUnlockStatsToday(nowMs: Long = System.currentTimeMillis()): Triple<String, Int, String?> =
        synchronized(lock) {
            ensureLoadedAndCurrentDayLocked(nowMs)
            Triple(cachedDayKey ?: formatDayKey(nowMs), cachedUnlockCount, cachedLastUnlockAt)
        }

    fun incrementUnlockCount(nowMs: Long = System.currentTimeMillis()): Pair<Int, String> =
        synchronized(lock) {
            ensureLoadedAndCurrentDayLocked(nowMs)
            cachedUnlockCount += 1
            val nowIso = formatIsoLocal(nowMs)
            cachedLastUnlockAt = nowIso
            prefs.edit()
                .putString(KEY_DAY_KEY, cachedDayKey)
                .putInt(KEY_UNLOCK_COUNT, cachedUnlockCount)
                .putString(KEY_LAST_UNLOCK_AT, nowIso)
                .apply()
            Pair(cachedUnlockCount, nowIso)
        }

    /**
     * Records a network state observation or transition for today.
     * Returns true if this represents a new network interval (transition or first entry today).
     */
    fun recordNetworkTransition(
        label: String,
        isWifi: Boolean,
        nowMs: Long = System.currentTimeMillis()
    ): Boolean = synchronized(lock) {
        ensureLoadedAndCurrentDayLocked(nowMs)
        recordNetworkTransitionLocked(label, isWifi, nowMs)
    }

    /**
     * Returns today's complete list of network switch intervals formatted for Flutter:
     * List<Map<String, Any>> of {label, start, end, is_wifi}.
     *
     * When [currentLabel] is provided, refreshes the active interval's end timestamp
     * in memory (throttled persistence) or appends a new interval if the network changed.
     */
    fun getTodayNetworkIntervals(
        currentLabel: String? = null,
        currentIsWifi: Boolean = false,
        nowMs: Long = System.currentTimeMillis()
    ): List<Map<String, Any>> = synchronized(lock) {
        ensureLoadedAndCurrentDayLocked(nowMs)
        if (!currentLabel.isNullOrBlank()) {
            recordNetworkTransitionLocked(currentLabel, currentIsWifi, nowMs)
        }
        val result = ArrayList<Map<String, Any>>(cachedIntervals.size)
        for (item in cachedIntervals) {
            if (item.label.isEmpty() || item.startIso.isEmpty() || item.endIso.isEmpty()) continue
            result.add(
                mapOf(
                    "label" to item.label,
                    "start" to item.startIso,
                    "end" to item.endIso,
                    "is_wifi" to item.isWifi
                )
            )
        }
        result
    }

    /**
     * Flushes any dirty in-memory interval end timestamp updates immediately
     * (e.g. when the foreground service is stopping cleanly).
     */
    fun flushPendingIntervals(nowMs: Long = System.currentTimeMillis()) = synchronized(lock) {
        if (!cacheLoaded || !intervalsDirty) return@synchronized
        flushIntervalsLocked(nowMs)
    }

    private fun ensureLoadedAndCurrentDayLocked(nowMs: Long) {
        if (!cacheLoaded) {
            cachedDayKey = prefs.getString(KEY_DAY_KEY, null)
            cachedUnlockCount = prefs.getInt(KEY_UNLOCK_COUNT, 0)
            cachedLastUnlockAt = prefs.getString(KEY_LAST_UNLOCK_AT, null)
            cachedIntervals.clear()
            parseIntervalsIntoCacheLocked()
            intervalsDirty = false
            lastIntervalsFlushMs = nowMs
            cacheLoaded = true
        }

        val today = formatDayKey(nowMs)
        if (cachedDayKey != today) {
            cachedDayKey = today
            cachedUnlockCount = 0
            cachedLastUnlockAt = null
            cachedIntervals.clear()
            intervalsDirty = false
            lastIntervalsFlushMs = nowMs
            prefs.edit()
                .putString(KEY_DAY_KEY, today)
                .putInt(KEY_UNLOCK_COUNT, 0)
                .remove(KEY_LAST_UNLOCK_AT)
                .putString(KEY_NETWORK_INTERVALS, "[]")
                .apply()
        }
    }

    private fun recordNetworkTransitionLocked(
        label: String,
        isWifi: Boolean,
        nowMs: Long
    ): Boolean {
        val cleanLabel = label.trim().ifEmpty { if (isWifi) "Wi-Fi" else "离线" }
        val nowIso = formatIsoLocal(nowMs)

        if (cachedIntervals.isEmpty()) {
            cachedIntervals.add(NetworkIntervalRecord(cleanLabel, nowIso, nowIso, isWifi))
            flushIntervalsLocked(nowMs)
            return true
        }

        val last = cachedIntervals[cachedIntervals.size - 1]
        if (last.label == cleanLabel && last.isWifi == isWifi) {
            last.endIso = nowIso
            intervalsDirty = true
            if (nowMs - lastIntervalsFlushMs >= INTERVAL_FLUSH_THROTTLE_MS) {
                flushIntervalsLocked(nowMs)
            }
            return false
        }

        last.endIso = nowIso
        cachedIntervals.add(NetworkIntervalRecord(cleanLabel, nowIso, nowIso, isWifi))
        while (cachedIntervals.size > MAX_INTERVALS_PER_DAY) {
            cachedIntervals.removeAt(0)
        }
        flushIntervalsLocked(nowMs)
        return true
    }

    private fun parseIntervalsIntoCacheLocked() {
        val raw = prefs.getString(KEY_NETWORK_INTERVALS, "[]") ?: "[]"
        val array = try {
            JSONArray(raw)
        } catch (_: Exception) {
            JSONArray()
        }
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            val label = obj.optString("label", "")
            val start = obj.optString("start", "")
            val end = obj.optString("end", "")
            if (label.isEmpty() || start.isEmpty() || end.isEmpty()) continue
            cachedIntervals.add(
                NetworkIntervalRecord(
                    label = label,
                    startIso = start,
                    endIso = end,
                    isWifi = obj.optBoolean("is_wifi", false)
                )
            )
        }
    }

    private fun flushIntervalsLocked(nowMs: Long) {
        val array = JSONArray()
        for (item in cachedIntervals) {
            val obj = JSONObject().apply {
                put("label", item.label)
                put("start", item.startIso)
                put("end", item.endIso)
                put("is_wifi", item.isWifi)
            }
            array.put(obj)
        }
        prefs.edit()
            .putString(KEY_NETWORK_INTERVALS, array.toString())
            .apply()
        intervalsDirty = false
        lastIntervalsFlushMs = nowMs
    }

    private data class NetworkIntervalRecord(
        val label: String,
        val startIso: String,
        var endIso: String,
        val isWifi: Boolean
    )

    companion object {
        private const val PREFS_NAME = "lvleme_telemetry_daily_store"
        private const val KEY_DAY_KEY = "day_key"
        private const val KEY_UNLOCK_COUNT = "unlock_count"
        private const val KEY_LAST_UNLOCK_AT = "last_unlock_at"
        private const val KEY_NETWORK_INTERVALS = "network_intervals"
        private const val MAX_INTERVALS_PER_DAY = 200
        private const val INTERVAL_FLUSH_THROTTLE_MS = 60_000L

        private val lock = Any()
        private var cacheLoaded: Boolean = false
        private var cachedDayKey: String? = null
        private var cachedUnlockCount: Int = 0
        private var cachedLastUnlockAt: String? = null
        private val cachedIntervals = ArrayList<NetworkIntervalRecord>()
        private var intervalsDirty: Boolean = false
        private var lastIntervalsFlushMs: Long = 0L

        private val dayKeyFormat = object : ThreadLocal<SimpleDateFormat>() {
            override fun initialValue(): SimpleDateFormat =
                SimpleDateFormat("yyyy-MM-dd", Locale.US)
        }

        private val isoLocalFormat = object : ThreadLocal<SimpleDateFormat>() {
            override fun initialValue(): SimpleDateFormat =
                SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS", Locale.US)
        }

        fun formatDayKey(nowMs: Long = System.currentTimeMillis()): String {
            return dayKeyFormat.get()!!.format(Date(nowMs))
        }

        /**
         * Formats local ISO-8601 timestamp compatible with Dart's DateTime.parse()
         * preserving local wall-clock hours for daily timeline displays.
         */
        fun formatIsoLocal(nowMs: Long = System.currentTimeMillis()): String {
            return isoLocalFormat.get()!!.format(Date(nowMs))
        }
    }
}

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
 * Keyed by local YYYY-MM-DD in SharedPreferences so app restarts or kills
 * never wipe today's stats, while rolling over cleanly at midnight.
 */
class TelemetryLocalStore(context: Context) {

    private val prefs = context.applicationContext.getSharedPreferences(
        PREFS_NAME,
        Context.MODE_PRIVATE
    )

    fun getUnlockCountToday(nowMs: Long = System.currentTimeMillis()): Int = synchronized(lock) {
        ensureCurrentDayLocked(nowMs)
        prefs.getInt(KEY_UNLOCK_COUNT, 0)
    }

    fun getLastUnlockAtIso(nowMs: Long = System.currentTimeMillis()): String? = synchronized(lock) {
        ensureCurrentDayLocked(nowMs)
        prefs.getString(KEY_LAST_UNLOCK_AT, null)
    }

    fun incrementUnlockCount(nowMs: Long = System.currentTimeMillis()): Pair<Int, String> =
        synchronized(lock) {
            ensureCurrentDayLocked(nowMs)
            val nextCount = prefs.getInt(KEY_UNLOCK_COUNT, 0) + 1
            val nowIso = formatIsoLocal(nowMs)
            prefs.edit()
                .putInt(KEY_UNLOCK_COUNT, nextCount)
                .putString(KEY_LAST_UNLOCK_AT, nowIso)
                .apply()
            Pair(nextCount, nowIso)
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
        ensureCurrentDayLocked(nowMs)
        recordNetworkTransitionLocked(label, isWifi, nowMs)
    }

    /**
     * Returns today's complete list of network switch intervals formatted for Flutter:
     * List<Map<String, Any>> of {label, start, end, is_wifi}.
     *
     * When [currentLabel] is provided, refreshes the active interval's end timestamp
     * (or initializes the first interval if empty) before returning.
     */
    fun getTodayNetworkIntervals(
        currentLabel: String? = null,
        currentIsWifi: Boolean = false,
        nowMs: Long = System.currentTimeMillis()
    ): List<Map<String, Any>> = synchronized(lock) {
        ensureCurrentDayLocked(nowMs)
        if (!currentLabel.isNullOrBlank()) {
            recordNetworkTransitionLocked(currentLabel, currentIsWifi, nowMs)
        }
        val array = parseIntervalsLocked()
        val result = ArrayList<Map<String, Any>>(array.length())
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            val label = obj.optString("label", "")
            val start = obj.optString("start", "")
            val end = obj.optString("end", "")
            if (label.isEmpty() || start.isEmpty() || end.isEmpty()) continue
            result.add(
                mapOf(
                    "label" to label,
                    "start" to start,
                    "end" to end,
                    "is_wifi" to obj.optBoolean("is_wifi", false)
                )
            )
        }
        result
    }

    private fun ensureCurrentDayLocked(nowMs: Long) {
        val today = formatDayKey(nowMs)
        val storedDay = prefs.getString(KEY_DAY_KEY, null)
        if (storedDay != today) {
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
        val array = parseIntervalsLocked()

        if (array.length() == 0) {
            array.put(buildIntervalObject(cleanLabel, nowIso, nowIso, isWifi))
            saveIntervalsLocked(array)
            return true
        }

        val last = array.optJSONObject(array.length() - 1)
        if (last != null &&
            last.optString("label") == cleanLabel &&
            last.optBoolean("is_wifi") == isWifi
        ) {
            last.put("end", nowIso)
            saveIntervalsLocked(array)
            return false
        }

        last?.put("end", nowIso)
        array.put(buildIntervalObject(cleanLabel, nowIso, nowIso, isWifi))

        val trimmed = if (array.length() > MAX_INTERVALS_PER_DAY) {
            val next = JSONArray()
            val startIdx = array.length() - MAX_INTERVALS_PER_DAY
            for (i in startIdx until array.length()) {
                next.put(array.getJSONObject(i))
            }
            next
        } else {
            array
        }

        saveIntervalsLocked(trimmed)
        return true
    }

    private fun buildIntervalObject(
        label: String,
        startIso: String,
        endIso: String,
        isWifi: Boolean
    ): JSONObject = JSONObject().apply {
        put("label", label)
        put("start", startIso)
        put("end", endIso)
        put("is_wifi", isWifi)
    }

    private fun parseIntervalsLocked(): JSONArray {
        val raw = prefs.getString(KEY_NETWORK_INTERVALS, "[]") ?: "[]"
        return try {
            JSONArray(raw)
        } catch (_: Exception) {
            JSONArray()
        }
    }

    private fun saveIntervalsLocked(array: JSONArray) {
        prefs.edit()
            .putString(KEY_NETWORK_INTERVALS, array.toString())
            .apply()
    }

    companion object {
        private const val PREFS_NAME = "lvleme_telemetry_daily_store"
        private const val KEY_DAY_KEY = "day_key"
        private const val KEY_UNLOCK_COUNT = "unlock_count"
        private const val KEY_LAST_UNLOCK_AT = "last_unlock_at"
        private const val KEY_NETWORK_INTERVALS = "network_intervals"
        private const val MAX_INTERVALS_PER_DAY = 200

        private val lock = Any()

        fun formatDayKey(nowMs: Long = System.currentTimeMillis()): String {
            val fmt = SimpleDateFormat("yyyy-MM-dd", Locale.US)
            return fmt.format(Date(nowMs))
        }

        /**
         * Formats local ISO-8601 timestamp compatible with Dart's DateTime.parse()
         * preserving local wall-clock hours for daily timeline displays.
         */
        fun formatIsoLocal(nowMs: Long = System.currentTimeMillis()): String {
            val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS", Locale.US)
            return fmt.format(Date(nowMs))
        }
    }
}

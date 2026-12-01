package top.lvleme.lvleme

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews

/**
 * Android 4x2 Home Screen Widget showing partner name, live status badge,
 * big bold real-time distance ("我们相距 300 M"), partner address, battery %,
 * and last updated time. Persisted in SharedPreferences and refreshed immediately
 * whenever Flutter invokes MethodChannel `updateHomeWidget`.
 */
class LvLeMeWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        for (appWidgetId in appWidgetIds) {
            updateWidget(context, appWidgetManager, appWidgetId)
        }
    }

    companion object {
        private const val PREFS_NAME = "lvleme_home_widget_prefs"
        private const val KEY_PARTNER_NAME = "partnerName"
        private const val KEY_DISTANCE_TEXT = "distanceText"
        private const val KEY_PLACE_NAME = "placeName"
        private const val KEY_BATTERY_PCT = "batteryPct"
        private const val KEY_IS_CHARGING = "isCharging"
        private const val KEY_STATUS_TEXT = "statusText"
        private const val KEY_UPDATED_TIME = "updatedTime"

        fun saveAndUpdate(
            context: Context,
            partnerName: String?,
            distanceText: String?,
            placeName: String?,
            batteryPct: Int?,
            isCharging: Boolean?,
            statusText: String?,
            updatedTime: String?
        ) {
            val appCtx = context.applicationContext
            val prefs = appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            prefs.edit().apply {
                if (partnerName != null) putString(KEY_PARTNER_NAME, partnerName)
                if (distanceText != null) putString(KEY_DISTANCE_TEXT, distanceText)
                if (placeName != null) putString(KEY_PLACE_NAME, placeName)
                if (batteryPct != null) putInt(KEY_BATTERY_PCT, batteryPct)
                if (isCharging != null) putBoolean(KEY_IS_CHARGING, isCharging)
                if (statusText != null) putString(KEY_STATUS_TEXT, statusText)
                if (updatedTime != null) putString(KEY_UPDATED_TIME, updatedTime)
            }.apply()

            val manager = AppWidgetManager.getInstance(appCtx)
            val component = ComponentName(appCtx, LvLeMeWidgetProvider::class.java)
            val widgetIds = manager.getAppWidgetIds(component)
            for (id in widgetIds) {
                updateWidget(appCtx, manager, id)
            }
        }

        fun updateWidget(
            context: Context,
            appWidgetManager: AppWidgetManager,
            appWidgetId: Int
        ) {
            val prefs = context.applicationContext.getSharedPreferences(
                PREFS_NAME,
                Context.MODE_PRIVATE
            )

            val partnerName = prefs.getString(KEY_PARTNER_NAME, null)
                ?.takeIf { it.isNotBlank() } ?: "另一半"
            val rawDistance = prefs.getString(KEY_DISTANCE_TEXT, null)
                ?.takeIf { it.isNotBlank() }
            val placeName = prefs.getString(KEY_PLACE_NAME, null)
                ?.takeIf { it.isNotBlank() } ?: "点击打开绿了么查看实时位置"
            val batteryPct = prefs.getInt(KEY_BATTERY_PCT, -1)
            val isCharging = prefs.getBoolean(KEY_IS_CHARGING, false)
            val rawStatus = prefs.getString(KEY_STATUS_TEXT, null)
                ?.takeIf { it.isNotBlank() } ?: "实时守护中"
            val updatedTime = prefs.getString(KEY_UPDATED_TIME, null)
                ?.takeIf { it.isNotBlank() } ?: "刚刚"

            val formattedDistance = when {
                rawDistance == null -> "等待定位同步"
                rawDistance.contains("相距") ||
                    rawDistance.contains("个人") ||
                    rawDistance.contains("等待") ||
                    rawDistance.contains("守护") -> rawDistance
                else -> "我们相距 $rawDistance"
            }

            val formattedStatus = if (rawStatus.startsWith("●")) rawStatus else "● $rawStatus"

            val batteryAndTime = if (batteryPct in 0..100) {
                val prefix = if (isCharging) "充电 " else "电量 "
                "$prefix$batteryPct% · $updatedTime"
            } else {
                "更新于 $updatedTime"
            }

            val launchIntent = Intent(context, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            }
            val pendingIntent = PendingIntent.getActivity(
                context,
                appWidgetId,
                launchIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )

            val views = RemoteViews(context.packageName, R.layout.lvleme_widget).apply {
                setTextViewText(R.id.widget_partner_name, partnerName)
                setTextViewText(R.id.widget_status_badge, formattedStatus)
                setTextViewText(R.id.widget_distance_text, formattedDistance)
                setTextViewText(R.id.widget_place_name, placeName)
                setTextViewText(R.id.widget_battery_time, batteryAndTime)
                setOnClickPendingIntent(R.id.widget_root, pendingIntent)
            }

            appWidgetManager.updateAppWidget(appWidgetId, views)
        }
    }
}

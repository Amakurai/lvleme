package top.lvleme.lvleme

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private var voiceMediaManager: VoiceMediaManager? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val collector = DeviceTelemetryCollector(this)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "top.lvleme/telemetry"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startGuard" -> {
                    val profile = call.argument<String>("power_profile")
                    if (!profile.isNullOrBlank()) {
                        LvLeMeForegroundService.savePowerProfile(this, profile)
                    }
                    val svc = Intent(this, LvLeMeForegroundService::class.java).apply {
                        if (!profile.isNullOrBlank()) {
                            putExtra(LvLeMeForegroundService.EXTRA_POWER_PROFILE, profile)
                        }
                    }
                    ContextCompat.startForegroundService(this, svc)
                    result.success(true)
                }
                "stopGuard" -> {
                    stopService(Intent(this, LvLeMeForegroundService::class.java))
                    result.success(true)
                }
                "setPowerProfile" -> {
                    val profile = call.argument<String>("power_profile") ?: "adaptive"
                    LvLeMeForegroundService.savePowerProfile(this, profile)
                    LvLeMeForegroundService.applyPowerProfileIfRunning(profile)
                    result.success(true)
                }
                "getDeviceTelemetry" -> {
                    val snapshot = collector.collectSnapshot(
                        unlockCountToday = TelemetryEventBus.unlockCountToday,
                        lastMockDetected = TelemetryEventBus.lastMockLocationDetected,
                        isWalkingWithPhone = TelemetryEventBus.isWalkingWithPhone
                    )
                    result.success(snapshot)
                }
                "getPermissionStatus" -> {
                    result.success(collector.collectPermissionStatus())
                }
                "requestPermissions" -> {
                    val fineAlreadyGranted = collector.hasLocationPermission()
                    if (fineAlreadyGranted &&
                        Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                        !collector.hasBackgroundLocationPermission()
                    ) {
                        // Android 11+ requires requesting ACCESS_BACKGROUND_LOCATION separately
                        // after foreground location is already granted.
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
                            9002
                        )
                    } else {
                        val perms = mutableListOf(
                            Manifest.permission.ACCESS_FINE_LOCATION,
                            Manifest.permission.ACCESS_COARSE_LOCATION,
                            Manifest.permission.READ_PHONE_STATE
                        )
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            perms.add(Manifest.permission.ACTIVITY_RECOGNITION)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            perms.add(Manifest.permission.POST_NOTIFICATIONS)
                        }
                        ActivityCompat.requestPermissions(this, perms.toTypedArray(), 9001)
                    }
                    result.success(true)
                }
                "requestBackgroundLocation" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        if (collector.hasLocationPermission()) {
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
                                9002
                            )
                        } else {
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(
                                    Manifest.permission.ACCESS_FINE_LOCATION,
                                    Manifest.permission.ACCESS_COARSE_LOCATION
                                ),
                                9001
                            )
                        }
                    }
                    result.success(true)
                }
                "openUsageStatsSettings" -> {
                    startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
                    result.success(true)
                }
                "openBatteryOptimizationSettings" -> {
                    val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                        data = Uri.parse("package:$packageName")
                    }
                    try {
                        startActivity(intent)
                    } catch (_: Exception) {
                        startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                    }
                    result.success(true)
                }
                "showNotification" -> {
                    val title = call.argument<String>("title") ?: "绿了么"
                    val body = call.argument<String>("body") ?: ""
                    showDecryptedNotification(title, body)
                    result.success(true)
                }
                "updateHomeWidget" -> {
                    val partnerName = call.argument<String>("partnerName")
                    val distanceText = call.argument<String>("distanceText")
                    val placeName = call.argument<String>("placeName")
                    val batteryPct = (call.argument<Any>("batteryPct") as? Number)?.toInt()
                    val isCharging = call.argument<Boolean>("isCharging")
                    val statusText = call.argument<String>("statusText")
                    val updatedTime = call.argument<String>("updatedTime")
                    LvLeMeWidgetProvider.saveAndUpdate(
                        context = this,
                        partnerName = partnerName,
                        distanceText = distanceText,
                        placeName = placeName,
                        batteryPct = batteryPct,
                        isCharging = isCharging,
                        statusText = statusText,
                        updatedTime = updatedTime
                    )
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "top.lvleme/telemetry_events"
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                TelemetryEventBus.listener = { payload ->
                    mainHandler.post {
                        events?.success(payload)
                    }
                }
            }

            override fun onCancel(arguments: Any?) {
                TelemetryEventBus.listener = null
            }
        })

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "top.lvleme/emergency"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "triggerAlarm" -> {
                    val sender = call.argument<String>("sender_name") ?: "另一半"
                    val message = call.argument<String>("message") ?: "请马上回复我！急事！"
                    val alertIntent = Intent(this, EmergencyAlertActivity::class.java).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        putExtra(EmergencyAlertActivity.EXTRA_SENDER, sender)
                        putExtra(EmergencyAlertActivity.EXTRA_MESSAGE, message)
                    }
                    startActivity(alertIntent)
                    result.success(true)
                }
                "stopAlarm" -> {
                    EmergencyAlertActivity.dismissIfActive()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        val mediaManager = VoiceMediaManager(this)
        voiceMediaManager = mediaManager

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "top.lvleme/media"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startRecording" -> {
                    result.success(mediaManager.startRecording())
                }
                "stopRecording" -> {
                    val cancel = (call.arguments as? Boolean)
                        ?: (if (call.arguments is Map<*, *>) call.argument<Boolean>("cancel") else null)
                        ?: false
                    result.success(mediaManager.stopRecording(cancel))
                }
                "playAudio" -> {
                    val audioB64 = (call.arguments as? String)
                        ?: (if (call.arguments is Map<*, *>) {
                            call.argument<String>("audio_b64") ?: call.argument<String>("audioB64")
                        } else null)
                    if (audioB64.isNullOrEmpty()) {
                        result.success(false)
                    } else {
                        result.success(mediaManager.playAudio(audioB64))
                    }
                }
                "stopAudio" -> {
                    result.success(mediaManager.stopAudio())
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        voiceMediaManager?.release()
        voiceMediaManager = null
        super.onDestroy()
    }

    private fun showDecryptedNotification(title: String, body: String) {
        val nm = getSystemService(NotificationManager::class.java) ?: return
        val channelId = "lvleme_events_channel"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = NotificationChannel(
                channelId,
                "情侣报备与加密消息",
                NotificationManager.IMPORTANCE_HIGH
            )
            nm.createNotificationChannel(ch)
        }
        val launchIntent = Intent(this, MainActivity::class.java)
        val pending = PendingIntent.getActivity(
            this,
            100,
            launchIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val notif = NotificationCompat.Builder(this, channelId)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(title)
            .setContentText(body)
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setContentIntent(pending)
            .build()
        nm.notify((System.currentTimeMillis() % 100000).toInt(), notif)
    }
}

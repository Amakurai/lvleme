package top.lvleme.lvleme

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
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
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

class MainActivity : FlutterActivity() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private var voiceMediaManager: VoiceMediaManager? = null
    private var telemetryEventListener: ((Map<String, Any?>) -> Unit)? = null
    private var mediaEventListener: ((Map<String, Any>) -> Unit)? = null

    private var pendingInitialInviteCode: String? = null
    private var activePermissionRequest: PendingPermissionRequest? = null
    private val permissionRequestCodeSeq = AtomicInteger(9100)

    private class PendingPermissionRequest(
        val requestCode: Int,
        private val result: MethodChannel.Result,
        val onCompleted: (permissions: Array<out String>, grantResults: IntArray, reply: (Boolean) -> Unit) -> Unit
    ) {
        private val replied = AtomicBoolean(false)

        fun reply(value: Boolean) {
            if (replied.compareAndSet(false, true)) {
                try {
                    result.success(value)
                } catch (_: Exception) {
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        extractInviteCode(intent)?.let { code ->
            pendingInitialInviteCode = code
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        extractInviteCode(intent)?.let { code ->
            TelemetryEventBus.emit(mapOf("invite_code" to code))
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val collector = DeviceTelemetryCollector(this)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(
            messenger,
            "top.lvleme/telemetry"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startGuard" -> {
                    if (!collector.hasAnyLocationPermission()) {
                        LvLeMeForegroundService.setGuardEnabled(this, false)
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    val profile = call.argument<String>("power_profile")
                    if (!profile.isNullOrBlank()) {
                        LvLeMeForegroundService.savePowerProfile(this, profile)
                    }
                    val svc = Intent(this, LvLeMeForegroundService::class.java).apply {
                        if (!profile.isNullOrBlank()) {
                            putExtra(LvLeMeForegroundService.EXTRA_POWER_PROFILE, profile)
                        }
                    }
                    val started = try {
                        ContextCompat.startForegroundService(this, svc)
                        LvLeMeForegroundService.setGuardEnabled(this, true)
                        true
                    } catch (_: SecurityException) {
                        LvLeMeForegroundService.setGuardEnabled(this, false)
                        false
                    } catch (_: IllegalStateException) {
                        // Covers Android 12+/14+ ForegroundServiceStartNotAllowedException cleanly.
                        LvLeMeForegroundService.setGuardEnabled(this, false)
                        false
                    } catch (_: Exception) {
                        LvLeMeForegroundService.setGuardEnabled(this, false)
                        false
                    }
                    result.success(started)
                }
                "stopGuard" -> {
                    LvLeMeForegroundService.setGuardEnabled(this, false)
                    try {
                        stopService(Intent(this, LvLeMeForegroundService::class.java))
                    } catch (_: Exception) {
                    }
                    result.success(true)
                }
                "setPowerProfile" -> {
                    val profile = call.argument<String>("power_profile") ?: "adaptive"
                    LvLeMeForegroundService.savePowerProfile(this, profile)
                    LvLeMeForegroundService.applyPowerProfileIfRunning(profile)
                    result.success(true)
                }
                "getDeviceTelemetry" -> {
                    val todayKey = TelemetryLocalStore.formatDayKey()
                    val snapshot = collector.collectSnapshot(
                        unlockCountToday = TelemetryEventBus.getUnlockCountForDay(todayKey),
                        lastMockDetected = TelemetryEventBus.lastMockLocationDetected,
                        isWalkingWithPhone = TelemetryEventBus.isWalkingWithPhone
                    )
                    result.success(snapshot)
                }
                "getPermissionStatus" -> {
                    result.success(collector.collectPermissionStatus())
                }
                "requestPermissions" -> {
                    handleCorePermissionsRequest(collector, result)
                }
                "requestBackgroundLocation" -> {
                    handleBackgroundLocationRequest(collector, result)
                }
                "requestSinglePermission" -> {
                    val permissionKey = call.argument<String>("permission")
                    handleSinglePermissionRequest(collector, permissionKey, result)
                }
                "getInitialInviteCode" -> {
                    val code = pendingInitialInviteCode
                    pendingInitialInviteCode = null
                    result.success(code)
                }
                "openUsageStatsSettings" -> {
                    val opened = startActivityWithFallback(
                        Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS)
                    )
                    result.success(opened)
                }
                "openBatteryOptimizationSettings" -> {
                    val directIntent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                        data = Uri.parse("package:$packageName")
                    }
                    val opened = startActivityWithFallback(
                        directIntent,
                        Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                    )
                    result.success(opened)
                }
                "canUseFullScreenIntent" -> {
                    val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                        val nm = getSystemService(NotificationManager::class.java)
                        nm?.canUseFullScreenIntent() ?: false
                    } else {
                        true
                    }
                    result.success(allowed)
                }
                "openFullScreenIntentSettings" -> {
                    val opened = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                        val fsiIntent = Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT).apply {
                            data = Uri.parse("package:$packageName")
                        }
                        startActivityWithFallback(fsiIntent)
                    } else {
                        false
                    }
                    result.success(opened)
                }
                "showNotification" -> {
                    val title = call.argument<String>("title") ?: "绿了么"
                    val body = call.argument<String>("body") ?: ""
                    result.success(showDecryptedNotification(collector, title, body))
                }
                "updateHomeWidget" -> {
                    val partnerName = call.argument<String>("partnerName")
                    val distanceText = call.argument<String>("distanceText")
                    val placeName = call.argument<String>("placeName")
                    val batteryPct = (call.argument<Any>("batteryPct") as? Number)?.toInt()
                    val isCharging = call.argument<Boolean>("isCharging")
                    val statusText = call.argument<String>("statusText")
                    val updatedTime = call.argument<String>("updatedTime")
                    val updated = LvLeMeWidgetProvider.saveAndUpdate(
                        context = this,
                        partnerName = partnerName,
                        distanceText = distanceText,
                        placeName = placeName,
                        batteryPct = batteryPct,
                        isCharging = isCharging,
                        statusText = statusText,
                        updatedTime = updatedTime
                    )
                    result.success(updated)
                }
                "clearHomeWidget" -> {
                    result.success(LvLeMeWidgetProvider.clearAndReset(this))
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(
            messenger,
            "top.lvleme/telemetry_events"
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                telemetryEventListener?.let { TelemetryEventBus.detachListener(it) }
                if (events == null) {
                    telemetryEventListener = null
                    return
                }
                val listener: (Map<String, Any?>) -> Unit = { payload ->
                    mainHandler.post {
                        try {
                            events.success(payload)
                        } catch (_: Exception) {
                        }
                    }
                }
                telemetryEventListener = listener
                TelemetryEventBus.attachListener(listener)
            }

            override fun onCancel(arguments: Any?) {
                telemetryEventListener?.let { TelemetryEventBus.detachListener(it) }
                telemetryEventListener = null
            }
        })

        MethodChannel(
            messenger,
            "top.lvleme/emergency"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "triggerAlarm" -> {
                    val sender = call.argument<String>("sender_name") ?: "另一半"
                    val message = call.argument<String>("message") ?: "请马上回复我！急事！"
                    EmergencyAlarmPlayer.trigger(this, sender, message)
                    result.success(true)
                }
                "stopAlarm" -> {
                    EmergencyAlarmPlayer.stopAll(this)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        val mediaManager = VoiceMediaManager(this)
        voiceMediaManager = mediaManager

        MethodChannel(
            messenger,
            "top.lvleme/media"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startRecording" -> {
                    mediaManager.startRecordingAsync { started ->
                        safeMethodSuccess(result, started)
                    }
                }
                "startRecordingWithStatus" -> {
                    mediaManager.startRecordingWithStatusAsync { statusMap ->
                        safeMethodSuccess(result, statusMap)
                    }
                }
                "stopRecording" -> {
                    val cancel = (call.arguments as? Boolean)
                        ?: (if (call.arguments is Map<*, *>) call.argument<Boolean>("cancel") else null)
                        ?: false
                    mediaManager.stopRecordingAsync(cancel) { clip ->
                        safeMethodSuccess(result, clip)
                    }
                }
                "cancelRecording" -> {
                    mediaManager.stopRecordingAsync(cancel = true) { _ ->
                        safeMethodSuccess(result, true)
                    }
                }
                "playAudio" -> {
                    val audioB64 = (call.arguments as? String)
                        ?: (if (call.arguments is Map<*, *>) {
                            call.argument<String>("audio_b64") ?: call.argument<String>("audioB64")
                        } else null)
                    if (audioB64.isNullOrEmpty()) {
                        result.success(false)
                    } else {
                        mediaManager.playAudioAsync(audioB64) { ok ->
                            safeMethodSuccess(result, ok)
                        }
                    }
                }
                "stopAudio" -> {
                    mediaManager.stopAudioAsync { ok ->
                        safeMethodSuccess(result, ok)
                    }
                }
                "compressImage" -> {
                    val args = call.arguments as? Map<*, *>
                    val rawBytes = (args?.get("bytes") as? ByteArray)
                        ?: call.argument<ByteArray>("bytes")
                    val maxDimension = ((args?.get("max_dimension") as? Number)?.toInt())
                        ?: VoiceMediaManager.DEFAULT_IMAGE_MAX_DIMENSION
                    val quality = ((args?.get("quality") as? Number)?.toInt())
                        ?: VoiceMediaManager.DEFAULT_IMAGE_QUALITY
                    val maxBytes = ((args?.get("max_bytes") as? Number)?.toInt())
                        ?: VoiceMediaManager.DEFAULT_IMAGE_MAX_BYTES
                    if (rawBytes == null || rawBytes.isEmpty()) {
                        safeMethodSuccess(result, null)
                    } else {
                        mediaManager.compressImageAsync(
                            rawBytes = rawBytes,
                            maxDimension = maxDimension,
                            quality = quality,
                            maxBytes = maxBytes
                        ) { compressed ->
                            safeMethodSuccess(result, compressed)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(
            messenger,
            "top.lvleme/media_events"
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                mediaEventListener?.let { mediaManager.detachEventListener(it) }
                if (events == null) {
                    mediaEventListener = null
                    return
                }
                val listener: (Map<String, Any>) -> Unit = { payload ->
                    mainHandler.post {
                        try {
                            events.success(payload)
                        } catch (_: Exception) {
                        }
                    }
                }
                mediaEventListener = listener
                mediaManager.attachEventListener(listener)
            }

            override fun onCancel(arguments: Any?) {
                mediaEventListener?.let { mediaManager.detachEventListener(it) }
                mediaEventListener = null
            }
        })
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        LvLeMeForegroundService.notifyPermissionsUpdated()
        if (requestCode == VoiceMediaManager.REQUEST_CODE_RECORD_AUDIO &&
            grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        ) {
            voiceMediaManager?.onRecordAudioPermissionGranted()
        }

        val pending = activePermissionRequest
        if (pending != null && pending.requestCode == requestCode) {
            activePermissionRequest = null
            pending.onCompleted(permissions, grantResults) { granted ->
                pending.reply(granted)
            }
        }
    }

    override fun onStop() {
        voiceMediaManager?.cancelActiveRecordingIfNeeded()
        super.onStop()
    }

    override fun onDestroy() {
        activePermissionRequest?.reply(false)
        activePermissionRequest = null
        telemetryEventListener?.let { TelemetryEventBus.detachListener(it) }
        telemetryEventListener = null
        mediaEventListener?.let { voiceMediaManager?.detachEventListener(it) }
        mediaEventListener = null
        voiceMediaManager?.release()
        voiceMediaManager = null
        super.onDestroy()
    }

    private fun handleCorePermissionsRequest(
        collector: DeviceTelemetryCollector,
        result: MethodChannel.Result
    ) {
        val missing = mutableListOf<String>()
        if (!collector.hasLocationPermission()) {
            missing.add(Manifest.permission.ACCESS_FINE_LOCATION)
            missing.add(Manifest.permission.ACCESS_COARSE_LOCATION)
        }
        if (!collector.hasPhoneStatePermission()) {
            missing.add(Manifest.permission.READ_PHONE_STATE)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            !collector.hasActivityRecognitionPermission()
        ) {
            missing.add(Manifest.permission.ACTIVITY_RECOGNITION)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            !collector.hasNotificationPermission()
        ) {
            missing.add(Manifest.permission.POST_NOTIFICATIONS)
        }

        if (missing.isEmpty()) {
            result.success(true)
            return
        }

        launchPermissionRequest(missing.toTypedArray(), result) { _, grantResults, reply ->
            val allGranted = grantResults.isNotEmpty() &&
                grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            reply(allGranted)
        }
    }

    private fun handleBackgroundLocationRequest(
        collector: DeviceTelemetryCollector,
        result: MethodChannel.Result
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            if (collector.hasLocationPermission()) {
                result.success(true)
                return
            }
            launchPermissionRequest(
                arrayOf(
                    Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION
                ),
                result
            ) { _, _, reply ->
                reply(collector.hasAnyLocationPermission())
            }
            return
        }

        if (collector.hasBackgroundLocationPermission()) {
            result.success(true)
            return
        }

        if (!collector.hasAnyLocationPermission()) {
            // Android 11+ requires foreground location first, then background location in a second step.
            launchPermissionRequest(
                arrayOf(
                    Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION
                ),
                result
            ) { _, _, reply ->
                if (!collector.hasAnyLocationPermission()) {
                    reply(false)
                } else if (collector.hasBackgroundLocationPermission()) {
                    reply(true)
                } else {
                    launchChainedBackgroundLocation(collector, reply)
                }
            }
            return
        }

        launchPermissionRequest(
            arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
            result
        ) { _, _, reply ->
            reply(collector.hasBackgroundLocationPermission())
        }
    }

    private fun launchChainedBackgroundLocation(
        collector: DeviceTelemetryCollector,
        reply: (Boolean) -> Unit
    ) {
        val reqCode = nextPermissionRequestCode()
        val chained = PendingPermissionRequest(
            requestCode = reqCode,
            result = object : MethodChannel.Result {
                override fun success(res: Any?) {
                    reply(res == true)
                }

                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                    reply(false)
                }

                override fun notImplemented() {
                    reply(false)
                }
            },
            onCompleted = { _, _, chainedReply ->
                chainedReply(collector.hasBackgroundLocationPermission())
            }
        )
        activePermissionRequest = chained
        try {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
                reqCode
            )
        } catch (_: Exception) {
            if (activePermissionRequest === chained) {
                activePermissionRequest = null
            }
            chained.reply(false)
        }
    }

    private fun handleSinglePermissionRequest(
        collector: DeviceTelemetryCollector,
        permissionKey: String?,
        result: MethodChannel.Result
    ) {
        when (permissionKey) {
            "fineLocation" -> {
                if (collector.hasLocationPermission()) {
                    result.success(true)
                    return
                }
                launchPermissionRequest(
                    arrayOf(
                        Manifest.permission.ACCESS_FINE_LOCATION,
                        Manifest.permission.ACCESS_COARSE_LOCATION
                    ),
                    result
                ) { _, _, reply ->
                    reply(collector.hasLocationPermission())
                }
            }
            "backgroundLocation" -> {
                handleBackgroundLocationRequest(collector, result)
            }
            "notifications" -> {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
                    collector.hasNotificationPermission()
                ) {
                    result.success(true)
                    return
                }
                launchPermissionRequest(
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    result
                ) { _, _, reply ->
                    reply(collector.hasNotificationPermission())
                }
            }
            "phoneState" -> {
                if (collector.hasPhoneStatePermission()) {
                    result.success(true)
                    return
                }
                launchPermissionRequest(
                    arrayOf(Manifest.permission.READ_PHONE_STATE),
                    result
                ) { _, _, reply ->
                    reply(collector.hasPhoneStatePermission())
                }
            }
            "activityRecognition" -> {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
                    collector.hasActivityRecognitionPermission()
                ) {
                    result.success(true)
                    return
                }
                launchPermissionRequest(
                    arrayOf(Manifest.permission.ACTIVITY_RECOGNITION),
                    result
                ) { _, _, reply ->
                    reply(collector.hasActivityRecognitionPermission())
                }
            }
            else -> result.success(false)
        }
    }

    private fun launchPermissionRequest(
        permissions: Array<String>,
        result: MethodChannel.Result,
        onCompleted: (Array<out String>, IntArray, (Boolean) -> Unit) -> Unit
    ) {
        activePermissionRequest?.reply(false)
        val reqCode = nextPermissionRequestCode()
        val request = PendingPermissionRequest(reqCode, result, onCompleted)
        activePermissionRequest = request
        try {
            ActivityCompat.requestPermissions(this, permissions, reqCode)
        } catch (_: Exception) {
            if (activePermissionRequest === request) {
                activePermissionRequest = null
            }
            request.reply(false)
        }
    }

    private fun nextPermissionRequestCode(): Int {
        val next = permissionRequestCodeSeq.incrementAndGet()
        if (next > 9990) {
            permissionRequestCodeSeq.set(9100)
        }
        return next
    }

    private fun extractInviteCode(src: Intent?): String? {
        val uri = src?.data ?: return null
        if (!uri.scheme.equals("lvleme", ignoreCase = true) ||
            !uri.host.equals("pair", ignoreCase = true)
        ) {
            return null
        }
        val raw = uri.getQueryParameter("code")?.trim()?.uppercase(Locale.US) ?: return null
        return if (INVITE_CODE_REGEX.matches(raw)) raw else null
    }

    private fun startActivityWithFallback(vararg intents: Intent): Boolean {
        for (intent in intents) {
            try {
                startActivity(intent)
                return true
            } catch (_: ActivityNotFoundException) {
            } catch (_: SecurityException) {
            } catch (_: Exception) {
            }
        }
        return openAppDetailsSettings()
    }

    private fun openAppDetailsSettings(): Boolean {
        return try {
            val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:$packageName")
            }
            startActivity(details)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun showDecryptedNotification(
        collector: DeviceTelemetryCollector,
        title: String,
        body: String
    ): Boolean {
        if (!collector.hasNotificationPermission()) {
            return false
        }
        val nm = getSystemService(NotificationManager::class.java) ?: return false
        val channelId = "lvleme_events_channel"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = NotificationChannel(
                channelId,
                "情侣报备与加密消息",
                NotificationManager.IMPORTANCE_HIGH
            )
            nm.createNotificationChannel(ch)
        }
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val notifId = notificationIdSeq.incrementAndGet()
        val pending = PendingIntent.getActivity(
            this,
            notifId,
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
        return try {
            nm.notify(notifId, notif)
            true
        } catch (_: SecurityException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun safeMethodSuccess(result: MethodChannel.Result, value: Any?) {
        try {
            result.success(value)
        } catch (_: Exception) {
        }
    }

    companion object {
        private val INVITE_CODE_REGEX = Regex("^[A-Z0-9]{6}$")
        private val notificationIdSeq = AtomicInteger(30000)
    }
}

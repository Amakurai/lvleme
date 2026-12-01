package top.lvleme.lvleme

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.telephony.TelephonyManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * In-process broadcast bus relaying native Android telemetry events to Flutter's EventChannel.
 */
object TelemetryEventBus {
    @Volatile
    var listener: ((Map<String, Any?>) -> Unit)? = null

    @Volatile
    var unlockCountToday: Int = 0

    @Volatile
    var lastUnlockAtIso: String? = null

    @Volatile
    var lastMockLocationDetected: Boolean = false

    @Volatile
    var isWalkingWithPhone: Boolean = false

    @Volatile
    var lastLocation: Location? = null

    fun emit(payload: Map<String, Any?>) {
        listener?.invoke(payload)
    }
}

/**
 * Transparent visible foreground service for continuous GPS tracking,
 * midnight-reset persistent unlock & network switch logging, indoor+outdoor
 * step-detector walking-with-phone sensing, call duration tracking,
 * and mock-location detection.
 */
class LvLeMeForegroundService : Service(), LocationListener, SensorEventListener {

    private lateinit var collector: DeviceTelemetryCollector
    private lateinit var localStore: TelemetryLocalStore
    private var locationManager: LocationManager? = null
    private var connectivityManager: ConnectivityManager? = null
    private var sensorManager: SensorManager? = null
    private var stepDetectorSensor: Sensor? = null
    private var networkCallbackRegistered: Boolean = false

    private var lastLocation: Location? = null
    private var lastAccurateLocation: Location? = null
    private var lastAccurateLocationMs: Long = 0L
    private var lastSignificantMoveMs: Long = 0L
    private var currentPowerProfile: String = PROFILE_ADAPTIVE
    private var currentSamplingTierKey: String? = null
    private var lastNotificationSubtitle: String = DEFAULT_NOTIF_SUBTITLE
    private var callStartedAtMs: Long? = null

    private data class SamplingConfig(
        val tierKey: String,
        val gpsMinTimeMs: Long,
        val gpsMinDistanceM: Float,
        val netMinTimeMs: Long,
        val netMinDistanceM: Float,
        val notifSubtitle: String
    )

    @Volatile
    private var isScreenOn: Boolean = true

    private val stepLock = Any()
    private val stepTimestampsMs = ArrayDeque<Long>()
    private var lastWalkingEmitMs: Long = 0L

    private val systemReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context, intent: Intent) {
            when (intent.action) {
                Intent.ACTION_USER_PRESENT -> {
                    val (count, lastIso) = localStore.incrementUnlockCount()
                    TelemetryEventBus.unlockCountToday = count
                    TelemetryEventBus.lastUnlockAtIso = lastIso
                    isScreenOn = true
                    emitCurrentState(justUnlocked = true)
                }
                Intent.ACTION_SCREEN_ON -> {
                    isScreenOn = true
                }
                Intent.ACTION_SCREEN_OFF -> {
                    isScreenOn = false
                    synchronized(stepLock) {
                        stepTimestampsMs.clear()
                    }
                    TelemetryEventBus.isWalkingWithPhone = false
                    reconcileLocationSampling()
                }
                Intent.ACTION_POWER_CONNECTED,
                Intent.ACTION_POWER_DISCONNECTED -> {
                    reconcileLocationSampling()
                    emitCurrentState()
                }
                TelephonyManager.ACTION_PHONE_STATE_CHANGED -> {
                    val state = intent.getStringExtra(TelephonyManager.EXTRA_STATE)
                    if (state == TelephonyManager.EXTRA_STATE_OFFHOOK) {
                        callStartedAtMs = System.currentTimeMillis()
                    } else if (state == TelephonyManager.EXTRA_STATE_IDLE && callStartedAtMs != null) {
                        val durSec = ((System.currentTimeMillis() - callStartedAtMs!!) / 1000L).toInt()
                        callStartedAtMs = null
                        if (durSec >= 5) {
                            emitCurrentState(endedCallDurationSec = durSec)
                        }
                    }
                }
            }
        }
    }

    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            handleNetworkStateChange(lostNetwork = null)
        }

        override fun onCapabilitiesChanged(
            network: Network,
            networkCapabilities: NetworkCapabilities
        ) {
            handleNetworkStateChange(lostNetwork = null)
        }

        override fun onLost(network: Network) {
            handleNetworkStateChange(lostNetwork = network)
        }
    }

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        collector = DeviceTelemetryCollector(this)
        localStore = TelemetryLocalStore(this)
        currentPowerProfile = loadPowerProfile(this)
        lastSignificantMoveMs = System.currentTimeMillis()

        // Hydrate persisted daily unlock stats so app restarts never wipe today's count.
        TelemetryEventBus.unlockCountToday = localStore.getUnlockCountToday()
        TelemetryEventBus.lastUnlockAtIso = localStore.getLastUnlockAtIso()

        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
        isScreenOn = pm?.isInteractive ?: true

        createNotificationChannel()
        val notification = buildGuardNotification(DEFAULT_NOTIF_SUBTITLE)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }

        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_USER_PRESENT)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_POWER_CONNECTED)
            addAction(Intent.ACTION_POWER_DISCONNECTED)
            addAction(TelephonyManager.ACTION_PHONE_STATE_CHANGED)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(systemReceiver, filter, RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(systemReceiver, filter)
        }

        registerNetworkSwitchLogger()
        registerStepDetectorSensor()
        startLocationUpdates()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val extraProfile = intent?.getStringExtra(EXTRA_POWER_PROFILE)
        if (!extraProfile.isNullOrBlank()) {
            applyPowerProfile(extraProfile)
        }
        return START_STICKY
    }

    override fun onDestroy() {
        if (activeInstance === this) {
            activeInstance = null
        }
        try {
            unregisterReceiver(systemReceiver)
        } catch (_: Exception) {
        }
        try {
            if (networkCallbackRegistered) {
                connectivityManager?.unregisterNetworkCallback(networkCallback)
                networkCallbackRegistered = false
            }
        } catch (_: Exception) {
        }
        try {
            sensorManager?.unregisterListener(this)
        } catch (_: Exception) {
        }
        try {
            locationManager?.removeUpdates(this)
        } catch (_: Exception) {
        }
        currentSamplingTierKey = null
        TelemetryEventBus.isWalkingWithPhone = false
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun registerNetworkSwitchLogger() {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        connectivityManager = cm

        // Seed initial network state for today immediately on service boot.
        val initialNet = collector.readNetworkStatus()
        val initialLabel = collector.formatNetworkLabel(initialNet.first, initialNet.second)
        localStore.recordNetworkTransition(
            label = initialLabel,
            isWifi = initialNet.first == "wifi"
        )

        try {
            cm.registerDefaultNetworkCallback(networkCallback)
            networkCallbackRegistered = true
        } catch (_: Exception) {
            networkCallbackRegistered = false
        }
    }

    private fun handleNetworkStateChange(lostNetwork: Network?) {
        val cm = connectivityManager
        val netStatus = if (lostNetwork != null && (cm?.activeNetwork == null || cm.activeNetwork == lostNetwork)) {
            Pair("offline", null)
        } else {
            collector.readNetworkStatus()
        }
        val label = collector.formatNetworkLabel(netStatus.first, netStatus.second)
        val isWifi = netStatus.first == "wifi"
        val changed = localStore.recordNetworkTransition(label = label, isWifi = isWifi)
        if (changed) {
            emitCurrentState(networkOverride = netStatus)
        }
    }

    private fun registerStepDetectorSensor() {
        try {
            val sm = getSystemService(Context.SENSOR_SERVICE) as? SensorManager ?: return
            sensorManager = sm
            val detector = sm.getDefaultSensor(Sensor.TYPE_STEP_DETECTOR) ?: return
            stepDetectorSensor = detector
            sm.registerListener(this, detector, SensorManager.SENSOR_DELAY_NORMAL)
        } catch (_: Exception) {
            // Graceful no-op when hardware sensor or ACTIVITY_RECOGNITION is unavailable.
        }
    }

    override fun onSensorChanged(event: SensorEvent?) {
        if (event?.sensor?.type != Sensor.TYPE_STEP_DETECTOR) return
        if (!isScreenOn) return

        val now = System.currentTimeMillis()
        var shouldEmitWalking = false
        synchronized(stepLock) {
            stepTimestampsMs.addLast(now)
            while (stepTimestampsMs.isNotEmpty() && now - stepTimestampsMs.first() > STEP_WINDOW_MS) {
                stepTimestampsMs.removeFirst()
            }
            if (stepTimestampsMs.size >= WALKING_PHONE_STEP_THRESHOLD) {
                TelemetryEventBus.isWalkingWithPhone = true
                if (now - lastWalkingEmitMs >= WALKING_EMIT_COOLDOWN_MS) {
                    lastWalkingEmitMs = now
                    shouldEmitWalking = true
                }
            }
        }
        if (shouldEmitWalking) {
            emitCurrentState(forceWalkingWithPhone = true)
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {
        // No-op.
    }

    private fun isCurrentlyWalkingWithPhone(): Boolean {
        if (!isScreenOn) return false
        val now = System.currentTimeMillis()
        synchronized(stepLock) {
            while (stepTimestampsMs.isNotEmpty() && now - stepTimestampsMs.first() > STEP_WINDOW_MS) {
                stepTimestampsMs.removeFirst()
            }
            return stepTimestampsMs.size >= WALKING_PHONE_STEP_THRESHOLD
        }
    }

    private fun applyPowerProfile(profile: String) {
        currentPowerProfile = normalizePowerProfile(profile)
        reconcileLocationSampling(force = true)
    }

    private fun resolveSamplingConfig(
        motion: String,
        batteryPct: Int,
        isCharging: Boolean
    ): SamplingConfig {
        val now = System.currentTimeMillis()
        val isLowBattery = batteryPct in 1..15 && !isCharging
        if (currentPowerProfile == PROFILE_POWER_SAVER || isLowBattery) {
            return SamplingConfig(
                tierKey = if (isLowBattery) "low_battery" else "power_saver",
                gpsMinTimeMs = 120_000L,
                gpsMinDistanceM = 80f,
                netMinTimeMs = 120_000L,
                netMinDistanceM = 80f,
                notifSubtitle = if (isLowBattery) {
                    "低电量智能省电守护中 · 端到端加密"
                } else {
                    "极致省电守护模式 · 端到端加密"
                }
            )
        }
        if (currentPowerProfile == PROFILE_HIGH_ACCURACY) {
            return SamplingConfig(
                tierKey = "high_accuracy",
                gpsMinTimeMs = 8_000L,
                gpsMinDistanceM = 10f,
                netMinTimeMs = 20_000L,
                netMinDistanceM = 20f,
                notifSubtitle = "高精度实时守护中 · 端到端加密"
            )
        }

        // Adaptive profile: dynamically tune intervals by motion & screen state.
        return when (motion) {
            "driving" -> SamplingConfig(
                tierKey = "adaptive_driving",
                gpsMinTimeMs = 8_000L,
                gpsMinDistanceM = 25f,
                netMinTimeMs = 20_000L,
                netMinDistanceM = 50f,
                notifSubtitle = "乘车轨迹追踪中 · 端到端加密"
            )
            "cycling", "walking" -> SamplingConfig(
                tierKey = "adaptive_active",
                gpsMinTimeMs = 15_000L,
                gpsMinDistanceM = 15f,
                netMinTimeMs = 30_000L,
                netMinDistanceM = 30f,
                notifSubtitle = "出行动态守护中 · 端到端加密"
            )
            else -> {
                val longStillScreenOff =
                    !isScreenOn && (now - lastSignificantMoveMs >= STILL_DEEP_SLEEP_MS)
                if (longStillScreenOff) {
                    SamplingConfig(
                        tierKey = "adaptive_deep_still",
                        gpsMinTimeMs = 120_000L,
                        gpsMinDistanceM = 80f,
                        netMinTimeMs = 120_000L,
                        netMinDistanceM = 80f,
                        notifSubtitle = "熄屏静止省电守护中 · 端到端加密"
                    )
                } else {
                    SamplingConfig(
                        tierKey = "adaptive_still",
                        gpsMinTimeMs = 60_000L,
                        gpsMinDistanceM = 40f,
                        netMinTimeMs = 60_000L,
                        netMinDistanceM = 50f,
                        notifSubtitle = "静止智能省电守护中 · 端到端加密"
                    )
                }
            }
        }
    }

    private fun inferCurrentMotion(loc: Location?, walkingWithPhone: Boolean): String {
        val speedKmh = ((loc?.speed ?: 0f) * 3.6f).toDouble()
        return when {
            walkingWithPhone -> "walking"
            speedKmh >= 20.0 -> "driving"
            speedKmh >= 8.0 -> "cycling"
            speedKmh >= 1.2 -> "walking"
            else -> "still"
        }
    }

    private fun reconcileLocationSampling(force: Boolean = false) {
        val fineGranted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.ACCESS_FINE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        if (!fineGranted) return

        val lm = locationManager ?: (getSystemService(Context.LOCATION_SERVICE) as? LocationManager)
            ?: return
        locationManager = lm

        val battery = collector.readBatteryStatus()
        val motion = inferCurrentMotion(lastLocation, isCurrentlyWalkingWithPhone())
        val config = resolveSamplingConfig(
            motion = motion,
            batteryPct = battery.first,
            isCharging = battery.second
        )
        if (!force && config.tierKey == currentSamplingTierKey) {
            return
        }

        try {
            lm.removeUpdates(this)
            if (lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                lm.requestLocationUpdates(
                    LocationManager.GPS_PROVIDER,
                    config.gpsMinTimeMs,
                    config.gpsMinDistanceM,
                    this
                )
            }
            if (lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) {
                lm.requestLocationUpdates(
                    LocationManager.NETWORK_PROVIDER,
                    config.netMinTimeMs,
                    config.netMinDistanceM,
                    this
                )
            }
            currentSamplingTierKey = config.tierKey
            updateGuardNotificationSubtitle(config.notifSubtitle)
        } catch (_: SecurityException) {
        }
    }

    private fun startLocationUpdates() {
        val fineGranted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.ACCESS_FINE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        if (!fineGranted) return

        val lm = getSystemService(Context.LOCATION_SERVICE) as? LocationManager ?: return
        locationManager = lm
        reconcileLocationSampling(force = true)
        try {
            lastLocation = lm.getLastKnownLocation(LocationManager.GPS_PROVIDER)
                ?: lm.getLastKnownLocation(LocationManager.NETWORK_PROVIDER)
            lastLocation?.let { onLocationChanged(it) }
        } catch (_: SecurityException) {
        }
    }

    override fun onLocationChanged(location: Location) {
        val now = System.currentTimeMillis()
        // Drop noisy indoor/cell-tower GPS spikes (>120m accuracy) when we already
        // hold a recent accurate fix (<=60m within the last 3 minutes).
        val prevAccurate = lastAccurateLocation
        if (location.hasAccuracy() &&
            location.accuracy > MAX_ACCEPTABLE_ACCURACY_M &&
            prevAccurate != null &&
            now - lastAccurateLocationMs < ACCURATE_FIX_FRESH_MS &&
            prevAccurate.accuracy <= GOOD_ACCURACY_M
        ) {
            return
        }

        val previous = lastLocation
        val speedKmh = (location.speed * 3.6f).toDouble()
        if (previous == null ||
            location.distanceTo(previous) >= SIGNIFICANT_MOVE_METERS ||
            speedKmh >= 1.8
        ) {
            lastSignificantMoveMs = now
        }
        if (location.hasAccuracy() && location.accuracy <= GOOD_ACCURACY_M) {
            lastAccurateLocation = location
            lastAccurateLocationMs = now
        }

        lastLocation = location
        TelemetryEventBus.lastLocation = location
        val isMock = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            location.isMock
        } else {
            @Suppress("DEPRECATION")
            location.isFromMockProvider
        }
        TelemetryEventBus.lastMockLocationDetected = isMock
        reconcileLocationSampling()
        emitCurrentState()
    }

    private fun emitCurrentState(
        justUnlocked: Boolean = false,
        endedCallDurationSec: Int? = null,
        forceWalkingWithPhone: Boolean = false,
        networkOverride: Pair<String, String?>? = null
    ) {
        val battery = collector.readBatteryStatus()
        val network = networkOverride ?: collector.readNetworkStatus()
        val netLabel = collector.formatNetworkLabel(network.first, network.second)
        val intervals = localStore.getTodayNetworkIntervals(
            currentLabel = netLabel,
            currentIsWifi = network.first == "wifi"
        )
        val unlockCount = localStore.getUnlockCountToday()
        val lastUnlockAt = localStore.getLastUnlockAtIso()
        TelemetryEventBus.unlockCountToday = unlockCount
        TelemetryEventBus.lastUnlockAtIso = lastUnlockAt

        val walkingWithPhone = forceWalkingWithPhone || isCurrentlyWalkingWithPhone()
        if (walkingWithPhone) {
            lastSignificantMoveMs = System.currentTimeMillis()
            reconcileLocationSampling()
        }
        TelemetryEventBus.isWalkingWithPhone = walkingWithPhone

        val loc = lastLocation
        val speedKmh = ((loc?.speed ?: 0f) * 3.6f).toDouble()
        val motion = inferCurrentMotion(loc, walkingWithPhone)

        val payload = mutableMapOf<String, Any?>(
            "lat" to loc?.latitude,
            "lng" to loc?.longitude,
            "speed_kmh" to speedKmh,
            "motion" to motion,
            "power_tier" to (currentSamplingTierKey ?: currentPowerProfile),
            "battery_pct" to battery.first,
            "is_charging" to battery.second,
            "network_type" to network.first,
            "wifi_ssid" to network.second,
            "is_screen_on" to isScreenOn,
            "just_unlocked" to justUnlocked,
            "is_walking_with_phone" to walkingWithPhone,
            "is_mock" to TelemetryEventBus.lastMockLocationDetected,
            "unlock_count" to unlockCount,
            "last_unlock_at" to lastUnlockAt,
            "network_intervals" to intervals
        )
        if (endedCallDurationSec != null) {
            payload["call_duration_sec"] = endedCallDurationSec
        }
        TelemetryEventBus.emit(payload)
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "绿了么实时守护服务",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "透明展示情侣端到端加密定位与自动报备运行状态"
            }
            val nm = getSystemService(NotificationManager::class.java)
            nm?.createNotificationChannel(channel)
        }
    }

    private fun updateGuardNotificationSubtitle(subtitle: String) {
        if (subtitle == lastNotificationSubtitle) return
        lastNotificationSubtitle = subtitle
        val nm = getSystemService(NotificationManager::class.java) ?: return
        try {
            nm.notify(NOTIFICATION_ID, buildGuardNotification(subtitle))
        } catch (_: Exception) {
        }
    }

    private fun buildGuardNotification(subtitle: String = lastNotificationSubtitle): Notification {
        val launchIntent = Intent(this, MainActivity::class.java)
        val pending = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("绿了么正在守护中")
            .setContentText(subtitle)
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(pending)
            .build()
    }

    companion object {
        private const val CHANNEL_ID = "lvleme_guard_channel"
        private const val NOTIFICATION_ID = 20261
        private const val STEP_WINDOW_MS = 20_000L
        private const val WALKING_PHONE_STEP_THRESHOLD = 15
        private const val WALKING_EMIT_COOLDOWN_MS = 15_000L
        private const val STILL_DEEP_SLEEP_MS = 180_000L
        private const val ACCURATE_FIX_FRESH_MS = 180_000L
        private const val MAX_ACCEPTABLE_ACCURACY_M = 120f
        private const val GOOD_ACCURACY_M = 60f
        private const val SIGNIFICANT_MOVE_METERS = 25f
        private const val PREFS_NAME = "lvleme_guard_service_prefs"
        private const val KEY_POWER_PROFILE = "power_profile"
        private const val PROFILE_ADAPTIVE = "adaptive"
        private const val PROFILE_POWER_SAVER = "powerSaver"
        private const val PROFILE_HIGH_ACCURACY = "highAccuracy"
        private const val DEFAULT_NOTIF_SUBTITLE = "双向定位与自动报备已开启（端到端加密）"

        const val EXTRA_POWER_PROFILE = "extra_power_profile"

        @Volatile
        private var activeInstance: LvLeMeForegroundService? = null

        fun normalizePowerProfile(raw: String?): String = when (raw) {
            PROFILE_POWER_SAVER, PROFILE_HIGH_ACCURACY, PROFILE_ADAPTIVE -> raw
            else -> PROFILE_ADAPTIVE
        }

        fun savePowerProfile(context: Context, profile: String) {
            val normalized = normalizePowerProfile(profile)
            context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_POWER_PROFILE, normalized)
                .apply()
        }

        fun loadPowerProfile(context: Context): String {
            val raw = context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .getString(KEY_POWER_PROFILE, PROFILE_ADAPTIVE)
            return normalizePowerProfile(raw)
        }

        fun applyPowerProfileIfRunning(profile: String) {
            activeInstance?.applyPowerProfile(profile)
        }
    }
}

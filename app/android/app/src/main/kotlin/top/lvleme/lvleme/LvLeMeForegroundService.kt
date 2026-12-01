package top.lvleme.lvleme

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.telephony.TelephonyManager
import androidx.core.app.NotificationCompat
import androidx.core.location.LocationListenerCompat

/**
 * Thread-safe in-process broadcast bus relaying native Android telemetry,
 * emergency ack, and invite deep-link events to Flutter's EventChannel.
 *
 * Maintains a bounded ring buffer (max 40 events) whenever no EventChannel
 * listener is attached (e.g. while backgrounded or during Activity recreation)
 * and replays buffered events in FIFO order upon attach, prioritizing critical
 * events (`emergency_acked`, `invite_code`) so they are never evicted by
 * high-frequency GPS updates.
 */
object TelemetryEventBus {
    private const val MAX_BUFFER_SIZE = 40

    private val busLock = Any()
    private val pendingBuffer = ArrayDeque<Map<String, Any?>>()

    @Volatile
    private var activeListener: ((Map<String, Any?>) -> Unit)? = null

    private var isDraining: Boolean = false

    @Volatile
    var unlockCountDayKey: String? = null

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

    fun attachListener(listener: (Map<String, Any?>) -> Unit) {
        val shouldStartDrain = synchronized(busLock) {
            activeListener = listener
            if (pendingBuffer.isEmpty() || isDraining) {
                false
            } else {
                isDraining = true
                true
            }
        }
        if (!shouldStartDrain) return
        drainPendingLoop()
    }

    /**
     * Detaches [listener] only if it matches the currently registered reference,
     * preventing an older Activity instance's onCancel from clearing a newly
     * recreated Activity's active EventChannel subscription.
     */
    fun detachListener(listener: (Map<String, Any?>) -> Unit) {
        synchronized(busLock) {
            if (activeListener === listener) {
                activeListener = null
            }
        }
    }

    fun emit(payload: Map<String, Any?>) {
        val target: ((Map<String, Any?>) -> Unit)? = synchronized(busLock) {
            val current = activeListener
            if (current == null || isDraining) {
                enqueueLocked(payload)
                null
            } else {
                current
            }
        }
        target?.invoke(payload)
    }

    /**
     * Replays buffered events in strict FIFO order while holding [isDraining] = true
     * so concurrent [emit] calls append behind the backlog until every queued event
     * has been handed off to the listener's mainHandler before direct pass-through resumes.
     */
    private fun drainPendingLoop() {
        try {
            while (true) {
                var nextTarget: ((Map<String, Any?>) -> Unit)? = null
                var nextItem: Map<String, Any?>? = null
                synchronized(busLock) {
                    val current = activeListener
                    if (current == null || pendingBuffer.isEmpty()) {
                        isDraining = false
                        return
                    }
                    nextTarget = current
                    nextItem = pendingBuffer.removeFirst()
                }
                val listener = nextTarget
                val item = nextItem
                if (listener != null && item != null) {
                    try {
                        listener.invoke(item)
                    } catch (_: Exception) {
                    }
                }
            }
        } finally {
            synchronized(busLock) {
                if (isDraining) {
                    isDraining = false
                }
            }
        }
    }

    fun syncUnlockStats(dayKey: String, count: Int, lastIso: String?) {
        synchronized(busLock) {
            unlockCountDayKey = dayKey
            unlockCountToday = count.coerceAtLeast(0)
            lastUnlockAtIso = lastIso
        }
    }

    fun resetUnlockIfStaleDay(todayKey: String) {
        synchronized(busLock) {
            if (unlockCountDayKey != null && unlockCountDayKey != todayKey) {
                unlockCountDayKey = todayKey
                unlockCountToday = 0
                lastUnlockAtIso = null
            }
        }
    }

    fun getUnlockCountForDay(todayKey: String): Int {
        synchronized(busLock) {
            if (unlockCountDayKey != todayKey) {
                unlockCountDayKey = todayKey
                unlockCountToday = 0
                lastUnlockAtIso = null
            }
            return unlockCountToday
        }
    }

    private fun enqueueLocked(payload: Map<String, Any?>) {
        if (pendingBuffer.size >= MAX_BUFFER_SIZE) {
            // Prefer evicting the oldest non-critical telemetry event so
            // emergency_acked and invite_code events are never dropped.
            val nonCriticalIdx = pendingBuffer.indexOfFirst { !isCriticalEvent(it) }
            if (nonCriticalIdx >= 0) {
                pendingBuffer.removeAt(nonCriticalIdx)
            } else {
                pendingBuffer.removeFirst()
            }
        }
        pendingBuffer.addLast(payload)
    }

    private fun isCriticalEvent(payload: Map<String, Any?>): Boolean {
        return payload.containsKey("emergency_acked") || payload.containsKey("invite_code")
    }
}

/**
 * Transparent visible foreground service for continuous GPS tracking,
 * midnight-reset persistent unlock & network switch logging, indoor+outdoor
 * step-detector walking-with-phone sensing, call duration tracking,
 * and mock-location detection.
 */
class LvLeMeForegroundService : Service(), LocationListenerCompat, SensorEventListener {

    private val mainHandler = Handler(Looper.getMainLooper())

    private lateinit var collector: DeviceTelemetryCollector
    private lateinit var localStore: TelemetryLocalStore
    private var locationManager: LocationManager? = null
    private var connectivityManager: ConnectivityManager? = null
    private var sensorManager: SensorManager? = null
    private var stepDetectorSensor: Sensor? = null

    private var foregroundStarted: Boolean = false
    private var resourcesInitialized: Boolean = false
    private var receiverRegistered: Boolean = false
    private var networkCallbackRegistered: Boolean = false
    private var stepSensorRegistered: Boolean = false

    @Volatile
    private var isDestroyed: Boolean = false

    private var lastLocation: Location? = null
    private var lastAccurateLocation: Location? = null
    private var lastAccurateLocationMs: Long = 0L
    private var lastSignificantMoveMs: Long = 0L
    private var currentPowerProfile: String = PROFILE_ADAPTIVE
    private var currentSamplingTierKey: String? = null
    private var lastNotificationSubtitle: String = DEFAULT_NOTIF_SUBTITLE
    private var callStartedAtMs: Long? = null
    private var lastKnownLowBattery: Boolean? = null
    private var lastKnownCharging: Boolean? = null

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

    private val deepStillReevalRunnable = Runnable {
        if (!isDestroyed) {
            reconcileLocationSampling()
        }
    }

    private val walkingDecayRunnable = Runnable {
        if (isDestroyed) return@Runnable
        val stillWalking = isCurrentlyWalkingWithPhone()
        if (!stillWalking && TelemetryEventBus.isWalkingWithPhone) {
            TelemetryEventBus.isWalkingWithPhone = false
            reconcileLocationSampling()
        }
    }

    private val systemReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context, intent: Intent) {
            if (isDestroyed) return
            when (intent.action) {
                Intent.ACTION_USER_PRESENT -> {
                    val (count, lastIso) = localStore.incrementUnlockCount()
                    val todayKey = TelemetryLocalStore.formatDayKey()
                    TelemetryEventBus.syncUnlockStats(todayKey, count, lastIso)
                    isScreenOn = true
                    cancelDeepStillReeval()
                    registerStepDetectorSensor()
                    reconcileLocationSampling()
                    emitCurrentState(justUnlocked = true)
                }
                Intent.ACTION_SCREEN_ON -> {
                    isScreenOn = true
                    cancelDeepStillReeval()
                    registerStepDetectorSensor()
                    reconcileLocationSampling()
                }
                Intent.ACTION_SCREEN_OFF -> {
                    isScreenOn = false
                    synchronized(stepLock) {
                        stepTimestampsMs.clear()
                    }
                    mainHandler.removeCallbacks(walkingDecayRunnable)
                    TelemetryEventBus.isWalkingWithPhone = false
                    unregisterStepDetectorSensor()
                    reconcileLocationSampling()
                    scheduleDeepStillReevalIfNeeded()
                }
                Intent.ACTION_POWER_CONNECTED,
                Intent.ACTION_POWER_DISCONNECTED -> {
                    val battery = collector.readBatteryStatus()
                    lastKnownCharging = battery.second
                    lastKnownLowBattery = battery.first in 1..15 && !battery.second
                    reconcileLocationSampling()
                    emitCurrentState()
                }
                Intent.ACTION_BATTERY_CHANGED -> {
                    val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                    val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
                    if (level >= 0 && scale > 0) {
                        val pct = ((level * 100) / scale).coerceIn(0, 100)
                        val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
                        val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                            status == BatteryManager.BATTERY_STATUS_FULL
                        val lowBattery = pct in 1..15 && !charging
                        val changed = lowBattery != lastKnownLowBattery || charging != lastKnownCharging
                        lastKnownLowBattery = lowBattery
                        lastKnownCharging = charging
                        if (changed) {
                            reconcileLocationSampling()
                        }
                    }
                }
                LocationManager.PROVIDERS_CHANGED_ACTION -> {
                    reconcileLocationSampling(force = true)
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
            mainHandler.post {
                if (!isDestroyed) {
                    handleNetworkStateChange(lostNetwork = null)
                }
            }
        }

        override fun onCapabilitiesChanged(
            network: Network,
            networkCapabilities: NetworkCapabilities
        ) {
            mainHandler.post {
                if (!isDestroyed) {
                    handleNetworkStateChange(lostNetwork = null)
                }
            }
        }

        override fun onLost(network: Network) {
            mainHandler.post {
                if (!isDestroyed) {
                    handleNetworkStateChange(lostNetwork = network)
                }
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        isDestroyed = false
        collector = DeviceTelemetryCollector(this)
        localStore = TelemetryLocalStore(this)
        currentPowerProfile = loadPowerProfile(this)
        lastSignificantMoveMs = System.currentTimeMillis()

        // Strictly verify location permission before startForeground(FOREGROUND_SERVICE_TYPE_LOCATION)
        // to avoid SecurityException / ForegroundServiceStartNotAllowedException crashes on Android 14+.
        if (!ensureForegroundStarted()) {
            stopSelf()
            return
        }

        activeInstance = this
        initializeServiceResources()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!collector.hasAnyLocationPermission()) {
            stopSelf()
            return START_NOT_STICKY
        }

        if (!foregroundStarted && !ensureForegroundStarted()) {
            stopSelf()
            return START_NOT_STICKY
        }

        activeInstance = this
        if (!resourcesInitialized) {
            initializeServiceResources()
        }

        val extraProfile = intent?.getStringExtra(EXTRA_POWER_PROFILE)
        if (!extraProfile.isNullOrBlank()) {
            applyPowerProfile(extraProfile)
        } else {
            if (isScreenOn) {
                registerStepDetectorSensor()
            }
            reconcileLocationSampling()
        }
        return START_STICKY
    }

    private fun ensureForegroundStarted(): Boolean {
        if (!collector.hasAnyLocationPermission()) {
            return false
        }
        return try {
            createNotificationChannel()
            val notification = buildGuardNotification(lastNotificationSubtitle)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            foregroundStarted = true
            true
        } catch (_: SecurityException) {
            false
        } catch (_: IllegalStateException) {
            // Covers ForegroundServiceStartNotAllowedException on API 31+
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun initializeServiceResources() {
        if (resourcesInitialized) return
        resourcesInitialized = true

        // Hydrate persisted daily unlock stats so app restarts never wipe today's count.
        val (todayKey, countToday, lastUnlockIso) = localStore.getUnlockStatsToday()
        TelemetryEventBus.syncUnlockStats(todayKey, countToday, lastUnlockIso)

        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
        isScreenOn = pm?.isInteractive ?: true

        val initialBattery = collector.readBatteryStatus()
        lastKnownCharging = initialBattery.second
        lastKnownLowBattery = initialBattery.first in 1..15 && !initialBattery.second

        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_USER_PRESENT)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_POWER_CONNECTED)
            addAction(Intent.ACTION_POWER_DISCONNECTED)
            addAction(Intent.ACTION_BATTERY_CHANGED)
            addAction(LocationManager.PROVIDERS_CHANGED_ACTION)
            addAction(TelephonyManager.ACTION_PHONE_STATE_CHANGED)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(systemReceiver, filter, RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(systemReceiver, filter)
            }
            receiverRegistered = true
        } catch (_: Exception) {
            receiverRegistered = false
        }

        registerNetworkSwitchLogger()
        if (isScreenOn) {
            registerStepDetectorSensor()
        } else {
            scheduleDeepStillReevalIfNeeded()
        }
        startLocationUpdates()
    }

    override fun onDestroy() {
        isDestroyed = true
        mainHandler.removeCallbacksAndMessages(null)
        if (activeInstance === this) {
            activeInstance = null
        }
        try {
            if (receiverRegistered) {
                unregisterReceiver(systemReceiver)
                receiverRegistered = false
            }
        } catch (_: Exception) {
        }
        try {
            if (networkCallbackRegistered) {
                connectivityManager?.unregisterNetworkCallback(networkCallback)
                networkCallbackRegistered = false
            }
        } catch (_: Exception) {
        }
        unregisterStepDetectorSensor()
        try {
            locationManager?.removeUpdates(this)
        } catch (_: Exception) {
        }
        if (::localStore.isInitialized) {
            try {
                localStore.flushPendingIntervals()
            } catch (_: Exception) {
            }
        }
        currentSamplingTierKey = null
        foregroundStarted = false
        resourcesInitialized = false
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
        if (!isScreenOn || stepSensorRegistered) return
        if (!collector.hasActivityRecognitionPermission()) return
        try {
            val sm = sensorManager ?: (getSystemService(Context.SENSOR_SERVICE) as? SensorManager) ?: return
            sensorManager = sm
            val detector = stepDetectorSensor ?: sm.getDefaultSensor(Sensor.TYPE_STEP_DETECTOR) ?: return
            stepDetectorSensor = detector
            stepSensorRegistered = sm.registerListener(this, detector, SensorManager.SENSOR_DELAY_NORMAL)
        } catch (_: Exception) {
            stepSensorRegistered = false
        }
    }

    private fun unregisterStepDetectorSensor() {
        if (!stepSensorRegistered) return
        try {
            sensorManager?.unregisterListener(this)
        } catch (_: Exception) {
        } finally {
            stepSensorRegistered = false
        }
    }

    override fun onSensorChanged(event: SensorEvent?) {
        if (isDestroyed) return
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
        mainHandler.removeCallbacks(walkingDecayRunnable)
        mainHandler.postDelayed(walkingDecayRunnable, STEP_WINDOW_MS + 500L)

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

    private fun scheduleDeepStillReevalIfNeeded() {
        if (isDestroyed || isScreenOn) {
            cancelDeepStillReeval()
            return
        }
        val now = System.currentTimeMillis()
        val elapsed = now - lastSignificantMoveMs
        if (elapsed >= STILL_DEEP_SLEEP_MS) {
            return
        }
        val delayMs = (STILL_DEEP_SLEEP_MS - elapsed).coerceAtLeast(1_000L)
        mainHandler.removeCallbacks(deepStillReevalRunnable)
        mainHandler.postDelayed(deepStillReevalRunnable, delayMs)
    }

    private fun cancelDeepStillReeval() {
        mainHandler.removeCallbacks(deepStillReevalRunnable)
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
        if (isDestroyed) return
        val fineGranted = collector.hasLocationPermission()
        val coarseGranted = collector.hasCoarseLocationPermission()
        if (!fineGranted && !coarseGranted) return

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
            if (!isScreenOn && config.tierKey == "adaptive_still") {
                scheduleDeepStillReevalIfNeeded()
            }
            return
        }

        try {
            lm.removeUpdates(this)
        } catch (_: Exception) {
        }

        var registeredAny = false
        if (fineGranted && isProviderEnabledSafe(lm, LocationManager.GPS_PROVIDER)) {
            try {
                lm.requestLocationUpdates(
                    LocationManager.GPS_PROVIDER,
                    config.gpsMinTimeMs,
                    config.gpsMinDistanceM,
                    this,
                    Looper.getMainLooper()
                )
                registeredAny = true
            } catch (_: SecurityException) {
            } catch (_: IllegalArgumentException) {
            } catch (_: Exception) {
            }
        }

        if (isProviderEnabledSafe(lm, LocationManager.NETWORK_PROVIDER)) {
            try {
                lm.requestLocationUpdates(
                    LocationManager.NETWORK_PROVIDER,
                    config.netMinTimeMs,
                    config.netMinDistanceM,
                    this,
                    Looper.getMainLooper()
                )
                registeredAny = true
            } catch (_: SecurityException) {
            } catch (_: IllegalArgumentException) {
            } catch (_: Exception) {
            }
        }

        // Fallback to PASSIVE_PROVIDER when only coarse location is granted or active
        // providers are temporarily off, so location updates recover seamlessly.
        if ((!registeredAny || !fineGranted) && isProviderEnabledSafe(lm, LocationManager.PASSIVE_PROVIDER)) {
            try {
                lm.requestLocationUpdates(
                    LocationManager.PASSIVE_PROVIDER,
                    config.netMinTimeMs,
                    config.netMinDistanceM,
                    this,
                    Looper.getMainLooper()
                )
                registeredAny = true
            } catch (_: SecurityException) {
            } catch (_: IllegalArgumentException) {
            } catch (_: Exception) {
            }
        }

        currentSamplingTierKey = if (registeredAny) config.tierKey else null
        updateGuardNotificationSubtitle(config.notifSubtitle)
        if (!isScreenOn && config.tierKey == "adaptive_still") {
            scheduleDeepStillReevalIfNeeded()
        } else {
            cancelDeepStillReeval()
        }
    }

    private fun isProviderEnabledSafe(lm: LocationManager, provider: String): Boolean {
        return try {
            lm.isProviderEnabled(provider)
        } catch (_: Exception) {
            false
        }
    }

    private fun startLocationUpdates() {
        val fineGranted = collector.hasLocationPermission()
        val coarseGranted = collector.hasCoarseLocationPermission()
        if (!fineGranted && !coarseGranted) return

        val lm = getSystemService(Context.LOCATION_SERVICE) as? LocationManager ?: return
        locationManager = lm
        reconcileLocationSampling(force = true)

        val candidates = buildList {
            if (fineGranted) add(LocationManager.GPS_PROVIDER)
            add(LocationManager.NETWORK_PROVIDER)
            add(LocationManager.PASSIVE_PROVIDER)
        }
        var best: Location? = null
        for (provider in candidates) {
            val loc = try {
                lm.getLastKnownLocation(provider)
            } catch (_: SecurityException) {
                null
            } catch (_: Exception) {
                null
            }
            if (loc != null && (best == null || loc.time > best.time)) {
                best = loc
            }
        }
        best?.let { onLocationChanged(it) }
    }

    override fun onLocationChanged(location: Location) {
        if (isDestroyed) return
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

    @Suppress("OVERRIDE_DEPRECATION")
    override fun onStatusChanged(provider: String, status: Int, extras: Bundle?) {
        // Explicit concrete override prevents API 24-28 AbstractMethodError on ART.
    }

    override fun onProviderEnabled(provider: String) {
        mainHandler.post {
            if (!isDestroyed) {
                reconcileLocationSampling(force = true)
            }
        }
    }

    override fun onProviderDisabled(provider: String) {
        mainHandler.post {
            if (!isDestroyed) {
                reconcileLocationSampling(force = true)
            }
        }
    }

    private fun emitCurrentState(
        justUnlocked: Boolean = false,
        endedCallDurationSec: Int? = null,
        forceWalkingWithPhone: Boolean = false,
        networkOverride: Pair<String, String?>? = null
    ) {
        if (isDestroyed) return
        val battery = collector.readBatteryStatus()
        val network = networkOverride ?: collector.readNetworkStatus()
        val netLabel = collector.formatNetworkLabel(network.first, network.second)
        val intervals = localStore.getTodayNetworkIntervals(
            currentLabel = netLabel,
            currentIsWifi = network.first == "wifi"
        )
        val (todayKey, unlockCount, lastUnlockAt) = localStore.getUnlockStatsToday()
        TelemetryEventBus.syncUnlockStats(todayKey, unlockCount, lastUnlockAt)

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
        private const val KEY_GUARD_ENABLED = "guard_enabled"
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

        fun setGuardEnabled(context: Context, enabled: Boolean) {
            context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putBoolean(KEY_GUARD_ENABLED, enabled)
                .apply()
        }

        fun isGuardEnabled(context: Context): Boolean {
            return context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .getBoolean(KEY_GUARD_ENABLED, false)
        }

        fun applyPowerProfileIfRunning(profile: String) {
            val instance = activeInstance ?: return
            instance.mainHandler.post {
                if (!instance.isDestroyed) {
                    instance.applyPowerProfile(profile)
                }
            }
        }

        /**
         * Called after runtime permissions change (location / activity recognition)
         * so a running guard service immediately activates newly granted providers/sensors.
         */
        fun notifyPermissionsUpdated() {
            val instance = activeInstance ?: return
            instance.mainHandler.post {
                if (!instance.isDestroyed) {
                    if (instance.isScreenOn) {
                        instance.registerStepDetectorSensor()
                    }
                    instance.reconcileLocationSampling(force = true)
                }
            }
        }
    }
}

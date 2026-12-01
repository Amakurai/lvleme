package top.lvleme.lvleme

import android.animation.ValueAnimator
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.WindowManager
import android.view.animation.LinearInterpolator
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import androidx.core.app.NotificationCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import java.lang.ref.WeakReference
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.sin

/**
 * Process-wide singleton that immediately launches looping alarm audio (USAGE_ALARM
 * with transient exclusive audio focus, using MediaPlayer.isLooping on API 24-27 and
 * Ringtone.isLooping with MediaPlayer fallback on API 28+), continuous alarm-usage
 * vibration, and a high-priority CATEGORY_ALARM full-screen intent notification.
 *
 * By decoupling sound/vibration + full-screen notification from Activity launch,
 * emergency alerts still ring, vibrate, and present an actionable full-screen/heads-up
 * notification even when Android 10-15 Background Activity Launch (BAL) blocks raw
 * startActivity().
 */
object EmergencyAlarmPlayer {
    private const val EMERGENCY_CHANNEL_ID = "lvleme_emergency_alarm_channel"
    private const val EMERGENCY_NOTIFICATION_ID = 20269
    private const val EMERGENCY_PENDING_INTENT_REQ = 20269

    private val lock = Any()

    @Volatile
    private var isRinging: Boolean = false
    private var ringtone: Ringtone? = null
    private var mediaPlayer: MediaPlayer? = null
    private var vibrator: Vibrator? = null
    private var audioManager: AudioManager? = null
    private var audioFocusRequest: AudioFocusRequest? = null

    fun trigger(context: Context, sender: String, message: String) {
        val appCtx = context.applicationContext
        val safeSender = sender.takeIf { it.isNotBlank() } ?: "另一半"
        val safeMessage = message.takeIf { it.isNotBlank() } ?: "请马上回复我！急事！"

        // 1. Always start alarm sound & vibration immediately regardless of BAL state.
        startAlarmAndVibration(appCtx)

        // 2. Post CATEGORY_ALARM / PRIORITY_MAX full-screen intent notification so locked
        // screens wake into EmergencyAlertActivity and background states show an urgent
        // heads-up notification that opens the acknowledge screen on tap.
        val alertIntent = Intent(appCtx, EmergencyAlertActivity::class.java).apply {
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
            )
            putExtra(EmergencyAlertActivity.EXTRA_SENDER, safeSender)
            putExtra(EmergencyAlertActivity.EXTRA_MESSAGE, safeMessage)
        }
        postFullScreenAlarmNotification(appCtx, safeSender, safeMessage, alertIntent)

        // 3. When called from a live foreground Activity (or updating an already visible
        // EmergencyAlertActivity), open/refresh the full-screen Activity directly too.
        val isForegroundActivity = context is Activity && !context.isFinishing && !context.isDestroyed
        if (isForegroundActivity || EmergencyAlertActivity.isActive()) {
            try {
                context.startActivity(alertIntent)
            } catch (_: Exception) {
                // Notification fullScreenIntent/contentIntent remains available as fallback.
            }
        }
    }

    fun ensureRinging(context: Context) {
        synchronized(lock) {
            if (isRinging) return
        }
        startAlarmAndVibration(context.applicationContext)
    }

    fun stopAlarmAndNotification(context: Context) {
        val appCtx = context.applicationContext
        synchronized(lock) {
            stopAudioAndVibrationLocked()
            isRinging = false
        }
        cancelAlarmNotification(appCtx)
    }

    fun stopAll(context: Context) {
        stopAlarmAndNotification(context)
        EmergencyAlertActivity.dismissIfActive()
    }

    private fun startAlarmAndVibration(appCtx: Context) {
        synchronized(lock) {
            stopAudioAndVibrationLocked()

            val alarmAttrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ALARM)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()

            requestAlarmAudioFocusLocked(appCtx, alarmAttrs)

            val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)

            if (uri != null) {
                val started = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    startRingtoneLoopingLocked(appCtx, uri, alarmAttrs) ||
                        startMediaPlayerLoopingLocked(appCtx, uri, alarmAttrs)
                } else {
                    // API 24-27 Ringtone has no isLooping API; use MediaPlayer.isLooping = true.
                    startMediaPlayerLoopingLocked(appCtx, uri, alarmAttrs) ||
                        startRingtoneLoopingLocked(appCtx, uri, alarmAttrs)
                }
                isRinging = started
            } else {
                isRinging = true
            }

            startVibrationLocked(appCtx, alarmAttrs)
        }
    }

    private fun startRingtoneLoopingLocked(
        appCtx: Context,
        uri: android.net.Uri,
        alarmAttrs: AudioAttributes
    ): Boolean {
        return try {
            val rt = RingtoneManager.getRingtone(appCtx, uri) ?: return false
            rt.audioAttributes = alarmAttrs
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                rt.isLooping = true
            }
            rt.play()
            ringtone = rt
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun startMediaPlayerLoopingLocked(
        appCtx: Context,
        uri: android.net.Uri,
        alarmAttrs: AudioAttributes
    ): Boolean {
        val mp = MediaPlayer()
        return try {
            mp.setAudioAttributes(alarmAttrs)
            mp.setDataSource(appCtx, uri)
            mp.isLooping = true
            mp.prepare()
            mp.start()
            mediaPlayer = mp
            true
        } catch (_: Exception) {
            try {
                mp.reset()
            } catch (_: Exception) {
            }
            try {
                mp.release()
            } catch (_: Exception) {
            }
            false
        }
    }

    private fun requestAlarmAudioFocusLocked(appCtx: Context, alarmAttrs: AudioAttributes) {
        try {
            val am = appCtx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
            audioManager = am
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
                    .setAudioAttributes(alarmAttrs)
                    .setAcceptsDelayedFocusGain(false)
                    .build()
                audioFocusRequest = req
                am.requestAudioFocus(req)
            } else {
                @Suppress("DEPRECATION")
                am.requestAudioFocus(
                    null,
                    AudioManager.STREAM_ALARM,
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE
                )
            }
        } catch (_: Exception) {
        }
    }

    private fun abandonAlarmAudioFocusLocked() {
        val am = audioManager
        val req = audioFocusRequest
        audioFocusRequest = null
        if (am != null) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    if (req != null) {
                        am.abandonAudioFocusRequest(req)
                    }
                } else {
                    @Suppress("DEPRECATION")
                    am.abandonAudioFocus(null)
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun startVibrationLocked(appCtx: Context, alarmAttrs: AudioAttributes) {
        try {
            val pattern = longArrayOf(0, 600, 300, 600, 300)
            val vib = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = appCtx.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                vm?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                appCtx.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
            vibrator = vib
            if (vib == null) return

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val vibAttrs = VibrationAttributes.Builder()
                    .setUsage(VibrationAttributes.USAGE_ALARM)
                    .build()
                vib.vibrate(VibrationEffect.createWaveform(pattern, 0), vibAttrs)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                @Suppress("DEPRECATION")
                vib.vibrate(VibrationEffect.createWaveform(pattern, 0), alarmAttrs)
            } else {
                @Suppress("DEPRECATION")
                vib.vibrate(pattern, 0, alarmAttrs)
            }
        } catch (_: Exception) {
        }
    }

    private fun stopAudioAndVibrationLocked() {
        try {
            ringtone?.stop()
        } catch (_: Exception) {
        }
        ringtone = null

        val mp = mediaPlayer
        mediaPlayer = null
        if (mp != null) {
            try {
                if (mp.isPlaying) {
                    mp.stop()
                }
            } catch (_: Exception) {
            }
            try {
                mp.reset()
            } catch (_: Exception) {
            }
            try {
                mp.release()
            } catch (_: Exception) {
            }
        }

        try {
            vibrator?.cancel()
        } catch (_: Exception) {
        }
        vibrator = null

        abandonAlarmAudioFocusLocked()
    }

    private fun postFullScreenAlarmNotification(
        appCtx: Context,
        sender: String,
        message: String,
        alertIntent: Intent
    ) {
        try {
            val nm = appCtx.getSystemService(NotificationManager::class.java) ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    EMERGENCY_CHANNEL_ID,
                    "紧急联系强提醒",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description = "紧急联系锁屏全屏强提醒通道"
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                    setBypassDnd(true)
                    // Sound & continuous vibration are driven directly by EmergencyAlarmPlayer.
                    setSound(null, null)
                    enableVibration(false)
                }
                nm.createNotificationChannel(channel)
            }

            val fullScreenPendingIntent = PendingIntent.getActivity(
                appCtx,
                EMERGENCY_PENDING_INTENT_REQ,
                alertIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )

            val notification = NotificationCompat.Builder(appCtx, EMERGENCY_CHANNEL_ID)
                .setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
                .setContentTitle("$sender 正在紧急联系你")
                .setContentText(message)
                .setStyle(NotificationCompat.BigTextStyle().bigText(message))
                .setCategory(NotificationCompat.CATEGORY_ALARM)
                .setPriority(NotificationCompat.PRIORITY_MAX)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                .setOngoing(true)
                .setAutoCancel(false)
                .setSilent(true)
                .setContentIntent(fullScreenPendingIntent)
                .setFullScreenIntent(fullScreenPendingIntent, true)
                .build()

            nm.notify(EMERGENCY_NOTIFICATION_ID, notification)
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
    }

    private fun cancelAlarmNotification(appCtx: Context) {
        try {
            val nm = appCtx.getSystemService(NotificationManager::class.java) ?: return
            nm.cancel(EMERGENCY_NOTIFICATION_ID)
        } catch (_: Exception) {
        }
    }
}

/**
 * Full-screen lockscreen-capable flagship emergency alert Activity that renders
 * an animated neon-lime radar ripple canvas with a coral ringing badge, elevated
 * rounded white message card, and charcoal pill acknowledge button.
 */
class EmergencyAlertActivity : Activity() {

    private var radarBgView: EmergencyRadarBackgroundView? = null
    private var bellBadgeView: CoralRingingBellBadgeView? = null
    private var titleTextView: TextView? = null
    private var messageTextView: TextView? = null
    private var timeChipView: TextView? = null

    private var acknowledged: Boolean = false
    private var backInvokedCallback: Any? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        activeInstance = WeakReference(this)

        configureLockscreenAndSystemBars()
        registerBackInterception()

        val sender = extractSender(intent)
        val message = extractMessage(intent)

        setContentView(buildFlagshipAlertView(sender, message))
        EmergencyAlarmPlayer.ensureRinging(applicationContext)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        acknowledged = false

        val sender = extractSender(intent)
        val message = extractMessage(intent)
        val nowTime = SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date())

        titleTextView?.text = "$sender 正在紧急联系你"
        messageTextView?.text = message
        timeChipView?.text = "接收于 $nowTime"

        EmergencyAlarmPlayer.ensureRinging(applicationContext)
    }

    @Suppress("OVERRIDE_DEPRECATION")
    override fun onBackPressed() {
        // Intercept system back button so the emergency alarm cannot be accidentally
        // dismissed without sending an explicit acknowledge receipt.
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (keyCode == KeyEvent.KEYCODE_BACK) {
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    private fun registerBackInterception() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val callback = OnBackInvokedCallback {
                // Intentionally consume back gesture until user taps "确认收到".
            }
            backInvokedCallback = callback
            try {
                onBackInvokedDispatcher.registerOnBackInvokedCallback(
                    OnBackInvokedDispatcher.PRIORITY_DEFAULT,
                    callback
                )
            } catch (_: Exception) {
            }
        }
    }

    private fun unregisterBackInterception() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val callback = backInvokedCallback as? OnBackInvokedCallback
            backInvokedCallback = null
            if (callback != null) {
                try {
                    onBackInvokedDispatcher.unregisterOnBackInvokedCallback(callback)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun extractSender(src: Intent?): String {
        return src?.getStringExtra(EXTRA_SENDER)?.takeIf { it.isNotBlank() } ?: "另一半"
    }

    private fun extractMessage(src: Intent?): String {
        return src?.getStringExtra(EXTRA_MESSAGE)?.takeIf { it.isNotBlank() }
            ?: "请马上回复我！急事！"
    }

    private fun configureLockscreenAndSystemBars() {
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            )
        }

        // Edge-to-Edge layout compatible with Android 15 (API 35+) and older releases.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (Build.VERSION.SDK_INT < 35) {
            @Suppress("DEPRECATION")
            window.statusBarColor = Color.TRANSPARENT
            @Suppress("DEPRECATION")
            window.navigationBarColor = Color.TRANSPARENT
        }
        val insetsController = WindowCompat.getInsetsController(window, window.decorView)
        insetsController.isAppearanceLightStatusBars = true
        insetsController.isAppearanceLightNavigationBars = true
    }

    private fun buildFlagshipAlertView(sender: String, message: String): View {
        val root = FrameLayout(this).apply {
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
        }

        val bg = EmergencyRadarBackgroundView(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
        }
        radarBgView = bg
        root.addView(bg)

        val basePadH = dp(26)
        val basePadTop = dp(24)
        val basePadBottom = dp(28)

        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(basePadH, basePadTop + dp(28), basePadH, basePadBottom + dp(8))
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
        }

        // Apply Edge-to-Edge WindowInsets so status bar, cutout, and gesture nav bar
        // never overlap the top pill badge or bottom acknowledge button on Android 15+.
        ViewCompat.setOnApplyWindowInsetsListener(content) { v, windowInsets ->
            val bars = windowInsets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout()
            )
            v.setPadding(
                basePadH + bars.left,
                basePadTop + bars.top,
                basePadH + bars.right,
                basePadBottom + bars.bottom
            )
            windowInsets
        }

        // 1. Coral ringing top status pill badge
        val coralPillBg = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dpF(999f)
            setColor(Color.parseColor("#FF6B3D"))
            setStroke(dp(1), Color.parseColor("#66FFFFFF"))
        }
        val coralBadge = TextView(this).apply {
            text = "紧急联系 · 静音穿透强提醒"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            setTextColor(Color.WHITE)
            typeface = Typeface.DEFAULT_BOLD
            background = coralPillBg
            elevation = dpF(6f)
            outlineProvider = ViewOutlineProvider.BACKGROUND
            setPadding(dp(18), dp(8), dp(18), dp(8))
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        }
        content.addView(coralBadge)

        // Top flexible spacer
        content.addView(createSpacer(weight = 0.7f))

        // 2. Coral ringing bell emblem anchored to radar ripple focal point
        val bellView = CoralRingingBellBadgeView(this).apply {
            layoutParams = LinearLayout.LayoutParams(dp(96), dp(96)).apply {
                topMargin = dp(8)
                bottomMargin = dp(20)
            }
        }
        bellBadgeView = bellView
        content.addView(bellView)

        val updateBellOrigin = Runnable {
            val bellLoc = IntArray(2)
            val rootLoc = IntArray(2)
            bellView.getLocationInWindow(bellLoc)
            bg.getLocationInWindow(rootLoc)
            val cx = (bellLoc[0] - rootLoc[0]) + bellView.width / 2f
            val cy = (bellLoc[1] - rootLoc[1]) + bellView.height / 2f
            if (bellView.width > 0 && bellView.height > 0) {
                bg.setRippleOrigin(cx, cy)
            }
        }
        bellView.post(updateBellOrigin)
        bellView.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            bellView.post(updateBellOrigin)
        }

        // 3. Sender headline & subtitle
        val titleView = TextView(this).apply {
            text = "$sender 正在紧急联系你"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 26f)
            setTextColor(Color.parseColor("#171A18"))
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                bottomMargin = dp(8)
            }
        }
        titleTextView = titleView
        content.addView(titleView)

        val subtitleView = TextView(this).apply {
            text = "已开启最高优先级响铃与持续震动 · 请及时查看"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setTextColor(Color.parseColor("#3B4D20"))
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                bottomMargin = dp(26)
            }
        }
        content.addView(subtitleView)

        // 4. Crisp rounded white message card (24dp corners + elevation)
        val cardBg = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dpF(24f)
            setColor(Color.WHITE)
            setStroke(dp(1), Color.parseColor("#18171A18"))
        }
        val messageCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBg
            elevation = dpF(14f)
            outlineProvider = ViewOutlineProvider.BACKGROUND
            setPadding(dp(22), dp(18), dp(22), dp(24))
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        }

        val cardHeaderRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                bottomMargin = dp(12)
            }
        }

        val cardLabel = TextView(this).apply {
            text = "紧急留言"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(Color.parseColor("#6B7465"))
            typeface = Typeface.DEFAULT_BOLD
            layoutParams = LinearLayout.LayoutParams(
                0,
                LinearLayout.LayoutParams.WRAP_CONTENT,
                1f
            )
        }

        val timeChipBg = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dpF(999f)
            setColor(Color.parseColor("#EAFCD0"))
        }
        val nowTime = SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date())
        val timeChip = TextView(this).apply {
            text = "接收于 $nowTime"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            setTextColor(Color.parseColor("#2E4A0E"))
            typeface = Typeface.DEFAULT_BOLD
            background = timeChipBg
            setPadding(dp(10), dp(4), dp(10), dp(4))
        }
        timeChipView = timeChip
        cardHeaderRow.addView(cardLabel)
        cardHeaderRow.addView(timeChip)
        messageCard.addView(cardHeaderRow)

        val divider = View(this).apply {
            setBackgroundColor(Color.parseColor("#12171A18"))
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(1)
            ).apply {
                bottomMargin = dp(18)
            }
        }
        messageCard.addView(divider)

        val messageText = TextView(this).apply {
            text = message
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 20f)
            setTextColor(Color.parseColor("#171A18"))
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            setLineSpacing(dpF(4f), 1.15f)
            minHeight = dp(56)
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        }
        messageTextView = messageText
        messageCard.addView(messageText)
        content.addView(messageCard)

        // Bottom flexible spacer
        content.addView(createSpacer(weight = 1.1f))

        // 5. Sleek charcoal pill "确认收到" button with native ripple feedback
        val pillShape = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dpF(999f)
            setColor(Color.parseColor("#171A18"))
        }
        val pillRipple = RippleDrawable(
            ColorStateList.valueOf(Color.parseColor("#44C8FA6A")),
            pillShape,
            null
        )
        val confirmBtn = TextView(this).apply {
            text = "确认收到"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 18f)
            setTextColor(Color.parseColor("#C8FA6A"))
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            background = pillRipple
            elevation = dpF(10f)
            outlineProvider = ViewOutlineProvider.BACKGROUND
            isClickable = true
            isFocusable = true
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(58)
            ).apply {
                leftMargin = dp(8)
                rightMargin = dp(8)
                bottomMargin = dp(12)
            }
            setOnClickListener {
                acknowledgeAndClose()
            }
        }
        content.addView(confirmBtn)

        val footerHint = TextView(this).apply {
            text = "点击后将立即停止响铃并向对方发送已收到回执"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(Color.parseColor("#35471B"))
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        }
        content.addView(footerHint)

        root.addView(content)
        ViewCompat.requestApplyInsets(content)
        bg.startAnimations()
        bellView.startAnimation()
        return root
    }

    private fun createSpacer(weight: Float): View {
        return View(this).apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                0,
                weight
            )
        }
    }

    private fun acknowledgeAndClose() {
        if (acknowledged) return
        acknowledged = true
        EmergencyAlarmPlayer.stopAlarmAndNotification(applicationContext)
        TelemetryEventBus.emit(mapOf("emergency_acked" to true))
        finish()
    }

    override fun onDestroy() {
        unregisterBackInterception()
        radarBgView?.stopAnimations()
        bellBadgeView?.stopAnimation()
        if (isFinishing && !isChangingConfigurations) {
            EmergencyAlarmPlayer.stopAlarmAndNotification(applicationContext)
        }
        if (activeInstance?.get() === this) {
            activeInstance = null
        }
        super.onDestroy()
    }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics
        ).toInt()

    private fun dpF(value: Float): Float =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value,
            resources.displayMetrics
        )

    /**
     * Custom Android View rendering a smooth breathing neon-lime gradient
     * (#DDFD8A -> #A6F244) and pulsing concentric white-lime radar ripple rings.
     *
     * Shaders, color arrays, and transformation matrices are allocated once in
     * member fields / onSizeChanged to maintain zero per-frame allocations in onDraw.
     */
    private class EmergencyRadarBackgroundView(context: Context) : View(context) {
        private val density = resources.displayMetrics.density
        private val baseHaloRadius = 128f * density
        private val haloAmplitude = 14f * density
        private val minRippleRadius = 40f * density
        private val innerGuideRadius = 74f * density
        private val outerGuideRadius = 134f * density

        private val bgColors = intArrayOf(
            Color.parseColor("#E3FE9B"),
            Color.parseColor("#DDFD8A"),
            Color.parseColor("#B9F554"),
            Color.parseColor("#A6F244")
        )
        private val bgStops = floatArrayOf(0f, 0.26f, 0.68f, 1f)

        private val glowColors = intArrayOf(
            Color.argb(115, 255, 255, 255),
            Color.argb(46, 245, 255, 212),
            Color.TRANSPARENT
        )
        private val glowStops = floatArrayOf(0f, 0.55f, 1f)

        private val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val glowPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
        }
        private val staticGuidePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            color = Color.argb(34, 255, 255, 255)
            strokeWidth = 1f * density
        }

        private val bgMatrix = Matrix()
        private val glowMatrix = Matrix()
        private var bgShader: LinearGradient? = null
        private var glowShader: RadialGradient? = null

        private var originX: Float = -1f
        private var originY: Float = -1f
        private var ripplePhase: Float = 0f
        private var gradientPhase: Float = 0f

        private var rippleAnimator: ValueAnimator? = null
        private var gradientAnimator: ValueAnimator? = null

        fun setRippleOrigin(x: Float, y: Float) {
            originX = x
            originY = y
            invalidate()
        }

        fun startAnimations() {
            stopAnimations()
            rippleAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
                duration = 2800L
                repeatCount = ValueAnimator.INFINITE
                interpolator = LinearInterpolator()
                addUpdateListener { anim ->
                    ripplePhase = anim.animatedValue as Float
                    invalidate()
                }
                start()
            }
            gradientAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
                duration = 4200L
                repeatCount = ValueAnimator.INFINITE
                repeatMode = ValueAnimator.REVERSE
                interpolator = LinearInterpolator()
                addUpdateListener { anim ->
                    gradientPhase = anim.animatedValue as Float
                }
                start()
            }
        }

        fun stopAnimations() {
            rippleAnimator?.cancel()
            rippleAnimator = null
            gradientAnimator?.cancel()
            gradientAnimator = null
        }

        override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
            super.onSizeChanged(w, h, oldw, oldh)
            if (w <= 0 || h <= 0) return
            bgShader = LinearGradient(
                0f,
                0f,
                w * 0.25f,
                h.toFloat(),
                bgColors,
                bgStops,
                Shader.TileMode.CLAMP
            )
            bgPaint.shader = bgShader

            glowShader = RadialGradient(
                0f,
                0f,
                baseHaloRadius,
                glowColors,
                glowStops,
                Shader.TileMode.CLAMP
            )
            glowPaint.shader = glowShader
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val w = width.toFloat()
            val h = height.toFloat()
            if (w <= 0f || h <= 0f) return

            // 1. Smooth animated neon-lime gradient (#DDFD8A -> #A6F244) using cached shader
            val shift = (gradientPhase - 0.5f) * h * 0.14f
            bgShader?.let { shader ->
                bgMatrix.setTranslate(0f, shift)
                shader.setLocalMatrix(bgMatrix)
            }
            canvas.drawRect(0f, 0f, w, h, bgPaint)

            val cx = if (originX >= 0f) originX else w / 2f
            val cy = if (originY >= 0f) originY else h * 0.27f
            val maxRadius = max(w, h) * 0.56f

            // 2. Soft bright white-lime radial halo behind the coral ringing emblem
            val haloRadius = baseHaloRadius + sin(gradientPhase * Math.PI).toFloat() * haloAmplitude
            val scale = (haloRadius / baseHaloRadius).coerceAtLeast(0.1f)
            glowShader?.let { shader ->
                glowMatrix.setScale(scale, scale)
                glowMatrix.postTranslate(cx, cy)
                shader.setLocalMatrix(glowMatrix)
            }
            canvas.drawCircle(cx, cy, haloRadius, glowPaint)

            // 3. Subtle fixed radar guide circles
            canvas.drawCircle(cx, cy, innerGuideRadius, staticGuidePaint)
            canvas.drawCircle(cx, cy, outerGuideRadius, staticGuidePaint)

            // 4. Four staggered pulsing concentric white-lime radar ripple rings
            val ringCount = 4
            for (i in 0 until ringCount) {
                val rawT = (ripplePhase + i.toFloat() / ringCount) % 1f
                val eased = 1f - (1f - rawT).pow(1.65f)
                val radius = minRippleRadius + (maxRadius - minRippleRadius) * eased
                val fade = (1f - rawT).pow(1.55f)
                val alpha = (fade * 175f).toInt().coerceIn(0, 255)

                ringPaint.color = if (i % 2 == 0) {
                    Color.argb(alpha, 255, 255, 255)
                } else {
                    Color.argb(alpha, 242, 255, 194)
                }
                ringPaint.strokeWidth = (2.8f - 1.6f * rawT) * density
                canvas.drawCircle(cx, cy, radius, ringPaint)
            }
        }
    }

    /**
     * Custom Canvas-drawn coral ringing bell badge with subtle animated tilt
     * and flanking acoustic sound waves (zero OS emojis, zero per-frame allocations).
     */
    private class CoralRingingBellBadgeView(context: Context) : View(context) {
        private val density = resources.displayMetrics.density
        private val haloPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(120, 255, 255, 255)
            style = Paint.Style.FILL
        }
        private val circlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
        }
        private val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            style = Paint.Style.STROKE
            strokeWidth = 3f * density
        }
        private val bellPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            style = Paint.Style.FILL
        }
        private val wavePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
            strokeWidth = 2.4f * density
        }
        private val bellPath = Path()
        private val arcRect = RectF()

        private var phase: Float = 0f
        private var shakeAnimator: ValueAnimator? = null

        fun startAnimation() {
            stopAnimation()
            shakeAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
                duration = 1150L
                repeatCount = ValueAnimator.INFINITE
                interpolator = LinearInterpolator()
                addUpdateListener { anim ->
                    phase = anim.animatedValue as Float
                    invalidate()
                }
                start()
            }
        }

        fun stopAnimation() {
            shakeAnimator?.cancel()
            shakeAnimator = null
        }

        override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
            super.onSizeChanged(w, h, oldw, oldh)
            val cx = w / 2f
            val cy = h / 2f
            val outerR = (minOf(w, h) / 2f) - 2f * density
            val circleR = outerR - 5f * density
            if (circleR > 0f) {
                circlePaint.shader = LinearGradient(
                    cx - circleR,
                    cy - circleR,
                    cx + circleR,
                    cy + circleR,
                    Color.parseColor("#FF8552"),
                    Color.parseColor("#F05226"),
                    Shader.TileMode.CLAMP
                )
            }
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val cx = width / 2f
            val cy = height / 2f
            val outerR = (minOf(width, height) / 2f) - 2f * density
            val circleR = outerR - 5f * density
            if (circleR <= 0f) return

            // Soft translucent halo
            canvas.drawCircle(cx, cy, outerR, haloPaint)

            // Coral gradient emblem disk (cached shader)
            canvas.drawCircle(cx, cy, circleR, circlePaint)
            canvas.drawCircle(cx, cy, circleR, borderPaint)

            // Damped bell-ringing pendulum angle
            val angleDeg = if (phase < 0.65f) {
                val t = phase / 0.65f
                sin(t * Math.PI * 4.0).toFloat() * (1f - t * 0.45f) * 12f
            } else {
                0f
            }

            canvas.save()
            canvas.rotate(angleDeg, cx, cy - circleR * 0.16f)

            // Draw crisp geometric white bell
            val s = circleR * 0.46f
            bellPath.reset()
            bellPath.moveTo(cx, cy - s * 1.05f)
            bellPath.cubicTo(
                cx + s * 0.72f, cy - s * 1.05f,
                cx + s * 0.78f, cy - s * 0.25f,
                cx + s * 0.88f, cy + s * 0.42f
            )
            bellPath.lineTo(cx + s * 1.04f, cy + s * 0.62f)
            bellPath.lineTo(cx - s * 1.04f, cy + s * 0.62f)
            bellPath.lineTo(cx - s * 0.88f, cy + s * 0.42f)
            bellPath.cubicTo(
                cx - s * 0.78f, cy - s * 0.25f,
                cx - s * 0.72f, cy - s * 1.05f,
                cx, cy - s * 1.05f
            )
            bellPath.close()
            canvas.drawPath(bellPath, bellPaint)

            // Bell top knob & bottom clapper
            canvas.drawCircle(cx, cy - s * 1.15f, s * 0.18f, bellPaint)
            canvas.drawCircle(cx, cy + s * 0.86f, s * 0.24f, bellPaint)

            // Flanking acoustic waves
            val waveAlpha = (160 + (sin(phase * Math.PI * 2.0) * 95).toInt()).coerceIn(90, 255)
            wavePaint.alpha = waveAlpha
            val waveR = s * 1.32f
            arcRect.set(cx - waveR, cy - waveR, cx + waveR, cy + waveR)
            canvas.drawArc(arcRect, -32f, 52f, false, wavePaint)
            canvas.drawArc(arcRect, 160f, 52f, false, wavePaint)

            canvas.restore()
        }
    }

    companion object {
        const val EXTRA_SENDER = "sender_name"
        const val EXTRA_MESSAGE = "message"

        @Volatile
        private var activeInstance: WeakReference<EmergencyAlertActivity>? = null

        fun isActive(): Boolean {
            val act = activeInstance?.get() ?: return false
            return !act.isFinishing && !act.isDestroyed
        }

        fun dismissIfActive() {
            val act = activeInstance?.get() ?: return
            act.runOnUiThread {
                if (!act.isFinishing && !act.isDestroyed) {
                    act.finish()
                }
            }
        }
    }
}

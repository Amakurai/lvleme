package top.lvleme.lvleme

import android.animation.ValueAnimator
import android.app.Activity
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.media.AudioAttributes
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.WindowInsetsController
import android.view.WindowManager
import android.view.animation.LinearInterpolator
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import java.lang.ref.WeakReference
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.sin

/**
 * Full-screen lockscreen-capable flagship emergency alert Activity that plays a
 * looping alarm tone on USAGE_ALARM (bypassing normal ringer silent mode) and
 * renders an animated neon-lime radar ripple canvas with a coral ringing badge,
 * elevated rounded white message card, and charcoal pill acknowledge button.
 */
class EmergencyAlertActivity : Activity() {

    private var ringtone: Ringtone? = null
    private var vibrator: Vibrator? = null
    private var radarBgView: EmergencyRadarBackgroundView? = null
    private var bellBadgeView: CoralRingingBellBadgeView? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        activeInstance = WeakReference(this)

        configureLockscreenAndSystemBars()

        val sender = intent.getStringExtra(EXTRA_SENDER)?.takeIf { it.isNotBlank() } ?: "另一半"
        val message = intent.getStringExtra(EXTRA_MESSAGE)?.takeIf { it.isNotBlank() }
            ?: "请马上回复我！急事！"

        setContentView(buildFlagshipAlertView(sender, message))
        startAlarmAndVibration()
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

        window.statusBarColor = Color.parseColor("#DDFD8A")
        window.navigationBarColor = Color.parseColor("#A6F244")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.insetsController?.setSystemBarsAppearance(
                WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
                    WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS,
                WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
                    WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
            )
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility =
                View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or
                    (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR else 0)
        }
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

        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(26), dp(52), dp(26), dp(36))
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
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

        // Anchor radar ripple center precisely to the coral bell badge after layout.
        bellView.post {
            val bellLoc = IntArray(2)
            val rootLoc = IntArray(2)
            bellView.getLocationInWindow(bellLoc)
            bg.getLocationInWindow(rootLoc)
            val cx = (bellLoc[0] - rootLoc[0]) + bellView.width / 2f
            val cy = (bellLoc[1] - rootLoc[1]) + bellView.height / 2f
            bg.setRippleOrigin(cx, cy)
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
        stopAlarmAndVibration()
        TelemetryEventBus.emit(mapOf("emergency_acked" to true))
        finish()
    }

    private fun startAlarmAndVibration() {
        try {
            val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
            ringtone = RingtoneManager.getRingtone(applicationContext, uri)?.apply {
                audioAttributes = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    isLooping = true
                }
                play()
            }
        } catch (_: Exception) {
        }

        try {
            val pattern = longArrayOf(0, 600, 300, 600, 300)
            vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager
                vm.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                vibrator?.vibrate(VibrationEffect.createWaveform(pattern, 0))
            } else {
                @Suppress("DEPRECATION")
                vibrator?.vibrate(pattern, 0)
            }
        } catch (_: Exception) {
        }
    }

    private fun stopAlarmAndVibration() {
        try {
            ringtone?.stop()
        } catch (_: Exception) {
        }
        try {
            vibrator?.cancel()
        } catch (_: Exception) {
        }
    }

    override fun onDestroy() {
        radarBgView?.stopAnimations()
        bellBadgeView?.stopAnimation()
        stopAlarmAndVibration()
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
     */
    private class EmergencyRadarBackgroundView(context: Context) : View(context) {
        private val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val glowPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
        }
        private val staticGuidePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            color = Color.argb(34, 255, 255, 255)
        }

        private val density = resources.displayMetrics.density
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

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val w = width.toFloat()
            val h = height.toFloat()
            if (w <= 0f || h <= 0f) return

            // 1. Smooth animated neon-lime gradient (#DDFD8A -> #A6F244)
            val shift = (gradientPhase - 0.5f) * h * 0.14f
            bgPaint.shader = LinearGradient(
                0f,
                shift,
                w * 0.25f,
                h + shift,
                intArrayOf(
                    Color.parseColor("#E3FE9B"),
                    Color.parseColor("#DDFD8A"),
                    Color.parseColor("#B9F554"),
                    Color.parseColor("#A6F244")
                ),
                floatArrayOf(0f, 0.26f, 0.68f, 1f),
                Shader.TileMode.CLAMP
            )
            canvas.drawRect(0f, 0f, w, h, bgPaint)

            val cx = if (originX >= 0f) originX else w / 2f
            val cy = if (originY >= 0f) originY else h * 0.27f
            val minRadius = 40f * density
            val maxRadius = max(w, h) * 0.56f

            // 2. Soft bright white-lime radial halo behind the coral ringing emblem
            val haloRadius = 128f * density + sin(gradientPhase * Math.PI).toFloat() * 14f * density
            glowPaint.shader = RadialGradient(
                cx,
                cy,
                haloRadius,
                intArrayOf(
                    Color.argb(115, 255, 255, 255),
                    Color.argb(46, 245, 255, 212),
                    Color.TRANSPARENT
                ),
                floatArrayOf(0f, 0.55f, 1f),
                Shader.TileMode.CLAMP
            )
            canvas.drawCircle(cx, cy, haloRadius, glowPaint)

            // 3. Subtle fixed radar guide circles
            staticGuidePaint.strokeWidth = 1f * density
            canvas.drawCircle(cx, cy, 74f * density, staticGuidePaint)
            canvas.drawCircle(cx, cy, 134f * density, staticGuidePaint)

            // 4. Four staggered pulsing concentric white-lime radar ripple rings
            val ringCount = 4
            for (i in 0 until ringCount) {
                val rawT = (ripplePhase + i.toFloat() / ringCount) % 1f
                // Ease-out expansion for tactile radar pulse feel
                val eased = 1f - (1f - rawT).pow(1.65f)
                val radius = minRadius + (maxRadius - minRadius) * eased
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
     * and flanking acoustic sound waves (zero OS emojis).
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

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val cx = width / 2f
            val cy = height / 2f
            val outerR = (minOf(width, height) / 2f) - 2f * density
            val circleR = outerR - 5f * density
            if (circleR <= 0f) return

            // Soft translucent halo
            canvas.drawCircle(cx, cy, outerR, haloPaint)

            // Coral gradient emblem disk
            circlePaint.shader = LinearGradient(
                cx - circleR,
                cy - circleR,
                cx + circleR,
                cy + circleR,
                Color.parseColor("#FF8552"),
                Color.parseColor("#F05226"),
                Shader.TileMode.CLAMP
            )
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

        fun dismissIfActive() {
            val act = activeInstance?.get() ?: return
            act.runOnUiThread {
                if (!act.isFinishing) {
                    act.stopAlarmAndVibration()
                    act.finish()
                }
            }
        }
    }
}

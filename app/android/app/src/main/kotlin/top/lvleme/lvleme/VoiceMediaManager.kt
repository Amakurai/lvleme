package top.lvleme.lvleme

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.ExifInterface
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Base64
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import kotlin.math.roundToInt

/**
 * Dependency-free Android voice recorder and playback manager (API 24+) wired to
 * `MethodChannel("top.lvleme/media")` and `EventChannel("top.lvleme/media_events")`.
 *
 * Runs all MediaRecorder / MediaPlayer setup, temp file I/O, and Base64 encode/decode
 * work on a dedicated single-thread background executor and posts MethodChannel
 * results & media events back to the main thread.
 */
class VoiceMediaManager(private val activity: Activity) {

    private val appContext: Context = activity.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "lvleme-voice-media").apply { isDaemon = true }
    }
    private val ioExecutor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "lvleme-image-io").apply { isDaemon = true }
    }

    private val lock = Any()
    private val listenerLock = Any()

    @Volatile
    private var released: Boolean = false

    @Volatile
    private var eventListener: ((Map<String, Any>) -> Unit)? = null

    private var mediaRecorder: MediaRecorder? = null
    private var mediaPlayer: MediaPlayer? = null

    private var isRecording: Boolean = false
    private var recordingStartElapsedMs: Long = 0L
    private var recordingEndedElapsedMs: Long = 0L
    private var recorderAutoStopped: Boolean = false

    private val audioManager: AudioManager? =
        appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    private var activeFocusRequest: AudioFocusRequest? = null
    private var hasAudioFocus: Boolean = false

    private val focusChangeListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        if (focusChange == AudioManager.AUDIOFOCUS_LOSS ||
            focusChange == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT
        ) {
            submitSafe {
                val stoppedPlayer = synchronized(lock) {
                    val wasPlaying = mediaPlayer != null
                    stopAudioLocked()
                    wasPlaying
                }
                if (stoppedPlayer) {
                    emitMediaEvent("playback_completed", "Audio focus lost")
                }
            }
        }
    }

    private val recordFile: File
        get() = File(appContext.cacheDir, RECORD_FILE_NAME)

    private val playFile: File
        get() = File(appContext.cacheDir, PLAY_FILE_NAME)

    init {
        // Purge any orphaned temp files from a prior abnormal termination off the UI thread.
        submitSafe {
            deleteFileQuietly(recordFile)
            deleteFileQuietly(playFile)
        }
    }

    fun attachEventListener(listener: (Map<String, Any>) -> Unit) {
        synchronized(listenerLock) {
            eventListener = listener
        }
    }

    fun detachEventListener(listener: (Map<String, Any>) -> Unit) {
        synchronized(listenerLock) {
            if (eventListener === listener) {
                eventListener = null
            }
        }
    }

    fun startRecordingAsync(onResult: (Boolean) -> Unit) {
        startRecordingWithStatusAsync { statusMap ->
            onResult(statusMap["status"] == STATUS_STARTED)
        }
    }

    /**
     * Checks/requests [Manifest.permission.RECORD_AUDIO] and begins recording
     * 16kHz mono 24kbps AAC/M4A (max 30s, max 142KB recorder limit to reserve
     * MP4 moov atom headroom below 150KB).
     *
     * Delivers `mapOf("status" to "started" | "permission_pending" | "permission_denied" | "error")`
     * on the main thread.
     */
    fun startRecordingWithStatusAsync(onResult: (Map<String, Any>) -> Unit) {
        if (released) {
            postResult(onResult, mapOf("status" to STATUS_ERROR))
            return
        }

        if (!hasRecordAudioPermission()) {
            val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val alreadyRequested = prefs.getBoolean(KEY_RECORD_AUDIO_REQUESTED, false)
            val canShowRationale = try {
                ActivityCompat.shouldShowRequestPermissionRationale(
                    activity,
                    Manifest.permission.RECORD_AUDIO
                )
            } catch (_: Exception) {
                false
            }

            if (!alreadyRequested || canShowRationale) {
                prefs.edit().putBoolean(KEY_RECORD_AUDIO_REQUESTED, true).apply()
                mainHandler.post {
                    try {
                        ActivityCompat.requestPermissions(
                            activity,
                            arrayOf(Manifest.permission.RECORD_AUDIO),
                            REQUEST_CODE_RECORD_AUDIO
                        )
                    } catch (_: Exception) {
                    }
                    onResult(mapOf("status" to STATUS_PERMISSION_PENDING))
                }
            } else {
                postResult(onResult, mapOf("status" to STATUS_PERMISSION_DENIED))
            }
            return
        }

        val submitted = submitSafe {
            val started = startRecordingInternal()
            val status = if (started) STATUS_STARTED else STATUS_ERROR
            postResult(onResult, mapOf("status" to status))
        }
        if (!submitted) {
            postResult(onResult, mapOf("status" to STATUS_ERROR))
        }
    }

    fun stopRecordingAsync(cancel: Boolean, onResult: (Map<String, Any>?) -> Unit) {
        if (released) {
            postResult(onResult, null)
            return
        }
        val submitted = submitSafe {
            val result = stopRecordingInternal(cancel)
            postResult(onResult, result)
        }
        if (!submitted) {
            postResult(onResult, null)
        }
    }

    /**
     * Stops any active recording first, then decodes [audioB64] into an ephemeral
     * cache file and starts playback with transient audio focus.
     */
    fun playAudioAsync(audioB64: String, onResult: (Boolean) -> Unit) {
        if (released) {
            postResult(onResult, false)
            return
        }
        val submitted = submitSafe {
            val ok = playAudioInternal(audioB64)
            postResult(onResult, ok)
        }
        if (!submitted) {
            postResult(onResult, false)
        }
    }

    fun stopAudioAsync(onResult: (Boolean) -> Unit) {
        if (released) {
            postResult(onResult, true)
            return
        }
        val submitted = submitSafe {
            synchronized(lock) {
                stopAudioLocked()
            }
            postResult(onResult, true)
        }
        if (!submitted) {
            postResult(onResult, true)
        }
    }

    /**
     * Compresses an arbitrary encoded image (JPEG/PNG/WebP/HEIC) into a standard
     * EXIF-oriented JPEG <= [maxBytes] on a background I/O thread, recycling all
     * intermediate Bitmaps promptly and delivering the result on the main thread.
     */
    fun compressImageAsync(
        rawBytes: ByteArray,
        maxDimension: Int = DEFAULT_IMAGE_MAX_DIMENSION,
        quality: Int = DEFAULT_IMAGE_QUALITY,
        maxBytes: Int = DEFAULT_IMAGE_MAX_BYTES,
        onResult: (ByteArray?) -> Unit
    ) {
        if (released || rawBytes.isEmpty()) {
            postResult(onResult, null)
            return
        }
        val submitted = submitIoSafe {
            val compressed = compressImageInternal(
                rawBytes = rawBytes,
                maxDimension = maxDimension,
                quality = quality,
                maxBytes = maxBytes
            )
            postResult(onResult, compressed)
        }
        if (!submitted) {
            postResult(onResult, null)
        }
    }

    /**
     * Resets the requested flag once RECORD_AUDIO is granted so Android 11+
     * one-time ("Only this time") grants can re-prompt cleanly after expiry.
     */
    fun onRecordAudioPermissionGranted() {
        resetRecordAudioRequestedFlag()
    }

    /**
     * Safely cancels an in-progress recording when Activity enters onStop(),
     * preventing microphone leaks when the user backgrounds the app mid-hold.
     */
    fun cancelActiveRecordingIfNeeded() {
        if (released) return
        submitSafe {
            synchronized(lock) {
                if (isRecording || mediaRecorder != null) {
                    releaseRecorderLocked(deleteFile = true)
                    abandonAudioFocusIfIdleLocked()
                }
            }
        }
    }

    /**
     * Releases all active recorder/player resources, deletes temp files,
     * abandons audio focus, and shuts down the background executor.
     */
    fun release() {
        released = true
        synchronized(listenerLock) {
            eventListener = null
        }
        try {
            executor.execute {
                synchronized(lock) {
                    releaseRecorderLocked(deleteFile = true)
                    stopAudioLocked()
                    abandonAudioFocusLocked()
                }
            }
        } catch (_: RejectedExecutionException) {
            synchronized(lock) {
                releaseRecorderLocked(deleteFile = true)
                stopAudioLocked()
                abandonAudioFocusLocked()
            }
        } finally {
            executor.shutdown()
            ioExecutor.shutdown()
        }
    }

    private fun startRecordingInternal(): Boolean {
        synchronized(lock) {
            if (released || !hasRecordAudioPermission()) {
                return false
            }

            // Ensure no active playback or stale recorder collides with the mic.
            stopAudioLocked()
            releaseRecorderLocked(deleteFile = true)

            requestAudioFocusLocked(forRecording = true)

            val outputFile = recordFile
            deleteFileQuietly(outputFile)

            val recorder = createMediaRecorder()
            return try {
                recorder.setAudioSource(MediaRecorder.AudioSource.MIC)
                recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                recorder.setAudioSamplingRate(SAMPLE_RATE_HZ)
                recorder.setAudioChannels(CHANNEL_COUNT_MONO)
                recorder.setAudioEncodingBitRate(BIT_RATE_BPS)
                recorder.setMaxDuration(MAX_DURATION_MS)
                // Reserve ~8KB headroom for MP4 moov trailer so finalized bytes stay <= MAX_AUDIO_BYTES.
                recorder.setMaxFileSize(MAX_RECORDER_FILE_BYTES.toLong())
                recorder.setOutputFile(outputFile.absolutePath)
                recorder.setOnInfoListener { mr, what, _ ->
                    if (what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_DURATION_REACHED ||
                        what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_FILESIZE_REACHED
                    ) {
                        val shouldEmit = synchronized(lock) {
                            if (released || mediaRecorder !== mr || !isRecording) {
                                return@synchronized false
                            }
                            recorderAutoStopped = true
                            if (recordingEndedElapsedMs == 0L) {
                                recordingEndedElapsedMs = SystemClock.elapsedRealtime()
                            }
                            true
                        }
                        if (shouldEmit) {
                            val msg = if (what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_DURATION_REACHED) {
                                "Max recording duration reached"
                            } else {
                                "Max recording file size reached"
                            }
                            emitMediaEvent("recording_max_reached", msg)
                        }
                    }
                }
                recorder.prepare()
                recorder.start()

                mediaRecorder = recorder
                recordingStartElapsedMs = SystemClock.elapsedRealtime()
                recordingEndedElapsedMs = 0L
                recorderAutoStopped = false
                isRecording = true
                true
            } catch (_: Exception) {
                try {
                    recorder.reset()
                } catch (_: Exception) {
                }
                try {
                    recorder.release()
                } catch (_: Exception) {
                }
                mediaRecorder = null
                isRecording = false
                recordingStartElapsedMs = 0L
                recordingEndedElapsedMs = 0L
                recorderAutoStopped = false
                deleteFileQuietly(outputFile)
                abandonAudioFocusIfIdleLocked()
                false
            }
        }
    }

    private fun stopRecordingInternal(cancel: Boolean): Map<String, Any>? {
        synchronized(lock) {
            val outputFile = recordFile
            val recorder = mediaRecorder
            val wasRecording = isRecording
            val startMs = recordingStartElapsedMs
            val endedMs = recordingEndedElapsedMs
            val autoStopped = recorderAutoStopped

            mediaRecorder = null
            isRecording = false
            recordingStartElapsedMs = 0L
            recordingEndedElapsedMs = 0L
            recorderAutoStopped = false

            if (!wasRecording && recorder == null) {
                deleteFileQuietly(outputFile)
                abandonAudioFocusIfIdleLocked()
                return null
            }

            var stopFailed = false
            try {
                if (recorder != null) {
                    try {
                        recorder.setOnInfoListener(null)
                    } catch (_: Exception) {
                    }
                    if (!autoStopped) {
                        try {
                            recorder.stop()
                        } catch (_: RuntimeException) {
                            // Happens if stopped immediately before any audio frames were captured.
                            stopFailed = true
                        }
                    }
                    try {
                        recorder.reset()
                    } catch (_: Exception) {
                    }
                    try {
                        recorder.release()
                    } catch (_: Exception) {
                    }
                }

                if (cancel || stopFailed) {
                    return null
                }

                if (!outputFile.exists()) {
                    return null
                }

                val fileLength = outputFile.length()
                if (fileLength <= 0L || fileLength > MAX_AUDIO_BYTES.toLong()) {
                    return null
                }

                val bytes = outputFile.readBytes()
                if (bytes.isEmpty() || bytes.size > MAX_AUDIO_BYTES) {
                    return null
                }

                val finishMs = if (endedMs > 0L) endedMs else SystemClock.elapsedRealtime()
                val elapsedMs = (finishMs - startMs).coerceAtLeast(0L)
                val durationSec = (elapsedMs / 1000.0).roundToInt().coerceIn(1, MAX_DURATION_SEC)
                val audioB64 = Base64.encodeToString(bytes, Base64.NO_WRAP)

                return mapOf(
                    "audio_b64" to audioB64,
                    "duration_sec" to durationSec
                )
            } catch (_: Exception) {
                return null
            } finally {
                deleteFileQuietly(outputFile)
                abandonAudioFocusIfIdleLocked()
            }
        }
    }

    private fun playAudioInternal(audioB64: String): Boolean {
        synchronized(lock) {
            if (released) return false

            // Safely stop any active recording & prior playback before starting playback.
            releaseRecorderLocked(deleteFile = true)
            stopAudioLocked()

            val trimmed = audioB64.trim()
            if (trimmed.isEmpty()) {
                return false
            }

            val bytes = try {
                Base64.decode(trimmed, Base64.DEFAULT)
            } catch (_: IllegalArgumentException) {
                return false
            }

            if (bytes.isEmpty() || bytes.size > MAX_PLAYBACK_BYTES) {
                return false
            }

            val targetFile = playFile
            deleteFileQuietly(targetFile)

            requestAudioFocusLocked(forRecording = false)

            val player = MediaPlayer()
            return try {
                FileOutputStream(targetFile).use { fos ->
                    fos.write(bytes)
                    fos.flush()
                }

                player.setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                player.setDataSource(targetFile.absolutePath)
                player.setOnCompletionListener { mp ->
                    submitSafe {
                        val matched = synchronized(lock) {
                            if (mediaPlayer === mp) {
                                stopAudioLocked()
                                true
                            } else {
                                false
                            }
                        }
                        if (matched) {
                            emitMediaEvent("playback_completed", "Playback completed")
                        }
                    }
                }
                player.setOnErrorListener { mp, what, extra ->
                    submitSafe {
                        val matched = synchronized(lock) {
                            if (mediaPlayer === mp) {
                                stopAudioLocked()
                                true
                            } else {
                                false
                            }
                        }
                        if (matched) {
                            emitMediaEvent("playback_error", "MediaPlayer error ($what, $extra)")
                        }
                    }
                    true
                }
                player.prepare()
                player.start()
                mediaPlayer = player
                true
            } catch (_: Exception) {
                try {
                    player.reset()
                } catch (_: Exception) {
                }
                try {
                    player.release()
                } catch (_: Exception) {
                }
                mediaPlayer = null
                deleteFileQuietly(targetFile)
                abandonAudioFocusIfIdleLocked()
                emitMediaEvent("playback_error", "Failed to start audio playback")
                false
            }
        }
    }

    private fun requestAudioFocusLocked(forRecording: Boolean) {
        val am = audioManager ?: return
        abandonAudioFocusLocked()
        try {
            val gainType = if (forRecording) {
                AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE
            } else {
                AudioManager.AUDIOFOCUS_GAIN_TRANSIENT
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val attrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
                val req = AudioFocusRequest.Builder(gainType)
                    .setAudioAttributes(attrs)
                    .setOnAudioFocusChangeListener(focusChangeListener)
                    .setAcceptsDelayedFocusGain(false)
                    .build()
                activeFocusRequest = req
                val res = am.requestAudioFocus(req)
                hasAudioFocus = (res == AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
            } else {
                @Suppress("DEPRECATION")
                val res = am.requestAudioFocus(
                    focusChangeListener,
                    AudioManager.STREAM_MUSIC,
                    gainType
                )
                hasAudioFocus = (res == AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
            }
        } catch (_: Exception) {
            hasAudioFocus = false
        }
    }

    private fun abandonAudioFocusIfIdleLocked() {
        if (mediaRecorder == null && mediaPlayer == null) {
            abandonAudioFocusLocked()
        }
    }

    private fun abandonAudioFocusLocked() {
        val am = audioManager
        val req = activeFocusRequest
        activeFocusRequest = null
        val hadFocus = hasAudioFocus
        hasAudioFocus = false
        if (am != null && (hadFocus || req != null)) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    if (req != null) {
                        am.abandonAudioFocusRequest(req)
                    }
                } else {
                    @Suppress("DEPRECATION")
                    am.abandonAudioFocus(focusChangeListener)
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun hasRecordAudioPermission(): Boolean {
        val granted = ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            resetRecordAudioRequestedFlag()
        }
        return granted
    }

    private fun resetRecordAudioRequestedFlag() {
        try {
            val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            if (prefs.getBoolean(KEY_RECORD_AUDIO_REQUESTED, false)) {
                prefs.edit().putBoolean(KEY_RECORD_AUDIO_REQUESTED, false).apply()
            }
        } catch (_: Exception) {
        }
    }

    private fun compressImageInternal(
        rawBytes: ByteArray,
        maxDimension: Int,
        quality: Int,
        maxBytes: Int
    ): ByteArray? {
        val targetMaxDim = maxDimension.coerceIn(128, 4096)
        val initialQuality = quality.coerceIn(35, 95)
        val targetMaxBytes = maxBytes.coerceAtLeast(8 * 1024)

        var working: Bitmap? = null
        try {
            val boundsOptions = BitmapFactory.Options().apply {
                inJustDecodeBounds = true
            }
            BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, boundsOptions)
            val srcWidth = boundsOptions.outWidth
            val srcHeight = boundsOptions.outHeight
            if (srcWidth <= 0 || srcHeight <= 0) {
                return null
            }

            var sampleSize = 1
            val maxSrc = maxOf(srcWidth, srcHeight)
            while ((maxSrc / (sampleSize * 2)) >= targetMaxDim) {
                sampleSize *= 2
            }

            var decoded: Bitmap? = null
            var decodeAttempt = 0
            while (decoded == null && decodeAttempt < 3) {
                val decodeOpts = BitmapFactory.Options().apply {
                    inSampleSize = sampleSize
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                }
                try {
                    decoded = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, decodeOpts)
                } catch (_: OutOfMemoryError) {
                    sampleSize *= 2
                    decodeAttempt++
                    continue
                }
                break
            }
            var activeBitmap: Bitmap = decoded ?: return null
            working = activeBitmap

            val exifOrientation = readExifOrientation(rawBytes)
            val transformed = applyExifAndDownscale(activeBitmap, exifOrientation, targetMaxDim)
            if (transformed !== activeBitmap) {
                recycleQuietly(activeBitmap)
                activeBitmap = transformed
                working = activeBitmap
            }

            if (activeBitmap.hasAlpha()) {
                val opaque = compositeOnWhite(activeBitmap)
                if (opaque !== activeBitmap) {
                    recycleQuietly(activeBitmap)
                    activeBitmap = opaque
                    working = activeBitmap
                }
            }

            val qualitySteps = buildList {
                add(initialQuality)
                for (q in intArrayOf(68, 56, 44, 35)) {
                    if (q < initialQuality) add(q)
                }
            }

            val dimensionSteps = buildList {
                add(targetMaxDim)
                for (dim in intArrayOf(960, 720, 540)) {
                    if (dim < targetMaxDim) add(dim)
                }
                val lastDim = lastOrNull() ?: targetMaxDim
                for (dim in intArrayOf(384, 256)) {
                    if (dim < lastDim) add(dim)
                }
            }

            val baos = ByteArrayOutputStream(minOf(targetMaxBytes, 64 * 1024))
            for ((index, dim) in dimensionSteps.withIndex()) {
                val currentMaxSide = maxOf(activeBitmap.width, activeBitmap.height)
                if (index > 0 && currentMaxSide <= dim) {
                    continue
                }
                if (currentMaxSide > dim) {
                    val scale = dim.toFloat() / currentMaxSide.toFloat()
                    val newW = (activeBitmap.width * scale).roundToInt().coerceAtLeast(1)
                    val newH = (activeBitmap.height * scale).roundToInt().coerceAtLeast(1)
                    val scaled = Bitmap.createScaledBitmap(activeBitmap, newW, newH, true)
                    if (scaled !== activeBitmap) {
                        recycleQuietly(activeBitmap)
                        activeBitmap = scaled
                        working = activeBitmap
                    }
                }

                for (q in qualitySteps) {
                    baos.reset()
                    val ok = activeBitmap.compress(Bitmap.CompressFormat.JPEG, q, baos)
                    if (ok && baos.size() > 0 && baos.size() <= targetMaxBytes) {
                        return baos.toByteArray()
                    }
                }
            }
            return null
        } catch (_: OutOfMemoryError) {
            return null
        } catch (_: Exception) {
            return null
        } finally {
            recycleQuietly(working)
        }
    }

    private fun readExifOrientation(rawBytes: ByteArray): Int {
        return try {
            ByteArrayInputStream(rawBytes).use { input ->
                ExifInterface(input).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL
                )
            }
        } catch (_: Exception) {
            ExifInterface.ORIENTATION_NORMAL
        }
    }

    private fun applyExifAndDownscale(
        source: Bitmap,
        orientation: Int,
        maxDimension: Int
    ): Bitmap {
        val matrix = Matrix()
        var needsTransform = false
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> {
                matrix.postRotate(90f)
                needsTransform = true
            }
            ExifInterface.ORIENTATION_ROTATE_180 -> {
                matrix.postRotate(180f)
                needsTransform = true
            }
            ExifInterface.ORIENTATION_ROTATE_270 -> {
                matrix.postRotate(270f)
                needsTransform = true
            }
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> {
                matrix.postScale(-1f, 1f)
                needsTransform = true
            }
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> {
                matrix.postScale(1f, -1f)
                needsTransform = true
            }
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.postScale(-1f, 1f)
                needsTransform = true
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.postScale(-1f, 1f)
                needsTransform = true
            }
        }

        val maxSide = maxOf(source.width, source.height)
        if (maxSide > maxDimension) {
            val scale = maxDimension.toFloat() / maxSide.toFloat()
            matrix.postScale(scale, scale)
            needsTransform = true
        }

        if (!needsTransform) {
            return source
        }
        return Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true)
    }

    private fun compositeOnWhite(source: Bitmap): Bitmap {
        val target = Bitmap.createBitmap(source.width, source.height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(target)
        canvas.drawColor(Color.WHITE)
        canvas.drawBitmap(source, 0f, 0f, null)
        return target
    }

    private fun recycleQuietly(bitmap: Bitmap?) {
        try {
            if (bitmap != null && !bitmap.isRecycled) {
                bitmap.recycle()
            }
        } catch (_: Exception) {
        }
    }

    private fun createMediaRecorder(): MediaRecorder {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            MediaRecorder(appContext)
        } else {
            @Suppress("DEPRECATION")
            MediaRecorder()
        }
    }

    private fun releaseRecorderLocked(deleteFile: Boolean) {
        val recorder = mediaRecorder
        mediaRecorder = null
        isRecording = false
        recordingStartElapsedMs = 0L
        recordingEndedElapsedMs = 0L
        recorderAutoStopped = false

        if (recorder != null) {
            try {
                recorder.setOnInfoListener(null)
            } catch (_: Exception) {
            }
            try {
                recorder.stop()
            } catch (_: Exception) {
            }
            try {
                recorder.reset()
            } catch (_: Exception) {
            }
            try {
                recorder.release()
            } catch (_: Exception) {
            }
        }
        if (deleteFile) {
            deleteFileQuietly(recordFile)
        }
    }

    private fun stopAudioLocked() {
        val player = mediaPlayer
        mediaPlayer = null
        if (player != null) {
            try {
                if (player.isPlaying) {
                    player.stop()
                }
            } catch (_: Exception) {
            }
            try {
                player.reset()
            } catch (_: Exception) {
            }
            try {
                player.release()
            } catch (_: Exception) {
            }
        }
        deleteFileQuietly(playFile)
        abandonAudioFocusIfIdleLocked()
    }

    private fun deleteFileQuietly(file: File) {
        try {
            if (file.exists()) {
                file.delete()
            }
        } catch (_: Exception) {
        }
    }

    private fun submitSafe(block: () -> Unit): Boolean {
        if (released || executor.isShutdown) return false
        return try {
            executor.execute(block)
            true
        } catch (_: RejectedExecutionException) {
            false
        }
    }

    private fun submitIoSafe(block: () -> Unit): Boolean {
        if (released || ioExecutor.isShutdown) return false
        return try {
            ioExecutor.execute(block)
            true
        } catch (_: RejectedExecutionException) {
            false
        }
    }

    private fun <T> postResult(callback: (T) -> Unit, value: T) {
        mainHandler.post {
            callback(value)
        }
    }

    private fun emitMediaEvent(type: String, message: String) {
        val payload: Map<String, Any> = mapOf(
            "type" to type,
            "message" to message
        )
        mainHandler.post {
            val target = synchronized(listenerLock) { eventListener }
            target?.invoke(payload)
        }
    }

    companion object {
        const val REQUEST_CODE_RECORD_AUDIO = 9003
        private const val PREFS_NAME = "lvleme_voice_media_prefs"
        private const val KEY_RECORD_AUDIO_REQUESTED = "record_audio_requested"
        private const val RECORD_FILE_NAME = "lv_voice_rec.m4a"
        private const val PLAY_FILE_NAME = "lv_voice_play.m4a"
        private const val SAMPLE_RATE_HZ = 16000
        private const val CHANNEL_COUNT_MONO = 1
        private const val BIT_RATE_BPS = 24000
        private const val MAX_DURATION_SEC = 30
        private const val MAX_DURATION_MS = MAX_DURATION_SEC * 1000
        private const val MAX_RECORDER_FILE_BYTES = 142 * 1024
        private const val MAX_AUDIO_BYTES = 150 * 1024
        private const val MAX_PLAYBACK_BYTES = 256 * 1024

        const val DEFAULT_IMAGE_MAX_DIMENSION = 1280
        const val DEFAULT_IMAGE_QUALITY = 78
        const val DEFAULT_IMAGE_MAX_BYTES = 158720

        const val STATUS_STARTED = "started"
        const val STATUS_PERMISSION_PENDING = "permission_pending"
        const val STATUS_PERMISSION_DENIED = "permission_denied"
        const val STATUS_ERROR = "error"
    }
}

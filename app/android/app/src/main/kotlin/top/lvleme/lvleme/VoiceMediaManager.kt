package top.lvleme.lvleme

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Base64
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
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
                recorder.setOnInfoListener { _, what, _ ->
                    if (what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_DURATION_REACHED ||
                        what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_FILESIZE_REACHED
                    ) {
                        synchronized(lock) {
                            recorderAutoStopped = true
                            if (recordingEndedElapsedMs == 0L) {
                                recordingEndedElapsedMs = SystemClock.elapsedRealtime()
                            }
                        }
                        val msg = if (what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_DURATION_REACHED) {
                            "Max recording duration reached"
                        } else {
                            "Max recording file size reached"
                        }
                        emitMediaEvent("recording_max_reached", msg)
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
        return ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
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

        const val STATUS_STARTED = "started"
        const val STATUS_PERMISSION_PENDING = "permission_pending"
        const val STATUS_PERMISSION_DENIED = "permission_denied"
        const val STATUS_ERROR = "error"
    }
}

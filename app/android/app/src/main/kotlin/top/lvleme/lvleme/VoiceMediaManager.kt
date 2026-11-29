package top.lvleme.lvleme

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import android.os.SystemClock
import android.util.Base64
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import java.io.File
import java.io.FileOutputStream
import kotlin.math.roundToInt

/**
 * Dependency-free Android voice recorder and playback manager (API 24+) wired to
 * `MethodChannel("top.lvleme/media")`.
 *
 * Records low-bitrate AAC/M4A (16kHz mono, 24kbps, max 30s) into an ephemeral
 * app-cache file (`lv_voice_rec.m4a`), Base64-encodes the bytes (rejecting
 * payloads > 150KB), and immediately deletes the temporary file so no plaintext
 * voice clips remain on disk. Playback similarly uses an ephemeral cache file
 * (`lv_voice_play.m4a`) deleted on completion, stop, or error.
 */
class VoiceMediaManager(private val activity: Activity) {

    private val lock = Any()

    private var mediaRecorder: MediaRecorder? = null
    private var mediaPlayer: MediaPlayer? = null

    private var isRecording: Boolean = false
    private var recordingStartElapsedMs: Long = 0L
    private var recordingEndedElapsedMs: Long = 0L
    private var recorderAutoStopped: Boolean = false

    private val recordFile: File
        get() = File(activity.cacheDir, RECORD_FILE_NAME)

    private val playFile: File
        get() = File(activity.cacheDir, PLAY_FILE_NAME)

    init {
        // Purge any orphaned temp files from a prior abnormal termination.
        deleteFileQuietly(recordFile)
        deleteFileQuietly(playFile)
    }

    /**
     * Checks/requests [Manifest.permission.RECORD_AUDIO] and begins recording
     * 16kHz mono 24kbps AAC/M4A (max 30s) to `cacheDir/lv_voice_rec.m4a`.
     *
     * Returns `true` if recording started, or `false` if runtime permission is
     * still required or recorder initialization failed.
     */
    fun startRecording(): Boolean {
        synchronized(lock) {
            if (!hasRecordAudioPermission()) {
                ActivityCompat.requestPermissions(
                    activity,
                    arrayOf(Manifest.permission.RECORD_AUDIO),
                    REQUEST_CODE_RECORD_AUDIO
                )
                return false
            }

            // Ensure no active playback or stale recorder collides with the mic.
            stopAudioLocked()
            releaseRecorderLocked(deleteFile = true)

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
                recorder.setMaxFileSize(MAX_AUDIO_BYTES.toLong())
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
                false
            }
        }
    }

    /**
     * Stops and releases [MediaRecorder].
     *
     * When [cancel] is `true`, deletes the temp file and returns `null`.
     * Otherwise computes duration in seconds (clamped 1..30), reads the bytes
     * (rejecting > 150KB), Base64-encodes to `audio_b64`, deletes the temp file
     * immediately, and returns `mapOf("audio_b64" to b64, "duration_sec" to sec)`.
     */
    fun stopRecording(cancel: Boolean): Map<String, Any>? {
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
            }
        }
    }

    /**
     * Decodes [audioB64] into `cacheDir/lv_voice_play.m4a` and plays it via
     * [MediaPlayer], cleanly stopping any prior playback and deleting the temp
     * file automatically on completion, error, or [stopAudio].
     */
    fun playAudio(audioB64: String): Boolean {
        synchronized(lock) {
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
                player.setOnCompletionListener {
                    synchronized(lock) {
                        stopAudioLocked()
                    }
                }
                player.setOnErrorListener { _, _, _ ->
                    synchronized(lock) {
                        stopAudioLocked()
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
                false
            }
        }
    }

    /**
     * Stops and releases [MediaPlayer] and deletes `cacheDir/lv_voice_play.m4a`.
     */
    fun stopAudio(): Boolean {
        synchronized(lock) {
            stopAudioLocked()
            return true
        }
    }

    /**
     * Releases all active recorder/player resources and deletes any temp files.
     */
    fun release() {
        synchronized(lock) {
            releaseRecorderLocked(deleteFile = true)
            stopAudioLocked()
        }
    }

    private fun hasRecordAudioPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun createMediaRecorder(): MediaRecorder {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            MediaRecorder(activity)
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
    }

    private fun deleteFileQuietly(file: File) {
        try {
            if (file.exists()) {
                file.delete()
            }
        } catch (_: Exception) {
        }
    }

    companion object {
        private const val REQUEST_CODE_RECORD_AUDIO = 9003
        private const val RECORD_FILE_NAME = "lv_voice_rec.m4a"
        private const val PLAY_FILE_NAME = "lv_voice_play.m4a"
        private const val SAMPLE_RATE_HZ = 16000
        private const val CHANNEL_COUNT_MONO = 1
        private const val BIT_RATE_BPS = 24000
        private const val MAX_DURATION_SEC = 30
        private const val MAX_DURATION_MS = MAX_DURATION_SEC * 1000
        private const val MAX_AUDIO_BYTES = 150 * 1024
        private const val MAX_PLAYBACK_BYTES = 256 * 1024
    }
}

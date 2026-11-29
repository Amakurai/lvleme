import AVFoundation
import Foundation

/// Dependency-free iOS voice recorder and playback manager (AVFoundation)
/// wired to `MethodChannel("top.lvleme/media")`.
///
/// Records low-bitrate MPEG4AAC (16kHz mono, 24kbps, max 30s) to an ephemeral
/// temporary file (`lv_voice_rec.m4a`), Base64-encodes the bytes (rejecting
/// payloads > 150KB), and immediately removes the temporary file so no
/// plaintext voice clips remain on disk. Playback similarly uses an ephemeral
/// temporary file (`lv_voice_play.m4a`) deleted on completion, stop, or error.
final class VoiceMediaManager: NSObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {

  private var audioRecorder: AVAudioRecorder?
  private var audioPlayer: AVAudioPlayer?
  private var recordingStartedAt: Date?
  private var recordingFinishedAt: Date?
  private var isRecordingActive: Bool = false

  private var recordFileURL: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(Self.recordFileName)
  }

  private var playFileURL: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(Self.playFileName)
  }

  override init() {
    super.init()
    removeFileQuietly(recordFileURL)
    removeFileQuietly(playFileURL)
  }

  deinit {
    cleanupRecorder(deleteFile: true)
    _ = stopAudio()
  }

  /// Checks/requests microphone permission and starts recording 16kHz mono
  /// 24kbps MPEG4AAC (max 30s) to `tmp/lv_voice_rec.m4a`.
  func startRecording() -> Bool {
    let session = AVAudioSession.sharedInstance()
    switch session.recordPermission {
    case .undetermined:
      session.requestRecordPermission { _ in }
      return false
    case .denied:
      return false
    case .granted:
      break
    @unknown default:
      return false
    }

    _ = stopAudio()
    cleanupRecorder(deleteFile: true)
    removeFileQuietly(recordFileURL)

    do {
      try session.setCategory(
        .playAndRecord,
        mode: .default,
        options: [.defaultToSpeaker, .allowBluetooth]
      )
      try session.setActive(true)

      let settings: [String: Any] = [
        AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
        AVSampleRateKey: Self.sampleRateHz,
        AVNumberOfChannelsKey: Self.channelCountMono,
        AVEncoderBitRateKey: Self.bitRateBps,
        AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
      ]

      let recorder = try AVAudioRecorder(url: recordFileURL, settings: settings)
      recorder.delegate = self
      guard recorder.prepareToRecord(), recorder.record(forDuration: Self.maxDurationSec) else {
        cleanupRecorder(deleteFile: true)
        return false
      }

      audioRecorder = recorder
      recordingStartedAt = Date()
      recordingFinishedAt = nil
      isRecordingActive = true
      return true
    } catch {
      cleanupRecorder(deleteFile: true)
      return false
    }
  }

  /// Stops and releases `AVAudioRecorder`.
  ///
  /// When `cancel` is `true`, deletes the temporary file and returns `nil`.
  /// Otherwise computes duration (clamped 1..30s), validates size <= 150KB,
  /// Base64-encodes to `audio_b64`, deletes the temporary file immediately,
  /// and returns `["audio_b64": b64, "duration_sec": sec]`.
  func stopRecording(cancel: Bool) -> [String: Any]? {
    let fileURL = recordFileURL
    guard isRecordingActive || audioRecorder != nil else {
      removeFileQuietly(fileURL)
      return nil
    }

    let recorder = audioRecorder
    let startedAt = recordingStartedAt
    let finishedAt = recordingFinishedAt

    defer {
      audioRecorder = nil
      recordingStartedAt = nil
      recordingFinishedAt = nil
      isRecordingActive = false
      removeFileQuietly(fileURL)
      deactivateSessionIfIdle()
    }

    var recorderElapsed: TimeInterval = 0
    if let activeRecorder = recorder {
      if activeRecorder.isRecording {
        recorderElapsed = activeRecorder.currentTime
        activeRecorder.stop()
      }
    }

    if cancel {
      return nil
    }

    guard let data = try? Data(contentsOf: fileURL),
          !data.isEmpty,
          data.count <= Self.maxAudioBytes else {
      return nil
    }

    let wallElapsed: TimeInterval
    if let start = startedAt {
      wallElapsed = (finishedAt ?? Date()).timeIntervalSince(start)
    } else {
      wallElapsed = 0
    }
    let effectiveElapsed = recorderElapsed > 0 ? recorderElapsed : wallElapsed
    let durationSec = min(Self.maxDurationInt, max(1, Int(effectiveElapsed.rounded())))
    let audioB64 = data.base64EncodedString()

    return [
      "audio_b64": audioB64,
      "duration_sec": durationSec
    ]
  }

  /// Decodes `audioB64` into `tmp/lv_voice_play.m4a` and plays via
  /// `AVAudioPlayer`, deleting the temp file on completion, error, or stop.
  func playAudio(audioB64: String) -> Bool {
    _ = stopAudio()

    let trimmed = audioB64.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          let data = Data(base64Encoded: trimmed, options: .ignoreUnknownCharacters),
          !data.isEmpty,
          data.count <= Self.maxPlaybackBytes else {
      return false
    }

    let targetURL = playFileURL
    removeFileQuietly(targetURL)

    do {
      try data.write(to: targetURL, options: .atomic)
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .default)
      try session.setActive(true)

      let player = try AVAudioPlayer(contentsOf: targetURL)
      player.delegate = self
      guard player.prepareToPlay(), player.play() else {
        removeFileQuietly(targetURL)
        deactivateSessionIfIdle()
        return false
      }

      audioPlayer = player
      return true
    } catch {
      audioPlayer = nil
      removeFileQuietly(targetURL)
      deactivateSessionIfIdle()
      return false
    }
  }

  /// Stops and releases `AVAudioPlayer` and deletes `tmp/lv_voice_play.m4a`.
  @discardableResult
  func stopAudio() -> Bool {
    if let player = audioPlayer {
      if player.isPlaying {
        player.stop()
      }
      player.delegate = nil
      audioPlayer = nil
    }
    removeFileQuietly(playFileURL)
    deactivateSessionIfIdle()
    return true
  }

  // MARK: - AVAudioRecorderDelegate

  func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
    if recordingFinishedAt == nil {
      recordingFinishedAt = Date()
    }
  }

  // MARK: - AVAudioPlayerDelegate

  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    _ = stopAudio()
  }

  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    _ = stopAudio()
  }

  // MARK: - Helpers

  private func cleanupRecorder(deleteFile: Bool) {
    if let recorder = audioRecorder {
      if recorder.isRecording {
        recorder.stop()
      }
      recorder.delegate = nil
      audioRecorder = nil
    }
    recordingStartedAt = nil
    recordingFinishedAt = nil
    isRecordingActive = false
    if deleteFile {
      removeFileQuietly(recordFileURL)
    }
  }

  private func deactivateSessionIfIdle() {
    if !isRecordingActive && audioPlayer == nil {
      try? AVAudioSession.sharedInstance().setActive(
        false,
        options: .notifyOthersOnDeactivation
      )
    }
  }

  private func removeFileQuietly(_ url: URL) {
    if FileManager.default.fileExists(atPath: url.path) {
      try? FileManager.default.removeItem(at: url)
    }
  }

  private static let recordFileName = "lv_voice_rec.m4a"
  private static let playFileName = "lv_voice_play.m4a"
  private static let sampleRateHz: Double = 16000.0
  private static let channelCountMono: Int = 1
  private static let bitRateBps: Int = 24000
  private static let maxDurationInt: Int = 30
  private static let maxDurationSec: TimeInterval = 30.0
  private static let maxAudioBytes: Int = 150 * 1024
  private static let maxPlaybackBytes: Int = 256 * 1024
}

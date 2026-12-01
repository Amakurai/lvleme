import AVFoundation
import Flutter
import Foundation

/// Dependency-free iOS voice recorder and playback manager (AVFoundation)
/// wired to `MethodChannel("top.lvleme/media")` and
/// `EventChannel("top.lvleme/media_events")`.
///
/// Records low-bitrate MPEG4AAC (16kHz mono, 24kbps, max 30s) to an ephemeral
/// temporary file protected with `.completeFileProtection`, Base64-encodes the
/// bytes on a dedicated serial background I/O queue (rejecting payloads > 150KB),
/// and immediately removes the temporary file so no plaintext voice clips remain
/// on disk. Playback decodes and writes on the same background I/O queue with
/// `.completeFileProtection` and removes the temp file on completion, stop,
/// interruption, or error.
final class VoiceMediaManager: NSObject,
  AVAudioRecorderDelegate,
  AVAudioPlayerDelegate,
  FlutterStreamHandler
{

  private enum MicPermissionState {
    case undetermined
    case denied
    case granted
  }

  private let ioQueue = DispatchQueue(label: "top.lvleme.voice.media.io", qos: .userInitiated)

  private var audioRecorder: AVAudioRecorder?
  private var audioPlayer: AVAudioPlayer?
  private var currentRecordFileURL: URL?
  private var currentPlayFileURL: URL?
  private var recordingStartedAt: Date?
  private var recordingFinishedAt: Date?
  private var recordingSucceeded: Bool = true
  private var isRecordingActive: Bool = false
  private var isStoppingManually: Bool = false
  private var playbackGeneration: UInt64 = 0

  private var eventSink: FlutterEventSink?

  override init() {
    super.init()
    cleanupStaleTempFilesAsync()
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleAudioSessionInterruption(_:)),
      name: AVAudioSession.interruptionNotification,
      object: AVAudioSession.sharedInstance()
    )
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
    if let recorder = audioRecorder {
      if recorder.isRecording {
        recorder.stop()
      }
      recorder.delegate = nil
    }
    if let player = audioPlayer {
      if player.isPlaying {
        player.stop()
      }
      player.delegate = nil
    }
    if let recURL = currentRecordFileURL {
      Self.removeFileQuietly(recURL)
    }
    if let playURL = currentPlayFileURL {
      Self.removeFileQuietly(playURL)
    }
  }

  // MARK: - Recording

  /// Legacy boolean wrapper preserved for backward compatibility.
  func startRecording() -> Bool {
    let statusMap = startRecordingWithStatus()
    return statusMap["status"] == "started"
  }

  /// Checks/requests microphone permission (using iOS 17+ `AVAudioApplication`
  /// when available) and starts recording 16kHz mono 24kbps MPEG4AAC (max 30s).
  ///
  /// Returns `["status": "started" | "permission_pending" | "permission_denied" | "error"]`.
  func startRecordingWithStatus() -> [String: String] {
    switch currentRecordPermission() {
    case .undetermined:
      requestRecordPermissionAsync { _ in }
      return ["status": "permission_pending"]
    case .denied:
      return ["status": "permission_denied"]
    case .granted:
      break
    }

    // Cancel any in-flight playback decode and release active audio resources.
    playbackGeneration &+= 1
    stopAudioInternal(deactivateSession: false)
    cleanupRecorder(deleteFile: true)

    let targetURL = makeTempFileURL(prefix: Self.recordFilePrefix)
    let session = AVAudioSession.sharedInstance()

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

      let recorder = try AVAudioRecorder(url: targetURL, settings: settings)
      recorder.delegate = self

      guard recorder.prepareToRecord() else {
        cleanupRecorder(deleteFile: true)
        removeFileAsync(targetURL)
        deactivateSessionIfIdle()
        return ["status": "error"]
      }

      try? FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.complete],
        ofItemAtPath: targetURL.path
      )

      guard recorder.record(forDuration: Self.maxDurationSec) else {
        cleanupRecorder(deleteFile: true)
        removeFileAsync(targetURL)
        deactivateSessionIfIdle()
        return ["status": "error"]
      }

      audioRecorder = recorder
      currentRecordFileURL = targetURL
      recordingStartedAt = Date()
      recordingFinishedAt = nil
      recordingSucceeded = true
      isRecordingActive = true
      isStoppingManually = false
      return ["status": "started"]
    } catch {
      cleanupRecorder(deleteFile: true)
      removeFileAsync(targetURL)
      deactivateSessionIfIdle()
      return ["status": "error"]
    }
  }

  /// Stops and releases `AVAudioRecorder`, performing file reading, Base64
  /// encoding, and temp-file cleanup on the background serial I/O queue.
  func stopRecording(cancel: Bool, completion: @escaping ([String: Any]?) -> Void) {
    runOnMain { [weak self] in
      guard let self = self else {
        completion(nil)
        return
      }
      guard self.isRecordingActive || self.audioRecorder != nil else {
        if let strayURL = self.currentRecordFileURL {
          self.currentRecordFileURL = nil
          self.removeFileAsync(strayURL)
        }
        self.deactivateSessionIfIdle()
        completion(nil)
        return
      }

      let recorder = self.audioRecorder
      let fileURL = self.currentRecordFileURL
      let startedAt = self.recordingStartedAt
      let finishedAt = self.recordingFinishedAt
      let previouslySucceeded = self.recordingSucceeded

      self.isStoppingManually = true
      var recorderElapsed: TimeInterval = 0
      if let activeRecorder = recorder {
        if activeRecorder.isRecording {
          recorderElapsed = activeRecorder.currentTime
          activeRecorder.stop()
        }
        activeRecorder.delegate = nil
      }

      self.audioRecorder = nil
      self.currentRecordFileURL = nil
      self.recordingStartedAt = nil
      self.recordingFinishedAt = nil
      self.isRecordingActive = false
      self.isStoppingManually = false
      self.recordingSucceeded = true
      self.deactivateSessionIfIdle()

      guard !cancel, previouslySucceeded, let targetURL = fileURL else {
        if let url = fileURL {
          self.removeFileAsync(url)
        }
        completion(nil)
        return
      }

      let stopTimestamp = finishedAt ?? Date()
      self.ioQueue.async {
        defer {
          Self.removeFileQuietly(targetURL)
        }

        guard let data = try? Data(contentsOf: targetURL),
              !data.isEmpty,
              data.count <= Self.maxAudioBytes else {
          DispatchQueue.main.async {
            completion(nil)
          }
          return
        }

        let wallElapsed: TimeInterval
        if let start = startedAt {
          wallElapsed = max(0, stopTimestamp.timeIntervalSince(start))
        } else {
          wallElapsed = 0
        }
        let effectiveElapsed = recorderElapsed > 0 ? recorderElapsed : wallElapsed
        let durationSec = min(Self.maxDurationInt, max(1, Int(effectiveElapsed.rounded())))
        let audioB64 = data.base64EncodedString()

        DispatchQueue.main.async {
          completion([
            "audio_b64": audioB64,
            "duration_sec": durationSec
          ])
        }
      }
    }
  }

  // MARK: - Playback

  /// Safely stops any active recording or playback, decodes `audioB64` to a
  /// `.completeFileProtection` ephemeral file on the background serial I/O
  /// queue, and starts playback via `AVAudioPlayer`.
  func playAudio(audioB64: String, completion: @escaping (Bool) -> Void) {
    runOnMain { [weak self] in
      guard let self = self else {
        completion(false)
        return
      }

      self.playbackGeneration &+= 1
      let generation = self.playbackGeneration

      // Always stop active recording first before switching session category to .playback
      // so isRecordingActive cannot deadlock subsequent session deactivation.
      if self.isRecordingActive || self.audioRecorder != nil {
        self.cleanupRecorder(deleteFile: true)
      }
      self.stopAudioInternal(deactivateSession: false)

      let trimmed = audioB64.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else {
        self.deactivateSessionIfIdle()
        completion(false)
        return
      }

      let targetURL = self.makeTempFileURL(prefix: Self.playFilePrefix)

      self.ioQueue.async { [weak self] in
        guard let data = Data(base64Encoded: trimmed, options: .ignoreUnknownCharacters),
              !data.isEmpty,
              data.count <= Self.maxPlaybackBytes else {
          DispatchQueue.main.async {
            guard let self = self else {
              completion(false)
              return
            }
            if self.playbackGeneration == generation {
              self.deactivateSessionIfIdle()
              self.emitMediaEvent(type: "playback_error", message: "语音数据无效或超出大小限制")
            }
            completion(false)
          }
          return
        }

        do {
          try data.write(to: targetURL, options: [.atomic, .completeFileProtection])
        } catch {
          Self.removeFileQuietly(targetURL)
          DispatchQueue.main.async {
            guard let self = self else {
              completion(false)
              return
            }
            if self.playbackGeneration == generation {
              self.deactivateSessionIfIdle()
              self.emitMediaEvent(type: "playback_error", message: "写入临时语音文件失败")
            }
            completion(false)
          }
          return
        }

        DispatchQueue.main.async {
          guard let self = self else {
            Self.removeFileQuietly(targetURL)
            completion(false)
            return
          }
          guard self.playbackGeneration == generation else {
            self.removeFileAsync(targetURL)
            completion(false)
            return
          }

          do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)

            let player = try AVAudioPlayer(contentsOf: targetURL)
            player.delegate = self
            guard player.prepareToPlay(), player.play() else {
              self.removeFileAsync(targetURL)
              self.deactivateSessionIfIdle()
              self.emitMediaEvent(type: "playback_error", message: "无法启动音频播放")
              completion(false)
              return
            }

            self.audioPlayer = player
            self.currentPlayFileURL = targetURL
            completion(true)
          } catch {
            self.audioPlayer = nil
            self.currentPlayFileURL = nil
            self.removeFileAsync(targetURL)
            self.deactivateSessionIfIdle()
            self.emitMediaEvent(type: "playback_error", message: error.localizedDescription)
            completion(false)
          }
        }
      }
    }
  }

  /// Stops and releases `AVAudioPlayer`, cancels any pending async decode, and
  /// deletes the ephemeral playback file.
  @discardableResult
  func stopAudio() -> Bool {
    playbackGeneration &+= 1
    stopAudioInternal(deactivateSession: true)
    return true
  }

  // MARK: - AVAudioRecorderDelegate

  func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
    runOnMain { [weak self] in
      guard let self = self, recorder === self.audioRecorder else { return }
      guard flag else {
        self.recordingSucceeded = false
        self.cleanupRecorder(deleteFile: true)
        self.deactivateSessionIfIdle()
        self.emitMediaEvent(type: "playback_error", message: "录音未能正常保存")
        return
      }

      self.recordingSucceeded = true
      if self.recordingFinishedAt == nil {
        self.recordingFinishedAt = Date()
      }
      if !self.isStoppingManually && self.isRecordingActive {
        // Recorder finished automatically (e.g., reached max 30s duration).
        self.isRecordingActive = false
        self.deactivateSessionIfIdle()
        self.emitMediaEvent(type: "recording_max_reached", message: "已达到最长录音时长")
      }
    }
  }

  func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
    runOnMain { [weak self] in
      guard let self = self, recorder === self.audioRecorder else { return }
      self.recordingSucceeded = false
      self.cleanupRecorder(deleteFile: true)
      self.deactivateSessionIfIdle()
      self.emitMediaEvent(
        type: "playback_error",
        message: error?.localizedDescription ?? "录音编码出错"
      )
    }
  }

  // MARK: - AVAudioPlayerDelegate

  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    runOnMain { [weak self] in
      guard let self = self, player === self.audioPlayer else { return }
      self.stopAudioInternal(deactivateSession: true)
      if flag {
        self.emitMediaEvent(type: "playback_completed", message: "")
      } else {
        self.emitMediaEvent(type: "playback_error", message: "音频播放未正常完成")
      }
    }
  }

  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    runOnMain { [weak self] in
      guard let self = self, player === self.audioPlayer else { return }
      self.stopAudioInternal(deactivateSession: true)
      self.emitMediaEvent(
        type: "playback_error",
        message: error?.localizedDescription ?? "音频解码失败"
      )
    }
  }

  // MARK: - Audio Session Interruption Handling

  @objc private func handleAudioSessionInterruption(_ notification: Notification) {
    guard let userInfo = notification.userInfo,
          let rawType = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
      return
    }

    runOnMain { [weak self] in
      guard let self = self else { return }
      switch type {
      case .began:
        self.playbackGeneration &+= 1
        if self.isRecordingActive || self.audioRecorder != nil {
          self.recordingSucceeded = false
          self.cleanupRecorder(deleteFile: true)
        }
        if self.audioPlayer != nil {
          self.stopAudioInternal(deactivateSession: false)
          self.emitMediaEvent(type: "playback_error", message: "音频播放被系统通话打断")
        }
      case .ended:
        self.deactivateSessionIfIdle()
      @unknown default:
        break
      }
    }
  }

  // MARK: - FlutterStreamHandler (`top.lvleme/media_events`)

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    self.eventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.eventSink = nil
    return nil
  }

  private func emitMediaEvent(type: String, message: String) {
    runOnMain { [weak self] in
      self?.eventSink?([
        "type": type,
        "message": message
      ])
    }
  }

  // MARK: - Permission Helpers (iOS 17+ & Legacy)

  private func currentRecordPermission() -> MicPermissionState {
    if #available(iOS 17.0, *) {
      switch AVAudioApplication.shared.recordPermission {
      case .undetermined:
        return .undetermined
      case .denied:
        return .denied
      case .granted:
        return .granted
      @unknown default:
        return .denied
      }
    } else {
      switch AVAudioSession.sharedInstance().recordPermission {
      case .undetermined:
        return .undetermined
      case .denied:
        return .denied
      case .granted:
        return .granted
      @unknown default:
        return .denied
      }
    }
  }

  private func requestRecordPermissionAsync(_ completion: @escaping (Bool) -> Void) {
    if #available(iOS 17.0, *) {
      AVAudioApplication.requestRecordPermission { granted in
        DispatchQueue.main.async {
          completion(granted)
        }
      }
    } else {
      AVAudioSession.sharedInstance().requestRecordPermission { granted in
        DispatchQueue.main.async {
          completion(granted)
        }
      }
    }
  }

  // MARK: - Cleanup & File Helpers

  private func stopAudioInternal(deactivateSession: Bool) {
    if let player = audioPlayer {
      if player.isPlaying {
        player.stop()
      }
      player.delegate = nil
      audioPlayer = nil
    }
    if let playURL = currentPlayFileURL {
      currentPlayFileURL = nil
      removeFileAsync(playURL)
    }
    if deactivateSession {
      deactivateSessionIfIdle()
    }
  }

  private func cleanupRecorder(deleteFile: Bool) {
    if let recorder = audioRecorder {
      if recorder.isRecording {
        recorder.stop()
      }
      recorder.delegate = nil
      audioRecorder = nil
    }
    let recURL = currentRecordFileURL
    currentRecordFileURL = nil
    recordingStartedAt = nil
    recordingFinishedAt = nil
    isRecordingActive = false
    isStoppingManually = false
    if deleteFile, let url = recURL {
      removeFileAsync(url)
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

  private func makeTempFileURL(prefix: String) -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("\(prefix)\(UUID().uuidString).m4a")
  }

  private func removeFileAsync(_ url: URL) {
    ioQueue.async {
      Self.removeFileQuietly(url)
    }
  }

  private func cleanupStaleTempFilesAsync() {
    ioQueue.async {
      let tempDir = FileManager.default.temporaryDirectory
      guard let files = try? FileManager.default.contentsOfDirectory(
        at: tempDir,
        includingPropertiesForKeys: nil
      ) else {
        return
      }
      for url in files {
        let name = url.lastPathComponent
        if name.hasPrefix(Self.recordFilePrefix)
          || name.hasPrefix(Self.playFilePrefix)
          || name == Self.legacyRecordFileName
          || name == Self.legacyPlayFileName
        {
          Self.removeFileQuietly(url)
        }
      }
    }
  }

  private static func removeFileQuietly(_ url: URL) {
    if FileManager.default.fileExists(atPath: url.path) {
      try? FileManager.default.removeItem(at: url)
    }
  }

  private func runOnMain(_ block: @escaping () -> Void) {
    if Thread.isMainThread {
      block()
    } else {
      DispatchQueue.main.async(execute: block)
    }
  }

  private static let recordFilePrefix = "lv_voice_rec_"
  private static let playFilePrefix = "lv_voice_play_"
  private static let legacyRecordFileName = "lv_voice_rec.m4a"
  private static let legacyPlayFileName = "lv_voice_play.m4a"
  private static let sampleRateHz: Double = 16000.0
  private static let channelCountMono: Int = 1
  private static let bitRateBps: Int = 24000
  private static let maxDurationInt: Int = 30
  private static let maxDurationSec: TimeInterval = 30.0
  private static let maxAudioBytes: Int = 150 * 1024
  private static let maxPlaybackBytes: Int = 256 * 1024
}

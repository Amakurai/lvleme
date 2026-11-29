import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Encoded AAC/M4A voice clip returned by native recording (`top.lvleme/media`).
class VoiceRecordingResult {
  const VoiceRecordingResult({
    required this.audioB64,
    required this.durationSec,
  });

  /// Base64-encoded low-bitrate AAC/M4A audio bytes (<= 150KB raw).
  final String audioB64;

  /// Clamped clip duration in seconds (1..30).
  final int durationSec;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VoiceRecordingResult &&
        other.audioB64 == audioB64 &&
        other.durationSec == durationSec;
  }

  @override
  int get hashCode => Object.hash(audioB64, durationSec);

  @override
  String toString() =>
      'VoiceRecordingResult(durationSec: $durationSec, bytesB64Len: ${audioB64.length})';
}

/// Bridge to dependency-free Android Kotlin (`VoiceMediaManager.kt`) and
/// iOS Swift (`VoiceMediaManager.swift`) voice recording & playback via
/// `MethodChannel('top.lvleme/media')`.
class MediaBridge {
  MediaBridge({this.enablePlatformChannels = true});

  final bool enablePlatformChannels;

  static const MethodChannel _channel = MethodChannel('top.lvleme/media');
  static const int maxDurationSec = 30;
  static const int maxAudioBytes = 150 * 1024;

  /// Minimal valid ISO-BMFF M4A container header (32 bytes) used as a safe,
  /// non-empty payload in demo / headless / widget-test environments where the
  /// native `top.lvleme/media` plugin is unavailable.
  static const String _mockAudioB64 =
      'AAAAGGZ0eXBNNEEgAAAAAE00QSBpc29tAAAACGZyZWU=';

  DateTime? _recordingStartedAt;

  /// Starts recording low-bitrate AAC/M4A (16kHz mono, 24kbps, max 30s).
  ///
  /// Returns `true` immediately when [enablePlatformChannels] is `false` or
  /// when running without a native plugin (`MissingPluginException`).
  Future<bool> startRecording() async {
    _recordingStartedAt = DateTime.now();
    if (!enablePlatformChannels) {
      return true;
    }
    try {
      final started = await _channel.invokeMethod<bool>('startRecording');
      final ok = started ?? false;
      if (!ok) {
        _recordingStartedAt = null;
      }
      return ok;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      _recordingStartedAt = null;
      return false;
    }
  }

  /// Stops the active recording and returns the Base64-encoded AAC clip and
  /// duration in seconds (1..30), or `null` when [cancel] is `true` or no
  /// valid recording was produced.
  ///
  /// Gracefully handles `MissingPluginException` by returning a tiny valid
  /// mock payload in demo/headless mode when [cancel] is `false`.
  Future<VoiceRecordingResult?> stopRecording({bool cancel = false}) async {
    final fallbackSec = _consumeFallbackDurationSec();
    if (!enablePlatformChannels) {
      if (cancel) return null;
      return VoiceRecordingResult(
        audioB64: _mockAudioB64,
        durationSec: fallbackSec,
      );
    }
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'stopRecording',
        {'cancel': cancel},
      );
      if (cancel || raw == null) {
        return null;
      }
      final audioB64 = raw['audio_b64'] as String?;
      if (audioB64 == null || audioB64.isEmpty) {
        return null;
      }
      final durationSec =
          ((raw['duration_sec'] as num?)?.toInt() ?? fallbackSec)
              .clamp(1, maxDurationSec);
      return VoiceRecordingResult(
        audioB64: audioB64,
        durationSec: durationSec,
      );
    } on MissingPluginException {
      if (cancel) return null;
      return VoiceRecordingResult(
        audioB64: _mockAudioB64,
        durationSec: fallbackSec,
      );
    } on PlatformException {
      return null;
    }
  }

  /// Decodes and plays a Base64-encoded AAC/M4A voice message via the native
  /// player, stopping any active playback first and cleaning up the temp file
  /// automatically on completion or stop.
  Future<bool> playAudioBase64(String audioB64) async {
    if (audioB64.trim().isEmpty) {
      return false;
    }
    if (!enablePlatformChannels) {
      return true;
    }
    try {
      final ok = await _channel.invokeMethod<bool>(
        'playAudio',
        {'audio_b64': audioB64},
      );
      return ok ?? false;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return false;
    }
  }

  /// Stops active voice playback and cleans up the ephemeral temp file.
  Future<void> stopAudio() async {
    if (!enablePlatformChannels) {
      return;
    }
    try {
      await _channel.invokeMethod<bool>('stopAudio');
    } on MissingPluginException {
      // Demo / headless mode.
    } on PlatformException {
      // Ignore cleanup errors gracefully.
    }
  }

  int _consumeFallbackDurationSec() {
    final startedAt = _recordingStartedAt;
    _recordingStartedAt = null;
    if (startedAt == null) {
      return 2;
    }
    final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
    return (elapsedMs / 1000.0).round().clamp(1, maxDurationSec);
  }
}

final mediaBridgeProvider = Provider<MediaBridge>((ref) => MediaBridge());

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Detailed start outcome returned by [MediaBridge.startRecordingWithStatus].
enum VoiceRecordStartStatus {
  started,
  permissionPending,
  permissionDenied,
  error,
}

/// Native audio playback & recording lifecycle event type emitted over
/// `EventChannel('top.lvleme/media_events')`.
enum MediaPlaybackEventType {
  playbackCompleted,
  playbackError,
  recordingMaxReached,
}

/// Structured event pushed by native Android/iOS `VoiceMediaManager` via
/// `top.lvleme/media_events`.
class MediaPlaybackEvent {
  const MediaPlaybackEvent({
    required this.type,
    this.message,
  });

  final MediaPlaybackEventType type;
  final String? message;

  static MediaPlaybackEvent? fromMap(Map<dynamic, dynamic> map) {
    final rawType = map['type'] as String?;
    final type = switch (rawType) {
      'playback_completed' || 'playbackCompleted' =>
        MediaPlaybackEventType.playbackCompleted,
      'playback_error' || 'playbackError' =>
        MediaPlaybackEventType.playbackError,
      'recording_max_reached' || 'recordingMaxReached' =>
        MediaPlaybackEventType.recordingMaxReached,
      _ => null,
    };
    if (type == null) return null;
    final rawMessage = map['message'];
    final message =
        rawMessage is String && rawMessage.isNotEmpty ? rawMessage : null;
    return MediaPlaybackEvent(type: type, message: message);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MediaPlaybackEvent &&
        other.type == type &&
        other.message == message;
  }

  @override
  int get hashCode => Object.hash(type, message);

  @override
  String toString() => 'MediaPlaybackEvent(type: $type, message: $message)';
}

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
/// `MethodChannel('top.lvleme/media')` and `EventChannel('top.lvleme/media_events')`.
class MediaBridge {
  MediaBridge({this.enablePlatformChannels = true});

  final bool enablePlatformChannels;

  static const MethodChannel _channel = MethodChannel('top.lvleme/media');
  static const EventChannel _eventChannel =
      EventChannel('top.lvleme/media_events');
  static const int maxDurationSec = 30;
  static const int maxAudioBytes = 150 * 1024;

  /// Minimal valid ISO-BMFF M4A container header (32 bytes) used strictly in
  /// mock/test mode (`enablePlatformChannels == false`).
  static const String _mockAudioB64 =
      'AAAAGGZ0eXBNNEEgAAAAAE00QSBpc29tAAAACGZyZWU=';

  DateTime? _recordingStartedAt;
  Stream<MediaPlaybackEvent>? _cachedMediaEvents;
  final StreamController<MediaPlaybackEvent> _mockEventsCtrl =
      StreamController<MediaPlaybackEvent>.broadcast();

  /// Broadcast stream of native playback/recording lifecycle events from
  /// `EventChannel('top.lvleme/media_events')`.
  ///
  /// When [enablePlatformChannels] is `false`, returns an in-memory broadcast
  /// stream that unit/widget tests can drive via [emitMockEvent].
  Stream<MediaPlaybackEvent> get mediaEvents {
    if (!enablePlatformChannels) {
      return _mockEventsCtrl.stream;
    }
    _cachedMediaEvents ??= _eventChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) => MediaPlaybackEvent.fromMap(event as Map))
        .where((event) => event != null)
        .cast<MediaPlaybackEvent>()
        .handleError((_) {});
    return _cachedMediaEvents!;
  }

  /// Emits a synthetic [MediaPlaybackEvent] when running in mock/test mode
  /// (`enablePlatformChannels == false`).
  void emitMockEvent(MediaPlaybackEvent event) {
    if (!enablePlatformChannels && !_mockEventsCtrl.isClosed) {
      _mockEventsCtrl.add(event);
    }
  }

  /// Releases local mock stream resources.
  void dispose() {
    if (!_mockEventsCtrl.isClosed) {
      _mockEventsCtrl.close();
    }
  }

  /// Starts recording low-bitrate AAC/M4A (16kHz mono, 24kbps, max 30s) and
  /// returns a structured [VoiceRecordStartStatus] distinguishing active
  /// recording from pending/denied microphone permission or plugin errors.
  Future<VoiceRecordStartStatus> startRecordingWithStatus() async {
    _recordingStartedAt = DateTime.now();
    if (!enablePlatformChannels) {
      return VoiceRecordStartStatus.started;
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'startRecordingWithStatus',
      );
      final status = _parseStartStatus(raw);
      if (status != VoiceRecordStartStatus.started) {
        _recordingStartedAt = null;
      }
      return status;
    } on MissingPluginException {
      // Fallback for older native builds that only expose `startRecording`.
      try {
        final started = await _channel.invokeMethod<bool>('startRecording');
        if (started == true) {
          return VoiceRecordStartStatus.started;
        }
        _recordingStartedAt = null;
        return VoiceRecordStartStatus.error;
      } on MissingPluginException {
        _recordingStartedAt = null;
        return VoiceRecordStartStatus.error;
      } on PlatformException {
        _recordingStartedAt = null;
        return VoiceRecordStartStatus.error;
      }
    } on PlatformException {
      _recordingStartedAt = null;
      return VoiceRecordStartStatus.error;
    }
  }

  /// Starts recording low-bitrate AAC/M4A (16kHz mono, 24kbps, max 30s).
  ///
  /// Returns `true` immediately when [enablePlatformChannels] is `false`.
  /// On real platforms (`enablePlatformChannels == true`), returns `false` if
  /// the native plugin is missing or fails to start.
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
      _recordingStartedAt = null;
      return false;
    } on PlatformException {
      _recordingStartedAt = null;
      return false;
    }
  }

  /// Stops the active recording and returns the Base64-encoded AAC clip and
  /// duration in seconds (1..30), or `null` when [cancel] is `true`, no valid
  /// recording was produced, or the native plugin is unavailable.
  ///
  /// Only returns a synthetic mock payload when [enablePlatformChannels] is
  /// explicitly `false`.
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
      return null;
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
      return false;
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
      // Headless / unsupported platform.
    } on PlatformException {
      // Ignore cleanup errors gracefully.
    }
  }

  /// Compresses raw image bytes to a standard JPEG within [maxDimension] and
  /// [maxBytes] on a native background thread via `top.lvleme/media`.
  ///
  /// - In mock/test mode (`enablePlatformChannels == false`), returns [rawBytes]
  ///   as-is when already `<= maxBytes`, or truncates safely to [maxBytes].
  /// - On real devices, returns `null` if the native channel is unavailable
  ///   (`MissingPluginException`) or fails so callers can gracefully fall back
  ///   without uncaught exceptions.
  Future<Uint8List?> compressImageToJpeg(
    Uint8List rawBytes, {
    int maxDimension = 1280,
    int initialQuality = 78,
    int maxBytes = 155 * 1024,
  }) async {
    if (rawBytes.isEmpty || maxDimension <= 0 || maxBytes <= 0) {
      return null;
    }
    if (!enablePlatformChannels) {
      if (rawBytes.length <= maxBytes) {
        return rawBytes;
      }
      return Uint8List.sublistView(rawBytes, 0, maxBytes);
    }
    try {
      final compressed = await _channel.invokeMethod<Uint8List>(
        'compressImage',
        {
          'bytes': rawBytes,
          'max_dimension': maxDimension,
          'quality': initialQuality.clamp(1, 100),
          'max_bytes': maxBytes,
        },
      );
      if (compressed == null || compressed.isEmpty) {
        return null;
      }
      return compressed;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  VoiceRecordStartStatus _parseStartStatus(dynamic raw) {
    if (raw is bool) {
      return raw ? VoiceRecordStartStatus.started : VoiceRecordStartStatus.error;
    }
    final statusStr = raw is Map
        ? raw['status'] as String?
        : (raw is String ? raw : null);
    return switch (statusStr) {
      'started' => VoiceRecordStartStatus.started,
      'permission_pending' || 'permissionPending' =>
        VoiceRecordStartStatus.permissionPending,
      'permission_denied' || 'permissionDenied' =>
        VoiceRecordStartStatus.permissionDenied,
      _ => VoiceRecordStartStatus.error,
    };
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

final mediaBridgeProvider = Provider<MediaBridge>((ref) {
  final bridge = MediaBridge();
  ref.onDispose(bridge.dispose);
  return bridge;
});

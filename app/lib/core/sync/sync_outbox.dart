import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../crypto/e2ee_service.dart';

/// Classification of outbox upload failures to prevent permanent errors (e.g.
/// RLS denial or 4xx schema/size rejection) from head-of-line blocking later
/// valid encrypted messages.
enum SyncOutboxErrorKind {
  /// Transient network, timeout, auth refresh, or 5xx error — retry with
  /// exponential backoff up to [EncryptedSyncOutbox.maxAttempts].
  transient,

  /// Permanent rejection (RLS violation, 4xx constraint/payload error,
  /// dissolved couple, malformed data) — drop immediately from queue head.
  permanent,
}

/// Outcome returned by [EncryptedSyncOutbox.recordFailure].
enum SyncOutboxFailureAction {
  /// Entry remains queued with incremented attempts and exponential backoff.
  retryScheduled,

  /// Entry was removed immediately because the error is permanent.
  droppedPermanent,

  /// Entry was removed after exhausting [EncryptedSyncOutbox.maxAttempts].
  droppedMaxAttempts,

  /// Entry was already removed or replaced by a newer coalesced version.
  ignoredStale,
}

/// Classifies an upload exception into [SyncOutboxErrorKind.permanent] vs
/// [SyncOutboxErrorKind.transient].
SyncOutboxErrorKind classifySyncOutboxError(Object error) {
  if (error is FormatException || error is ArgumentError) {
    return SyncOutboxErrorKind.permanent;
  }

  if (error is PostgrestException) {
    final code = (error.code ?? '').trim().toUpperCase();
    final msg = error.message.toLowerCase();

    // Permanent PostgreSQL / PostgREST SQLSTATEs
    if (code == '42501' ||
        code == '42P01' ||
        code == 'P0001' ||
        code.startsWith('22') ||
        code.startsWith('23') ||
        code.startsWith('PGRST1') ||
        code.startsWith('PGRST2')) {
      return SyncOutboxErrorKind.permanent;
    }

    // Numeric HTTP status codes occasionally surfaced in PostgrestException.code
    final httpCode = int.tryParse(code);
    if (httpCode != null) {
      if (httpCode == 400 ||
          httpCode == 403 ||
          httpCode == 404 ||
          httpCode == 409 ||
          httpCode == 413 ||
          httpCode == 422) {
        return SyncOutboxErrorKind.permanent;
      }
      if (httpCode == 401 ||
          httpCode == 408 ||
          httpCode == 429 ||
          httpCode >= 500) {
        return SyncOutboxErrorKind.transient;
      }
    }

    if (msg.contains('row-level security') ||
        msg.contains('permission denied') ||
        msg.contains('violates check constraint') ||
        msg.contains('violates foreign key') ||
        msg.contains('not authorized') ||
        msg.contains('dissolved')) {
      return SyncOutboxErrorKind.permanent;
    }

    return SyncOutboxErrorKind.transient;
  }

  return SyncOutboxErrorKind.transient;
}

/// Pre-encrypted outbound relay record stored locally while offline or during
/// transient weak-network handoffs (subway, elevator, Wi-Fi <-> 5G switches).
///
/// Zero-trust guarantee: only the AES-256-GCM [EncryptedEnvelope] and routing
/// metadata are persisted on disk; plaintext chat text, GPS coordinates, and
/// phone usage details never sit in the offline retry queue.
class PendingEncryptedUpload {
  const PendingEncryptedUpload({
    required this.id,
    required this.coupleId,
    required this.wireCategory,
    required this.envelope,
    required this.queuedAt,
    this.isDailySnapshot = false,
    this.dayKey,
    this.timelineItemId,
    this.coalesceKey,
    this.attempts = 0,
    this.version = 1,
    this.nextRetryAt,
    this.lastError,
  });

  final String id;
  final String coupleId;

  /// Wire category accepted by `encrypted_live_state` / `encrypted_events`
  /// (or `'daily_snapshot'` when [isDailySnapshot] is true).
  final String wireCategory;
  final EncryptedEnvelope envelope;
  final DateTime queuedAt;
  final bool isDailySnapshot;
  final String? dayKey;

  /// Optional linked [TimelineItem.id] so the UI can show a subtle "待补传"
  /// badge and preserve the unsent bubble during cloud history refreshes.
  final String? timelineItemId;

  /// Optional coalescing key (e.g. `'location_live'`, `'profile_sync'`,
  /// `'snapshot:2026-11-30'`). When non-null, a newer enqueue replaces the
  /// previous pending entry with the same `(coupleId, coalesceKey)`.
  final String? coalesceKey;

  final int attempts;

  /// Monotonically increasing revision assigned by [EncryptedSyncOutbox.enqueue]
  /// so an in-flight upload completion never deletes a newer coalesced snapshot
  /// stored concurrently under the same [id].
  final int version;

  /// Earliest timestamp when this entry should be retried after transient failure.
  final DateTime? nextRetryAt;

  /// Diagnostic summary of the last upload failure (never contains plaintext).
  final String? lastError;

  PendingEncryptedUpload copyWith({
    String? id,
    String? coupleId,
    String? wireCategory,
    EncryptedEnvelope? envelope,
    DateTime? queuedAt,
    bool? isDailySnapshot,
    String? dayKey,
    String? timelineItemId,
    String? coalesceKey,
    int? attempts,
    int? version,
    DateTime? nextRetryAt,
    bool clearNextRetryAt = false,
    String? lastError,
    bool clearLastError = false,
  }) {
    return PendingEncryptedUpload(
      id: id ?? this.id,
      coupleId: coupleId ?? this.coupleId,
      wireCategory: wireCategory ?? this.wireCategory,
      envelope: envelope ?? this.envelope,
      queuedAt: queuedAt ?? this.queuedAt,
      isDailySnapshot: isDailySnapshot ?? this.isDailySnapshot,
      dayKey: dayKey ?? this.dayKey,
      timelineItemId: timelineItemId ?? this.timelineItemId,
      coalesceKey: coalesceKey ?? this.coalesceKey,
      attempts: attempts ?? this.attempts,
      version: version ?? this.version,
      nextRetryAt:
          clearNextRetryAt ? null : (nextRetryAt ?? this.nextRetryAt),
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'couple_id': coupleId,
        'wire_category': wireCategory,
        'envelope': envelope.toJson(),
        'queued_at': queuedAt.toIso8601String(),
        'is_daily_snapshot': isDailySnapshot,
        if (dayKey != null) 'day_key': dayKey,
        if (timelineItemId != null) 'timeline_item_id': timelineItemId,
        if (coalesceKey != null) 'coalesce_key': coalesceKey,
        'attempts': attempts,
        'version': version,
        if (nextRetryAt != null)
          'next_retry_at': nextRetryAt!.toIso8601String(),
        if (lastError != null) 'last_error': lastError,
      };

  factory PendingEncryptedUpload.fromJson(Map<String, dynamic> json) {
    final envRaw = json['envelope'];
    final envMap = envRaw is Map<String, dynamic>
        ? envRaw
        : Map<String, dynamic>.from(envRaw as Map);
    final rawNextRetry = json['next_retry_at'] as String?;
    return PendingEncryptedUpload(
      id: json['id'] as String,
      coupleId: json['couple_id'] as String? ?? '',
      wireCategory: json['wire_category'] as String? ?? 'chat',
      envelope: EncryptedEnvelope.fromJson(envMap),
      queuedAt: json['queued_at'] != null
          ? DateTime.parse(json['queued_at'] as String)
          : DateTime.now(),
      isDailySnapshot: json['is_daily_snapshot'] == true,
      dayKey: json['day_key'] as String?,
      timelineItemId: json['timeline_item_id'] as String?,
      coalesceKey: json['coalesce_key'] as String?,
      attempts: (json['attempts'] as num?)?.toInt() ?? 0,
      version: (json['version'] as num?)?.toInt() ?? 1,
      nextRetryAt:
          rawNextRetry != null ? DateTime.tryParse(rawNextRetry) : null,
      lastError: json['last_error'] as String?,
    );
  }
}

/// Manages deduplication, version-safe coalescing, expiry pruning, exponential
/// backoff, poison-pill eviction, and FIFO ordering of encrypted outbound
/// uploads waiting for network recovery.
class EncryptedSyncOutbox {
  EncryptedSyncOutbox({
    this.maxEntries = 80,
    this.maxAge = const Duration(days: 7),
    this.maxAttempts = 6,
    this.baseBackoff = const Duration(seconds: 5),
    this.maxBackoff = const Duration(minutes: 5),
  });

  final int maxEntries;
  final Duration maxAge;
  final int maxAttempts;
  final Duration baseBackoff;
  final Duration maxBackoff;
  final List<PendingEncryptedUpload> _items = [];
  int _versionSeq = 0;

  List<PendingEncryptedUpload> get allItems => List.unmodifiable(_items);

  void replaceAll(List<PendingEncryptedUpload> items, {DateTime? now}) {
    _items
      ..clear()
      ..addAll(items);
    for (final item in _items) {
      if (item.version > _versionSeq) {
        _versionSeq = item.version;
      }
    }
    pruneExpired(now: now);
  }

  /// Enqueues an encrypted upload with strict coalescing, deduplication, and
  /// monotonic [PendingEncryptedUpload.version] stamping:
  /// - Coalescable entries (`location_live`, `profile_sync`, `daily_snapshot`)
  ///   replace any older pending copy with the same `(coupleId, coalesceKey)`
  ///   and receive a strictly higher [version].
  /// - Ordered entries (`chat`, `auto_report`, `emergency`, etc.) deduplicate
  ///   by `id` or `timelineItemId` and remain strictly FIFO.
  PendingEncryptedUpload? enqueue(
    PendingEncryptedUpload item, {
    DateTime? now,
  }) {
    final reference = now ?? DateTime.now();
    pruneExpired(now: reference);
    if (item.queuedAt.isBefore(reference.subtract(maxAge))) {
      return null;
    }

    final stamped = item.copyWith(
      version: ++_versionSeq,
      attempts: 0,
      clearNextRetryAt: true,
      clearLastError: true,
    );

    if (stamped.coalesceKey != null && stamped.coalesceKey!.isNotEmpty) {
      final idx = _items.indexWhere(
        (e) =>
            e.coupleId == stamped.coupleId &&
            e.coalesceKey == stamped.coalesceKey,
      );
      if (idx != -1) {
        _items[idx] = stamped;
        return stamped;
      }
    }

    final existingIdx = _items.indexWhere(
      (e) =>
          e.id == stamped.id ||
          (stamped.timelineItemId != null &&
              e.timelineItemId == stamped.timelineItemId &&
              e.coupleId == stamped.coupleId),
    );
    if (existingIdx != -1) {
      _items[existingIdx] = stamped;
      return stamped;
    }

    _items.add(stamped);
    while (_items.length > maxEntries) {
      // Prefer evicting oldest coalescable telemetry before user chats/alerts.
      final coalescableIdx = _items.indexWhere((e) => e.coalesceKey != null);
      if (coalescableIdx != -1) {
        _items.removeAt(coalescableIdx);
      } else {
        _items.removeAt(0);
      }
    }
    return stamped;
  }

  List<PendingEncryptedUpload> pendingForCouple(String coupleId) {
    if (coupleId.isEmpty) return const [];
    return List.unmodifiable(
      _items.where((e) => e.coupleId == coupleId),
    );
  }

  /// Returns pending entries for [coupleId] whose backoff window has elapsed
  /// at [now] and are eligible to be uploaded immediately.
  List<PendingEncryptedUpload> readyForCouple(
    String coupleId, {
    DateTime? now,
  }) {
    if (coupleId.isEmpty) return const [];
    final reference = now ?? DateTime.now();
    return List.unmodifiable(
      _items.where(
        (e) =>
            e.coupleId == coupleId &&
            (e.nextRetryAt == null || !e.nextRetryAt!.isAfter(reference)),
      ),
    );
  }

  /// Returns the earliest scheduled retry timestamp among pending entries for
  /// [coupleId], or `null` when no entry is waiting on backoff.
  DateTime? nextRetryTimeForCouple(String coupleId) {
    if (coupleId.isEmpty) return null;
    DateTime? earliest;
    for (final entry in _items) {
      if (entry.coupleId != coupleId || entry.nextRetryAt == null) continue;
      if (earliest == null || entry.nextRetryAt!.isBefore(earliest)) {
        earliest = entry.nextRetryAt;
      }
    }
    return earliest;
  }

  Set<String> pendingTimelineIdsForCouple(String coupleId) {
    if (coupleId.isEmpty) return const {};
    return _items
        .where((e) => e.coupleId == coupleId && e.timelineItemId != null)
        .map((e) => e.timelineItemId!)
        .toSet();
  }

  bool removeById(String id) {
    final before = _items.length;
    _items.removeWhere((e) => e.id == id);
    return _items.length != before;
  }

  /// Removes the entry with [id] ONLY if its current [PendingEncryptedUpload.version]
  /// equals [version]. Protects against concurrent coalescing where a newer
  /// snapshot replaced the same [id] while the older version was in flight.
  bool removeIfVersionMatches(String id, int version) {
    final idx = _items.indexWhere((e) => e.id == id);
    if (idx == -1) return false;
    if (_items[idx].version != version) return false;
    _items.removeAt(idx);
    return true;
  }

  /// Computes deterministic capped exponential backoff delay for 1-based [attempt].
  Duration computeBackoffDelay(int attempt) {
    final shift = (attempt - 1).clamp(0, 10);
    final rawMs = baseBackoff.inMilliseconds * (1 << shift);
    final cappedMs =
        rawMs > maxBackoff.inMilliseconds ? maxBackoff.inMilliseconds : rawMs;
    return Duration(milliseconds: cappedMs);
  }

  /// Records a failed upload attempt and either schedules exponential backoff
  /// retry or drops the entry (immediately on [SyncOutboxErrorKind.permanent]
  /// or once [maxAttempts] is reached) so later messages are never blocked.
  SyncOutboxFailureAction recordFailure(
    String id, {
    required SyncOutboxErrorKind errorKind,
    int? expectedVersion,
    DateTime? now,
    String? errorMessage,
  }) {
    final idx = _items.indexWhere((e) => e.id == id);
    if (idx == -1) return SyncOutboxFailureAction.ignoredStale;

    final current = _items[idx];
    if (expectedVersion != null && current.version != expectedVersion) {
      return SyncOutboxFailureAction.ignoredStale;
    }

    if (errorKind == SyncOutboxErrorKind.permanent) {
      _items.removeAt(idx);
      return SyncOutboxFailureAction.droppedPermanent;
    }

    final nextAttempts = current.attempts + 1;
    if (nextAttempts >= maxAttempts) {
      _items.removeAt(idx);
      return SyncOutboxFailureAction.droppedMaxAttempts;
    }

    final reference = now ?? DateTime.now();
    final retryAt = reference.add(computeBackoffDelay(nextAttempts));
    _items[idx] = current.copyWith(
      attempts: nextAttempts,
      nextRetryAt: retryAt,
      lastError: errorMessage,
    );
    return SyncOutboxFailureAction.retryScheduled;
  }

  /// Backward-compatible wrapper around [recordFailure] defaulting to
  /// [SyncOutboxErrorKind.transient].
  SyncOutboxFailureAction incrementAttempt(
    String id, {
    SyncOutboxErrorKind errorKind = SyncOutboxErrorKind.transient,
    int? expectedVersion,
    DateTime? now,
    String? errorMessage,
  }) {
    return recordFailure(
      id,
      errorKind: errorKind,
      expectedVersion: expectedVersion,
      now: now,
      errorMessage: errorMessage,
    );
  }

  void clearCouple(String coupleId) {
    _items.removeWhere((e) => e.coupleId == coupleId);
  }

  void clearAll() {
    _items.clear();
  }

  void pruneExpired({DateTime? now}) {
    final cutoff = (now ?? DateTime.now()).subtract(maxAge);
    _items.removeWhere((e) => e.queuedAt.isBefore(cutoff));
  }
}

import '../crypto/e2ee_service.dart';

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
  });

  final String id;
  final String coupleId;

  /// Wire category accepted by `encrypted_events.category` (or `'daily_snapshot'`
  /// when [isDailySnapshot] is true).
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
      };

  factory PendingEncryptedUpload.fromJson(Map<String, dynamic> json) {
    final envRaw = json['envelope'];
    final envMap = envRaw is Map<String, dynamic>
        ? envRaw
        : Map<String, dynamic>.from(envRaw as Map);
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
    );
  }
}

/// Manages deduplication, coalescing, expiry pruning, and FIFO ordering of
/// encrypted outbound uploads waiting for network recovery.
class EncryptedSyncOutbox {
  EncryptedSyncOutbox({
    this.maxEntries = 80,
    this.maxAge = const Duration(days: 7),
  });

  final int maxEntries;
  final Duration maxAge;
  final List<PendingEncryptedUpload> _items = [];

  List<PendingEncryptedUpload> get allItems => List.unmodifiable(_items);

  void replaceAll(List<PendingEncryptedUpload> items, {DateTime? now}) {
    _items
      ..clear()
      ..addAll(items);
    pruneExpired(now: now);
  }

  /// Enqueues an encrypted upload with strict coalescing & deduplication:
  /// - Coalescable entries (`location_live`, `profile_sync`, `daily_snapshot`)
  ///   replace any older pending copy with the same `(coupleId, coalesceKey)`.
  /// - Ordered entries (`chat`, `auto_report`, `emergency`, etc.) deduplicate
  ///   by `id` or `timelineItemId` and remain strictly FIFO.
  void enqueue(PendingEncryptedUpload item, {DateTime? now}) {
    final reference = now ?? DateTime.now();
    pruneExpired(now: reference);
    if (item.queuedAt.isBefore(reference.subtract(maxAge))) {
      return;
    }

    if (item.coalesceKey != null && item.coalesceKey!.isNotEmpty) {
      final idx = _items.indexWhere(
        (e) => e.coupleId == item.coupleId && e.coalesceKey == item.coalesceKey,
      );
      if (idx != -1) {
        _items[idx] = item;
        return;
      }
    }

    final existingIdx = _items.indexWhere(
      (e) =>
          e.id == item.id ||
          (item.timelineItemId != null &&
              e.timelineItemId == item.timelineItemId &&
              e.coupleId == item.coupleId),
    );
    if (existingIdx != -1) {
      _items[existingIdx] = item;
      return;
    }

    _items.add(item);
    while (_items.length > maxEntries) {
      // Prefer evicting oldest coalescable telemetry before user chats/alerts.
      final coalescableIdx = _items.indexWhere((e) => e.coalesceKey != null);
      if (coalescableIdx != -1) {
        _items.removeAt(coalescableIdx);
      } else {
        _items.removeAt(0);
      }
    }
  }

  List<PendingEncryptedUpload> pendingForCouple(String coupleId) {
    if (coupleId.isEmpty) return const [];
    return List.unmodifiable(
      _items.where((e) => e.coupleId == coupleId),
    );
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

  void incrementAttempt(String id) {
    final idx = _items.indexWhere((e) => e.id == id);
    if (idx != -1) {
      _items[idx] = _items[idx].copyWith(attempts: _items[idx].attempts + 1);
    }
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

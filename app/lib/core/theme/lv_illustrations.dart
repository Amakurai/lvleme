import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'lv_theme.dart';

export '../models/lv_models.dart' show kMoodIds;

/// Metadata for the 6 unified illustrated couple mascot presets bundled under
/// `assets/avatars/`.
class LvAvatarPreset {
  const LvAvatarPreset({
    required this.key,
    required this.label,
    required this.assetPath,
    required this.backdropColor,
  });

  final String key;
  final String label;
  final String assetPath;
  final Color backdropColor;
}

/// Metadata for quick-poke illustrated sticker presets.
class LvStickerPreset {
  const LvStickerPreset({
    required this.id,
    required this.label,
    required this.defaultMessage,
    required this.tintColor,
  });

  final String id;
  final String label;
  final String defaultMessage;
  final Color tintColor;
}

/// Metadata for bespoke live couple mood badges (zero raw system emojis).
class LvMoodPreset {
  const LvMoodPreset({
    required this.id,
    required this.label,
    required this.tintColor,
  });

  final String id;
  final String label;
  final Color tintColor;
}

/// Central catalog for illustrated mascot avatars, live mood badges, and
/// quick-poke stickers.
class LvBrandCatalog {
  LvBrandCatalog._();

  static const String avatarsAssetFolder = 'assets/avatars/';

  static const List<LvAvatarPreset> avatars = [
    LvAvatarPreset(
      key: 'avatar_bear',
      label: '焦糖小熊',
      assetPath: 'assets/avatars/avatar_bear.png',
      backdropColor: Color(0xFFFFEEC9),
    ),
    LvAvatarPreset(
      key: 'avatar_cat',
      label: '牛油果猫',
      assetPath: 'assets/avatars/avatar_cat.png',
      backdropColor: Color(0xFFE7FCD0),
    ),
    LvAvatarPreset(
      key: 'avatar_bunny',
      label: '奶油兔兔',
      assetPath: 'assets/avatars/avatar_bunny.png',
      backdropColor: Color(0xFFFFE6E0),
    ),
    LvAvatarPreset(
      key: 'avatar_shiba',
      label: '柴犬旺财',
      assetPath: 'assets/avatars/avatar_shiba.png',
      backdropColor: Color(0xFFDFEEFF),
    ),
    LvAvatarPreset(
      key: 'avatar_frog',
      label: '抹茶蛙蛙',
      assetPath: 'assets/avatars/avatar_frog.png',
      backdropColor: Color(0xFFFAF3C8),
    ),
    LvAvatarPreset(
      key: 'avatar_fox',
      label: '橘子小狐',
      assetPath: 'assets/avatars/avatar_fox.png',
      backdropColor: Color(0xFFECE4FF),
    ),
  ];

  static const List<LvStickerPreset> stickers = [
    LvStickerPreset(
      id: 'miss_you',
      label: '想你啦',
      defaultMessage: '超级想你，你在干嘛呀？',
      tintColor: Color(0xFFFFEBE4),
    ),
    LvStickerPreset(
      id: 'drink_water',
      label: '记得喝水',
      defaultMessage: '提醒你喝口水休息一下！',
      tintColor: Color(0xFFE1F5FF),
    ),
    LvStickerPreset(
      id: 'good_night',
      label: '早点睡呀',
      defaultMessage: '晚安好梦，不许熬夜玩手机哦～',
      tintColor: Color(0xFFEDE8FF),
    ),
    LvStickerPreset(
      id: 'safe_home',
      label: '平安到家',
      defaultMessage: '到家记得报个平安，我一直在看你～',
      tintColor: Color(0xFFE8FDD0),
    ),
    LvStickerPreset(
      id: 'hug',
      label: '抱抱你',
      defaultMessage: '隔空送你一个大大的抱抱！',
      tintColor: Color(0xFFFFF1D6),
    ),
  ];

  static const List<LvMoodPreset> moods = [
    LvMoodPreset(
      id: 'happy',
      label: '开心',
      tintColor: Color(0xFFFFF5C8),
    ),
    LvMoodPreset(
      id: 'missing',
      label: '想你啦',
      tintColor: Color(0xFFFFEAE4),
    ),
    LvMoodPreset(
      id: 'working',
      label: '搬砖中',
      tintColor: Color(0xFFE4F1FF),
    ),
    LvMoodPreset(
      id: 'slacking',
      label: '摸鱼中',
      tintColor: Color(0xFFE5FCE2),
    ),
    LvMoodPreset(
      id: 'sleepy',
      label: '犯困中',
      tintColor: Color(0xFFEDE8FF),
    ),
    LvMoodPreset(
      id: 'eating',
      label: '干饭中',
      tintColor: Color(0xFFFFF0D6),
    ),
  ];

  /// Normalizes any avatar key, shorthand, or legacy symbol into one of the
  /// 6 bundled `avatar_*` keys so UI widgets never render raw OS emojis.
  static String normalizeAvatarKey(String? raw) {
    final v = (raw ?? '').trim().toLowerCase();
    switch (v) {
      case 'avatar_bear':
      case 'bear':
      case '🐻':
      case '🧸':
        return 'avatar_bear';
      case 'avatar_cat':
      case 'cat':
      case 'avocado':
      case '🥑':
      case '🐱':
      case '🐈':
        return 'avatar_cat';
      case 'avatar_bunny':
      case 'bunny':
      case 'rabbit':
      case '🐰':
        return 'avatar_bunny';
      case 'avatar_shiba':
      case 'shiba':
      case 'dog':
      case '🐶':
      case '🐕':
        return 'avatar_shiba';
      case 'avatar_frog':
      case 'frog':
      case '🐸':
        return 'avatar_frog';
      case 'avatar_fox':
      case 'fox':
      case '🦊':
        return 'avatar_fox';
      default:
        return 'avatar_bear';
    }
  }

  static LvAvatarPreset avatarPresetFor(String? avatarKey) {
    final normalized = normalizeAvatarKey(avatarKey);
    for (final item in avatars) {
      if (item.key == normalized) return item;
    }
    return avatars.first;
  }

  static String avatarAssetPath(String? avatarKey) =>
      avatarPresetFor(avatarKey).assetPath;

  static LvStickerPreset stickerPresetFor(String stickerId) {
    final normalized = stickerId.trim().toLowerCase();
    for (final item in stickers) {
      if (item.id == normalized) return item;
    }
    return stickers.first;
  }

  static String normalizeMoodId(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final item in moods) {
      if (item.id == normalized) return item.id;
    }
    return moods.first.id;
  }

  static LvMoodPreset moodPresetFor(String? id) {
    final normalized = normalizeMoodId(id);
    for (final item in moods) {
      if (item.id == normalized) return item;
    }
    return moods.first;
  }
}

class _LvDecodedCacheEntry {
  const _LvDecodedCacheEntry({
    required this.bytes,
    required this.sliceSignature,
  });

  final Uint8List bytes;
  final String sliceSignature;
}

/// Bounded in-memory LRU cache for Base64-decoded image bytes so `Image.memory`
/// always receives identical `Uint8List` references across widget rebuilds,
/// hitting Flutter's `ImageCache` cleanly with zero decode jank or stale frames.
///
/// Uses an O(1) lightweight content fingerprint (payload length + head/quarter/
/// middle/tail multi-slice + strided samples) paired with a fast-path reference
/// check, eliminating full-string `trim()` allocations and 200KB map-key hashes
/// on every widget build. Evicts least-recently-used entries under both a byte
/// budget ([maxBytes]) and an entry cap ([maxEntries]).
class LvDecodedImageCache {
  LvDecodedImageCache._();

  static const int maxBytes = 8 * 1024 * 1024;
  static const int maxEntries = 48;

  static final Map<String, _LvDecodedCacheEntry> _cache =
      <String, _LvDecodedCacheEntry>{};
  static int _currentBytes = 0;

  // Fast-path reference check for immediate consecutive decode/cacheKey calls
  // with the exact same String instance (e.g. during animations/rebuilds).
  static String? _lastRawRef;
  static String? _lastKey;
  static Uint8List? _lastBytes;

  /// Number of currently cached decoded image entries.
  static int get entryCount => _cache.length;

  /// Total decoded byte count currently held in the cache.
  static int get currentBytes => _currentBytes;

  static ({int start, int end}) _findPayloadBounds(String raw) {
    final total = raw.length;
    var start = 0;
    while (start < total && raw.codeUnitAt(start) <= 0x20) {
      start++;
    }
    var end = total;
    while (end > start && raw.codeUnitAt(end - 1) <= 0x20) {
      end--;
    }
    if (end <= start) {
      return (start: 0, end: 0);
    }

    // Strip optional `data:<mime>;base64,` URI prefix without allocating.
    if (end - start >= 5) {
      final c0 = raw.codeUnitAt(start) | 0x20;
      final c1 = raw.codeUnitAt(start + 1) | 0x20;
      final c2 = raw.codeUnitAt(start + 2) | 0x20;
      final c3 = raw.codeUnitAt(start + 3) | 0x20;
      final c4 = raw.codeUnitAt(start + 4);
      if (c0 == 0x64 && c1 == 0x61 && c2 == 0x74 && c3 == 0x61 && c4 == 0x3a) {
        final searchLimit = math.min(end, start + 128);
        for (var i = start + 5; i < searchLimit; i++) {
          if (raw.codeUnitAt(i) == 0x2c) {
            start = i + 1;
            while (start < end && raw.codeUnitAt(start) <= 0x20) {
              start++;
            }
            break;
          }
        }
      }
    }

    if (end <= start) {
      return (start: 0, end: 0);
    }
    return (start: start, end: end);
  }

  static ({String key, String sliceSignature}) _computeFingerprint(
    String raw,
    int start,
    int end,
  ) {
    final len = end - start;
    if (len <= 0) {
      return (key: '', sliceSignature: '');
    }

    final String sliceSignature;
    if (len <= 160) {
      sliceSignature = raw.substring(start, end);
    } else {
      final q1 = start + (len >> 2);
      final mid = start + ((len - 24) >> 1);
      final q3 = start + ((len * 3) >> 2) - 24;
      final buf = StringBuffer()
        ..write(raw.substring(start, start + 24))
        ..write(raw.substring(q1, q1 + 24))
        ..write(raw.substring(mid, mid + 24))
        ..write(raw.substring(q3, q3 + 24))
        ..write(raw.substring(end - 24, end));
      // Add 16 evenly strided samples across the entire payload so interior
      // mutations change the fingerprint while remaining strictly O(1).
      for (var i = 0; i < 16; i++) {
        final idx = start + ((i * (len - 1)) ~/ 15);
        buf.writeCharCode(raw.codeUnitAt(idx));
      }
      sliceSignature = buf.toString();
    }

    // Dual 32-bit hashes (FNV-1a + DJB2/Jenkins mix) over payload length and
    // sampled signature for compact, collision-resistant O(1) cache keys.
    var h1 = (0x811c9dc5 ^ len) & 0xffffffff;
    var h2 = (5381 + len * 31) & 0xffffffff;
    for (var i = 0; i < sliceSignature.length; i++) {
      final cu = sliceSignature.codeUnitAt(i);
      h1 ^= cu;
      h1 = (h1 * 0x01000193) & 0xffffffff;
      h2 = (((h2 << 5) + h2) ^ cu) & 0xffffffff;
    }
    // Final avalanche mix
    h2 ^= h2 >> 16;
    h2 = (h2 * 0x85ebca6b) & 0xffffffff;
    h2 ^= h2 >> 13;

    final key = '${len}_${h1.toRadixString(36)}_${h2.toRadixString(36)}';
    return (key: key, sliceSignature: sliceSignature);
  }

  static void _resetLastRef() {
    _lastRawRef = null;
    _lastKey = null;
    _lastBytes = null;
  }

  static Uint8List? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;

    // O(1) reference fast path for identical String instances across rebuilds.
    if (identical(raw, _lastRawRef) && _lastKey != null) {
      final cached = _cache.remove(_lastKey);
      if (cached != null && identical(cached.bytes, _lastBytes)) {
        _cache[_lastKey!] = cached;
        return cached.bytes;
      }
      _resetLastRef();
    }

    final bounds = _findPayloadBounds(raw);
    if (bounds.end <= bounds.start) return null;

    final fp = _computeFingerprint(raw, bounds.start, bounds.end);
    final existing = _cache.remove(fp.key);
    if (existing != null) {
      if (existing.sliceSignature == fp.sliceSignature) {
        _cache[fp.key] = existing;
        _lastRawRef = raw;
        _lastKey = fp.key;
        _lastBytes = existing.bytes;
        return existing.bytes;
      }
      // Hash collision fallback: remove stale entry bytes before decoding new.
      _currentBytes -= existing.bytes.lengthInBytes;
      if (fp.key == _lastKey) {
        _resetLastRef();
      }
    }

    try {
      final payload = (bounds.start == 0 && bounds.end == raw.length)
          ? raw
          : raw.substring(bounds.start, bounds.end);
      final bytes = base64Decode(payload);
      if (bytes.isEmpty) return null;

      final byteSize = bytes.lengthInBytes;
      if (byteSize <= maxBytes) {
        _cache[fp.key] = _LvDecodedCacheEntry(
          bytes: bytes,
          sliceSignature: fp.sliceSignature,
        );
        _currentBytes += byteSize;

        while (_cache.length > maxEntries || _currentBytes > maxBytes) {
          final oldestKey = _cache.keys.first;
          final removed = _cache.remove(oldestKey);
          if (removed != null) {
            _currentBytes -= removed.bytes.lengthInBytes;
          }
          if (oldestKey == _lastKey) {
            _resetLastRef();
          }
        }

        if (_cache.containsKey(fp.key)) {
          _lastRawRef = raw;
          _lastKey = fp.key;
          _lastBytes = bytes;
        }
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// Returns a compact, stable O(1) fingerprint key suitable for `Image.memory`
  /// widget keys without scanning or copying large Base64 strings.
  static String cacheKey(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    if (identical(raw, _lastRawRef) && _lastKey != null) {
      return _lastKey!;
    }
    final bounds = _findPayloadBounds(raw);
    if (bounds.end <= bounds.start) return '';
    return _computeFingerprint(raw, bounds.start, bounds.end).key;
  }

  /// Backward-compatible alias for [cacheKey].
  static String cacheSignature(String raw) => cacheKey(raw);

  static void clear() {
    _cache.clear();
    _currentBytes = 0;
    _resetLastRef();
  }
}

/// Renders either the user's real cropped photo (`MemoryImage` from Base64) or
/// a bundled illustrated mascot PNG from `assets/avatars/`, with a crisp custom
/// vector fallback (zero OS emojis!). Automatically adapts backdrop tone,
/// border ring, and shadow elevation to light/dark themes.
class LvAvatarView extends StatelessWidget {
  const LvAvatarView({
    super.key,
    this.imageBase64,
    this.avatarKey,
    this.size = 48,
    this.borderColor,
    this.borderWidth = 0,
    this.showShadow = false,
    this.badge,
  });

  final String? imageBase64;
  final String? avatarKey;
  final double size;
  final Color? borderColor;
  final double borderWidth;
  final bool showShadow;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDark;
    final preset = LvBrandCatalog.avatarPresetFor(avatarKey);
    final photoBytes = LvDecodedImageCache.decode(imageBase64);
    final innerSize = math.max(8.0, size - borderWidth * 2);

    final resolvedBackdrop = isDark
        ? Color.lerp(preset.backdropColor, LvColors.darkCardElevated, 0.70)!
        : preset.backdropColor;
    final resolvedBorderColor =
        borderColor ?? (isDark ? LvColors.darkCardElevated : Colors.white);

    Widget fallbackVector() {
      return CustomPaint(
        size: Size.square(innerSize),
        painter: _LvFallbackAvatarPainter(backdrop: resolvedBackdrop),
      );
    }

    final Widget visual = photoBytes != null
        ? Image.memory(
            photoBytes,
            key: ValueKey(
              'lv_avatar_photo_${LvDecodedImageCache.cacheSignature(imageBase64!)}',
            ),
            width: innerSize,
            height: innerSize,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => Image.asset(
              preset.assetPath,
              key: ValueKey('lv_avatar_fallback_${preset.key}'),
              width: innerSize,
              height: innerSize,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => fallbackVector(),
            ),
          )
        : Image.asset(
            preset.assetPath,
            key: ValueKey('lv_avatar_asset_${preset.key}'),
            width: innerSize,
            height: innerSize,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => fallbackVector(),
          );

    final avatarCircle = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: resolvedBackdrop,
        border: borderWidth > 0
            ? Border.all(
                color: resolvedBorderColor,
                width: borderWidth,
              )
            : null,
        boxShadow: showShadow
            ? [
                BoxShadow(
                  color: isDark
                      ? Colors.black.withValues(alpha: 0.36)
                      : LvColors.charcoal.withValues(alpha: 0.08),
                  blurRadius: isDark ? 8 : 6,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      foregroundDecoration: (isDark && borderWidth == 0)
          ? BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: LvColors.darkHairline, width: 0.8),
            )
          : null,
      child: ClipOval(child: visual),
    );

    if (badge == null) return avatarCircle;

    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          avatarCircle,
          Positioned(
            right: -2,
            bottom: -2,
            child: badge!,
          ),
        ],
      ),
    );
  }
}

/// Overlapping duo avatar pill showing both "我" and "Ta" avatars together so
/// changes to either user's avatar are immediately reflected on shared headers.
class LvCoupleAvatarStack extends StatelessWidget {
  const LvCoupleAvatarStack({
    super.key,
    required this.myAvatarKey,
    this.myAvatarImageB64,
    required this.partnerAvatarKey,
    this.partnerAvatarImageB64,
    this.avatarSize = 26,
    this.statusDotColor,
  });

  final String myAvatarKey;
  final String? myAvatarImageB64;
  final String partnerAvatarKey;
  final String? partnerAvatarImageB64;
  final double avatarSize;
  final Color? statusDotColor;

  @override
  Widget build(BuildContext context) {
    final overlap = avatarSize * 0.62;
    final ringColor = context.isDark ? LvColors.darkCard : Colors.white;
    return SizedBox(
      width: avatarSize + overlap,
      height: avatarSize,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            top: 0,
            child: LvAvatarView(
              imageBase64: myAvatarImageB64,
              avatarKey: myAvatarKey,
              size: avatarSize,
              borderColor: ringColor,
              borderWidth: 1.5,
            ),
          ),
          Positioned(
            left: overlap,
            top: 0,
            child: LvAvatarView(
              imageBase64: partnerAvatarImageB64,
              avatarKey: partnerAvatarKey,
              size: avatarSize,
              borderColor: LvColors.limePrimary,
              borderWidth: 1.5,
              badge: statusDotColor != null
                  ? Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        color: statusDotColor,
                        shape: BoxShape.circle,
                        border: Border.all(color: ringColor, width: 1.5),
                      ),
                    )
                  : null,
            ),
          ),
        ],
      ),
    );
  }
}

class _LvFallbackAvatarPainter extends CustomPainter {
  const _LvFallbackAvatarPainter({required this.backdrop});

  final Color backdrop;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = Offset(size.width / 2, size.height / 2);

    canvas.drawCircle(c, s / 2, Paint()..color = backdrop);

    // Minimal cute thick-ink smiling heart-sprout silhouette
    final stroke = Paint()
      ..color = LvColors.charcoal
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.055
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final fill = Paint()..color = Colors.white;
    final heart = _buildHeartPath(
      Offset(c.dx, c.dy + s * 0.06),
      s * 0.46,
    );
    canvas.drawPath(heart, fill);
    canvas.drawPath(heart, stroke);

    // Tiny green sprout leaf on crown
    final leaf = Path()
      ..moveTo(c.dx, c.dy - s * 0.16)
      ..cubicTo(
        c.dx + s * 0.04,
        c.dy - s * 0.34,
        c.dx + s * 0.20,
        c.dy - s * 0.36,
        c.dx + s * 0.24,
        c.dy - s * 0.22,
      )
      ..cubicTo(
        c.dx + s * 0.18,
        c.dy - s * 0.10,
        c.dx + s * 0.05,
        c.dy - s * 0.12,
        c.dx,
        c.dy - s * 0.16,
      );
    canvas.drawPath(leaf, Paint()..color = LvColors.limePrimary);
    canvas.drawPath(leaf, stroke..strokeWidth = s * 0.042);

    // Eyes & joyful smile
    final eyePaint = Paint()..color = LvColors.charcoal;
    canvas.drawCircle(
      Offset(c.dx - s * 0.09, c.dy + s * 0.01),
      s * 0.036,
      eyePaint,
    );
    canvas.drawCircle(
      Offset(c.dx + s * 0.09, c.dy + s * 0.01),
      s * 0.036,
      eyePaint,
    );
    final blush = Paint()..color = LvColors.coral.withValues(alpha: 0.65);
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(c.dx - s * 0.14, c.dy + s * 0.08),
        width: s * 0.09,
        height: s * 0.055,
      ),
      blush,
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(c.dx + s * 0.14, c.dy + s * 0.08),
        width: s * 0.09,
        height: s * 0.055,
      ),
      blush,
    );
    final smile = Path()
      ..moveTo(c.dx - s * 0.055, c.dy + s * 0.085)
      ..quadraticBezierTo(
        c.dx,
        c.dy + s * 0.15,
        c.dx + s * 0.055,
        c.dy + s * 0.085,
      );
    canvas.drawPath(
      smile,
      Paint()
        ..color = LvColors.charcoal
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.038
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _LvFallbackAvatarPainter oldDelegate) =>
      oldDelegate.backdrop != backdrop;
}

/// Cute hand-drawn thick-ink smiling twin hearts blowing a tiny coral spark.
class LvCoupleHeartsDoodle extends StatelessWidget {
  const LvCoupleHeartsDoodle({
    super.key,
    this.size = 64,
  });

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size * 0.84,
      child: CustomPaint(
        painter: const _LvCoupleHeartsPainter(),
      ),
    );
  }
}

class _LvCoupleHeartsPainter extends CustomPainter {
  const _LvCoupleHeartsPainter();

  void _drawSmilingHeart(
    Canvas canvas, {
    required Offset center,
    required double scale,
    required double angleRad,
    required Color fillColor,
    required bool winkRight,
  }) {
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(angleRad);

    final path = _buildHeartPath(Offset.zero, scale);
    canvas.drawPath(path, Paint()..color = fillColor);
    canvas.drawPath(
      path,
      Paint()
        ..color = LvColors.charcoal
        ..style = PaintingStyle.stroke
        ..strokeWidth = scale * 0.085
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );

    // Coral rosy cheek blushes
    final blush = Paint()..color = LvColors.coral.withValues(alpha: 0.72);
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(-scale * 0.25, scale * 0.04),
        width: scale * 0.16,
        height: scale * 0.095,
      ),
      blush,
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(scale * 0.25, scale * 0.04),
        width: scale * 0.16,
        height: scale * 0.095,
      ),
      blush,
    );

    // Left eye
    final ink = Paint()..color = LvColors.charcoal;
    canvas.drawCircle(
      Offset(-scale * 0.14, -scale * 0.08),
      scale * 0.056,
      ink,
    );
    canvas.drawCircle(
      Offset(-scale * 0.155, -scale * 0.098),
      scale * 0.02,
      Paint()..color = Colors.white,
    );

    // Right eye (wink or bright dot)
    if (winkRight) {
      final wink = Path()
        ..moveTo(scale * 0.08, -scale * 0.07)
        ..quadraticBezierTo(
          scale * 0.15,
          -scale * 0.15,
          scale * 0.22,
          -scale * 0.07,
        );
      canvas.drawPath(
        wink,
        Paint()
          ..color = LvColors.charcoal
          ..style = PaintingStyle.stroke
          ..strokeWidth = scale * 0.058
          ..strokeCap = StrokeCap.round,
      );
    } else {
      canvas.drawCircle(
        Offset(scale * 0.14, -scale * 0.08),
        scale * 0.056,
        ink,
      );
      canvas.drawCircle(
        Offset(scale * 0.125, -scale * 0.098),
        scale * 0.02,
        Paint()..color = Colors.white,
      );
    }

    // Joyful smile
    final smile = Path()
      ..moveTo(-scale * 0.075, scale * 0.03)
      ..quadraticBezierTo(0, scale * 0.135, scale * 0.075, scale * 0.03);
    canvas.drawPath(
      smile,
      Paint()
        ..color = LvColors.charcoal
        ..style = PaintingStyle.stroke
        ..strokeWidth = scale * 0.055
        ..strokeCap = StrokeCap.round,
    );

    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final heartScale = math.min(w * 0.48, h * 0.58);

    // Tiny warm coral 4-point spark blown playfully above the hearts
    _drawSparklePath(
      canvas,
      center: Offset(w * 0.50, h * 0.16),
      radius: w * 0.105,
      color: LvColors.coral,
    );
    // Tiny joyful puff dots
    canvas.drawCircle(
      Offset(w * 0.35, h * 0.20),
      w * 0.022,
      Paint()..color = LvColors.limeDeep.withValues(alpha: 0.7),
    );
    canvas.drawCircle(
      Offset(w * 0.65, h * 0.20),
      w * 0.022,
      Paint()..color = LvColors.coral.withValues(alpha: 0.7),
    );

    // Left lime-tinted heart
    _drawSmilingHeart(
      canvas,
      center: Offset(w * 0.31, h * 0.61),
      scale: heartScale,
      angleRad: -0.20,
      fillColor: LvColors.limePrimary,
      winkRight: false,
    );

    // Right crisp white heart snuggling over
    _drawSmilingHeart(
      canvas,
      center: Offset(w * 0.68, h * 0.61),
      scale: heartScale,
      angleRad: 0.20,
      fillColor: Colors.white,
      winkRight: true,
    );
  }

  @override
  bool shouldRepaint(covariant _LvCoupleHeartsPainter oldDelegate) => false;
}

/// Playful 4-point sparkle accent doodle.
class LvSparkleDoodle extends StatelessWidget {
  const LvSparkleDoodle({
    super.key,
    this.size = 20,
    this.color = LvColors.coral,
  });

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _LvSparklePainter(color: color),
      ),
    );
  }
}

class _LvSparklePainter extends CustomPainter {
  const _LvSparklePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    _drawSparklePath(
      canvas,
      center: Offset(s * 0.45, s * 0.52),
      radius: s * 0.42,
      color: color,
    );
    // Playful companion micro-sparkle dot
    canvas.drawCircle(
      Offset(s * 0.84, s * 0.22),
      s * 0.09,
      Paint()..color = color.withValues(alpha: 0.78),
    );
  }

  @override
  bool shouldRepaint(covariant _LvSparklePainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Expressive warm coral-orange ringing bell with acoustic sound waves for
/// Emergency alerts and urgent contact prompts.
class LvRingingBellIllustration extends StatelessWidget {
  const LvRingingBellIllustration({
    super.key,
    this.size = 64,
  });

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: const _LvRingingBellPainter(),
      ),
    );
  }
}

class _LvRingingBellPainter extends CustomPainter {
  const _LvRingingBellPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = Offset(size.width / 2, size.height / 2);

    final wavePaint = Paint()
      ..color = LvColors.charcoal
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.048
      ..strokeCap = StrokeCap.round;

    // Left acoustic waves
    canvas.drawArc(
      Rect.fromCenter(center: c, width: s * 0.76, height: s * 0.76),
      math.pi * 0.82,
      math.pi * 0.36,
      false,
      wavePaint,
    );
    canvas.drawArc(
      Rect.fromCenter(center: c, width: s * 0.94, height: s * 0.94),
      math.pi * 0.86,
      math.pi * 0.28,
      false,
      wavePaint..color = LvColors.coral,
    );

    // Right acoustic waves
    canvas.drawArc(
      Rect.fromCenter(center: c, width: s * 0.76, height: s * 0.76),
      -math.pi * 0.18,
      math.pi * 0.36,
      false,
      wavePaint..color = LvColors.charcoal,
    );
    canvas.drawArc(
      Rect.fromCenter(center: c, width: s * 0.94, height: s * 0.94),
      -math.pi * 0.14,
      math.pi * 0.28,
      false,
      wavePaint..color = LvColors.coral,
    );

    // Tilted coral ringing bell body
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(-0.18);

    final inkStroke = Paint()
      ..color = LvColors.charcoal
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.055
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;

    // Clapper ball at bottom
    canvas.drawCircle(
      Offset(0, s * 0.24),
      s * 0.085,
      Paint()..color = const Color(0xFFFFCA3A),
    );
    canvas.drawCircle(Offset(0, s * 0.24), s * 0.085, inkStroke);

    // Top ring handle
    canvas.drawCircle(
      Offset(0, -s * 0.26),
      s * 0.06,
      Paint()..color = LvColors.limePrimary,
    );
    canvas.drawCircle(Offset(0, -s * 0.26), s * 0.06, inkStroke);

    // Plump bell dome
    final bell = Path()
      ..moveTo(-s * 0.24, s * 0.16)
      ..cubicTo(
        -s * 0.20,
        s * 0.06,
        -s * 0.20,
        -s * 0.22,
        0,
        -s * 0.22,
      )
      ..cubicTo(
        s * 0.20,
        -s * 0.22,
        s * 0.20,
        s * 0.06,
        s * 0.24,
        s * 0.16,
      )
      ..quadraticBezierTo(s * 0.27, s * 0.22, s * 0.18, s * 0.22)
      ..lineTo(-s * 0.18, s * 0.22)
      ..quadraticBezierTo(-s * 0.27, s * 0.22, -s * 0.24, s * 0.16)
      ..close();

    canvas.drawPath(bell, Paint()..color = LvColors.coral);

    // Crisp cream specular highlight arc inside bell
    final highlight = Path()
      ..moveTo(-s * 0.12, -s * 0.08)
      ..quadraticBezierTo(-s * 0.11, -s * 0.15, -s * 0.03, -s * 0.16);
    canvas.drawPath(
      highlight,
      Paint()
        ..color = const Color(0xFFFFD8C4)
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.042
        ..strokeCap = StrokeCap.round,
    );

    canvas.drawPath(bell, inkStroke);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _LvRingingBellPainter oldDelegate) => false;
}

/// Custom-drawn place category icon badge for `home`, `company`, `school`,
/// `park`, `cafe`, and `custom` geofences / stay places.
class LvPlaceCategoryIcon extends StatelessWidget {
  const LvPlaceCategoryIcon({
    super.key,
    required this.category,
    this.size = 40,
  });

  final String category;
  final double size;

  @override
  Widget build(BuildContext context) {
    final normalized = category.trim().toLowerCase();
    final bg = switch (normalized) {
      'home' => const Color(0xFFFFEFE6),
      'company' => LvColors.limeTint,
      'school' => const Color(0xFFE4F0FF),
      'park' => const Color(0xFFE3FADB),
      'cafe' => const Color(0xFFFAF0DF),
      _ => const Color(0xFFEEE8FF),
    };

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(size * 0.30),
        border: Border.all(
          color: context.isDark
              ? LvColors.darkHairline
              : LvColors.charcoal.withValues(alpha: 0.09),
          width: 1,
        ),
      ),
      child: CustomPaint(
        painter: _LvPlaceCategoryPainter(category: normalized),
      ),
    );
  }
}

class _LvPlaceCategoryPainter extends CustomPainter {
  const _LvPlaceCategoryPainter({required this.category});

  final String category;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final ink = Paint()
      ..color = LvColors.charcoal
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.062
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (category) {
      case 'home':
        // Cozy cottage with coral roof & arched doorway
        final body = RRect.fromRectAndRadius(
          Rect.fromLTWH(s * 0.25, s * 0.44, s * 0.50, s * 0.34),
          Radius.circular(s * 0.06),
        );
        canvas.drawRRect(body, Paint()..color = Colors.white);
        canvas.drawRRect(body, ink);

        final roof = Path()
          ..moveTo(s * 0.17, s * 0.48)
          ..lineTo(s * 0.50, s * 0.21)
          ..lineTo(s * 0.83, s * 0.48)
          ..close();
        canvas.drawPath(roof, Paint()..color = LvColors.coral);
        canvas.drawPath(roof, ink);

        final door = RRect.fromRectAndCorners(
          Rect.fromLTWH(s * 0.42, s * 0.56, s * 0.16, s * 0.22),
          topLeft: Radius.circular(s * 0.08),
          topRight: Radius.circular(s * 0.08),
        );
        canvas.drawRRect(door, Paint()..color = LvColors.limePrimary);
        canvas.drawRRect(door, ink..strokeWidth = s * 0.048);
        break;

      case 'company':
        // Sleek twin geometric towers with lime windows
        final mainTower = RRect.fromRectAndRadius(
          Rect.fromLTWH(s * 0.23, s * 0.24, s * 0.34, s * 0.54),
          Radius.circular(s * 0.06),
        );
        final sideTower = RRect.fromRectAndRadius(
          Rect.fromLTWH(s * 0.55, s * 0.40, s * 0.22, s * 0.38),
          Radius.circular(s * 0.05),
        );
        canvas.drawRRect(sideTower, Paint()..color = LvColors.limePrimary);
        canvas.drawRRect(sideTower, ink);
        canvas.drawRRect(mainTower, Paint()..color = Colors.white);
        canvas.drawRRect(mainTower, ink);

        final winPaint = Paint()..color = LvColors.charcoal;
        for (final row in [0.34, 0.48, 0.62]) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(s * 0.31, s * row, s * 0.07, s * 0.07),
              Radius.circular(s * 0.015),
            ),
            winPaint,
          );
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(s * 0.43, s * row, s * 0.07, s * 0.07),
              Radius.circular(s * 0.015),
            ),
            winPaint,
          );
        }
        break;

      case 'school':
        // Playful mortarboard graduation cap with warm gold tassel
        final board = Path()
          ..moveTo(s * 0.50, s * 0.24)
          ..lineTo(s * 0.82, s * 0.41)
          ..lineTo(s * 0.50, s * 0.58)
          ..lineTo(s * 0.18, s * 0.41)
          ..close();
        final base = Path()
          ..moveTo(s * 0.31, s * 0.50)
          ..lineTo(s * 0.31, s * 0.67)
          ..quadraticBezierTo(s * 0.50, s * 0.78, s * 0.69, s * 0.67)
          ..lineTo(s * 0.69, s * 0.50);
        canvas.drawPath(base, Paint()..color = Colors.white);
        canvas.drawPath(base, ink);
        canvas.drawPath(board, Paint()..color = const Color(0xFF60A5FA));
        canvas.drawPath(board, ink);
        // Tassel
        canvas.drawLine(
          Offset(s * 0.76, s * 0.44),
          Offset(s * 0.76, s * 0.68),
          ink..color = LvColors.coral,
        );
        canvas.drawCircle(
          Offset(s * 0.76, s * 0.71),
          s * 0.045,
          Paint()..color = LvColors.coral,
        );
        break;

      case 'park':
        // Lush geometric twin-canopy tree
        canvas.drawLine(
          Offset(s * 0.50, s * 0.56),
          Offset(s * 0.50, s * 0.78),
          ink..strokeWidth = s * 0.075,
        );
        canvas.drawLine(
          Offset(s * 0.28, s * 0.78),
          Offset(s * 0.72, s * 0.78),
          ink..strokeWidth = s * 0.055,
        );
        canvas.drawCircle(
          Offset(s * 0.38, s * 0.46),
          s * 0.16,
          Paint()..color = LvColors.limePrimary,
        );
        canvas.drawCircle(
          Offset(s * 0.62, s * 0.46),
          s * 0.16,
          Paint()..color = const Color(0xFF7BE528),
        );
        canvas.drawCircle(
          Offset(s * 0.50, s * 0.33),
          s * 0.17,
          Paint()..color = LvColors.limePrimary,
        );
        final outline = Paint()
          ..color = LvColors.charcoal
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * 0.056;
        canvas.drawCircle(Offset(s * 0.38, s * 0.46), s * 0.16, outline);
        canvas.drawCircle(Offset(s * 0.62, s * 0.46), s * 0.16, outline);
        canvas.drawCircle(Offset(s * 0.50, s * 0.33), s * 0.17, outline);
        break;

      case 'cafe':
        // Charming steaming coffee mug
        final cup = RRect.fromRectAndCorners(
          Rect.fromLTWH(s * 0.24, s * 0.40, s * 0.42, s * 0.36),
          topLeft: Radius.circular(s * 0.05),
          topRight: Radius.circular(s * 0.05),
          bottomLeft: Radius.circular(s * 0.16),
          bottomRight: Radius.circular(s * 0.16),
        );
        canvas.drawRRect(cup, Paint()..color = Colors.white);
        canvas.drawRRect(cup, ink);
        // Handle
        canvas.drawArc(
          Rect.fromLTWH(s * 0.58, s * 0.46, s * 0.18, s * 0.20),
          -math.pi / 2,
          math.pi,
          false,
          ink,
        );
        // Coral sleeve band
        canvas.drawRect(
          Rect.fromLTWH(s * 0.27, s * 0.52, s * 0.36, s * 0.11),
          Paint()..color = LvColors.coral.withValues(alpha: 0.85),
        );
        // Steam curls
        final steam = Paint()
          ..color = LvColors.charcoal
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * 0.045
          ..strokeCap = StrokeCap.round;
        for (final x in [0.37, 0.51]) {
          final p = Path()
            ..moveTo(s * x, s * 0.33)
            ..quadraticBezierTo(s * (x + 0.04), s * 0.27, s * x, s * 0.21);
          canvas.drawPath(p, steam);
        }
        break;

      default:
        // Custom plump brand location pin with lime core
        final pin = Path()
          ..moveTo(s * 0.50, s * 0.20)
          ..cubicTo(s * 0.67, s * 0.20, s * 0.77, s * 0.31, s * 0.77, s * 0.45)
          ..cubicTo(s * 0.77, s * 0.60, s * 0.60, s * 0.71, s * 0.50, s * 0.80)
          ..cubicTo(s * 0.40, s * 0.71, s * 0.23, s * 0.60, s * 0.23, s * 0.45)
          ..cubicTo(s * 0.23, s * 0.31, s * 0.33, s * 0.20, s * 0.50, s * 0.20)
          ..close();
        canvas.drawPath(pin, Paint()..color = LvColors.charcoal);
        canvas.drawCircle(
          Offset(s * 0.50, s * 0.45),
          s * 0.11,
          Paint()..color = LvColors.limePrimary,
        );
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _LvPlaceCategoryPainter oldDelegate) =>
      oldDelegate.category != category;
}

/// Cute die-cut illustrated quick-poke sticker graphics for `miss_you`,
/// `drink_water`, `good_night`, `safe_home`, and `hug`.
class LvStickerBadge extends StatelessWidget {
  const LvStickerBadge({
    super.key,
    required this.stickerId,
    this.size = 56,
  });

  final String stickerId;
  final double size;

  @override
  Widget build(BuildContext context) {
    final preset = LvBrandCatalog.stickerPresetFor(stickerId);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: preset.tintColor,
        borderRadius: BorderRadius.circular(size * 0.30),
        border: Border.all(
          color: context.isDark
              ? LvColors.darkHairline
              : LvColors.charcoal.withValues(alpha: 0.08),
          width: 1.0,
        ),
      ),
      child: CustomPaint(
        painter: _LvStickerPainter(stickerId: preset.id),
      ),
    );
  }
}

class _LvStickerPainter extends CustomPainter {
  const _LvStickerPainter({required this.stickerId});

  final String stickerId;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final ink = Paint()
      ..color = LvColors.charcoal
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.052
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (stickerId) {
      case 'miss_you':
        // Twin coral + white hearts + sparkle
        _drawSparklePath(
          canvas,
          center: Offset(s * 0.72, s * 0.25),
          radius: s * 0.10,
          color: LvColors.coral,
        );
        final backHeart = _buildHeartPath(Offset(s * 0.38, s * 0.56), s * 0.36);
        canvas.drawPath(backHeart, Paint()..color = LvColors.coral);
        canvas.drawPath(backHeart, ink);

        final frontHeart =
            _buildHeartPath(Offset(s * 0.62, s * 0.62), s * 0.32);
        canvas.drawPath(frontHeart, Paint()..color = Colors.white);
        canvas.drawPath(frontHeart, ink);

        // Mini happy smile on front heart
        canvas.drawCircle(
          Offset(s * 0.57, s * 0.58),
          s * 0.022,
          Paint()..color = LvColors.charcoal,
        );
        canvas.drawCircle(
          Offset(s * 0.67, s * 0.58),
          s * 0.022,
          Paint()..color = LvColors.charcoal,
        );
        break;

      case 'drink_water':
        // Smiling sky-blue water droplet with fresh lime sprout
        final drop = Path()
          ..moveTo(s * 0.50, s * 0.19)
          ..cubicTo(s * 0.64, s * 0.38, s * 0.76, s * 0.50, s * 0.76, s * 0.62)
          ..cubicTo(s * 0.76, s * 0.77, s * 0.64, s * 0.85, s * 0.50, s * 0.85)
          ..cubicTo(s * 0.36, s * 0.85, s * 0.24, s * 0.77, s * 0.24, s * 0.62)
          ..cubicTo(s * 0.24, s * 0.50, s * 0.36, s * 0.38, s * 0.50, s * 0.19)
          ..close();
        canvas.drawPath(drop, Paint()..color = const Color(0xFF63C5FF));
        // Specular gloss highlight
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset(s * 0.39, s * 0.51),
            width: s * 0.08,
            height: s * 0.16,
          ),
          Paint()..color = Colors.white.withValues(alpha: 0.75),
        );
        canvas.drawPath(drop, ink);
        // Cute face
        final dot = Paint()..color = LvColors.charcoal;
        canvas.drawCircle(Offset(s * 0.43, s * 0.62), s * 0.026, dot);
        canvas.drawCircle(Offset(s * 0.57, s * 0.62), s * 0.026, dot);
        canvas.drawPath(
          Path()
            ..moveTo(s * 0.45, s * 0.69)
            ..quadraticBezierTo(s * 0.50, s * 0.74, s * 0.55, s * 0.69),
          ink..strokeWidth = s * 0.04,
        );
        // Fresh leaf accent
        final leaf = Path()
          ..moveTo(s * 0.56, s * 0.30)
          ..quadraticBezierTo(s * 0.74, s * 0.14, s * 0.80, s * 0.30)
          ..quadraticBezierTo(s * 0.68, s * 0.38, s * 0.56, s * 0.30);
        canvas.drawPath(leaf, Paint()..color = LvColors.limePrimary);
        canvas.drawPath(leaf, ink..strokeWidth = s * 0.038);
        break;

      case 'good_night':
        // Cozy golden crescent moon + tiny sparkles
        final moon = Path()
          ..moveTo(s * 0.56, s * 0.20)
          ..cubicTo(s * 0.30, s * 0.24, s * 0.22, s * 0.50, s * 0.36, s * 0.70)
          ..cubicTo(s * 0.48, s * 0.86, s * 0.72, s * 0.82, s * 0.80, s * 0.66)
          ..cubicTo(s * 0.62, s * 0.70, s * 0.48, s * 0.58, s * 0.48, s * 0.42)
          ..cubicTo(s * 0.48, s * 0.32, s * 0.51, s * 0.25, s * 0.56, s * 0.20)
          ..close();
        canvas.drawPath(moon, Paint()..color = const Color(0xFFFFD15C));
        canvas.drawPath(moon, ink);
        _drawSparklePath(
          canvas,
          center: Offset(s * 0.70, s * 0.34),
          radius: s * 0.11,
          color: LvColors.coral,
        );
        canvas.drawCircle(
          Offset(s * 0.78, s * 0.50),
          s * 0.03,
          Paint()..color = const Color(0xFF7C6CF6),
        );
        break;

      case 'safe_home':
        // Warm cottage with lime heart emblem on door
        final house = RRect.fromRectAndRadius(
          Rect.fromLTWH(s * 0.25, s * 0.45, s * 0.50, s * 0.34),
          Radius.circular(s * 0.07),
        );
        canvas.drawRRect(house, Paint()..color = Colors.white);
        canvas.drawRRect(house, ink);

        final roof = Path()
          ..moveTo(s * 0.16, s * 0.48)
          ..lineTo(s * 0.50, s * 0.21)
          ..lineTo(s * 0.84, s * 0.48)
          ..close();
        canvas.drawPath(roof, Paint()..color = LvColors.limePrimary);
        canvas.drawPath(roof, ink);

        final heart = _buildHeartPath(Offset(s * 0.50, s * 0.63), s * 0.21);
        canvas.drawPath(heart, Paint()..color = LvColors.coral);
        break;

      default: // 'hug'
        // Warm cuddling twin round mascots hugging a coral heart
        canvas.drawCircle(
          Offset(s * 0.35, s * 0.54),
          s * 0.21,
          Paint()..color = const Color(0xFFFFD8A8),
        );
        canvas.drawCircle(Offset(s * 0.35, s * 0.54), s * 0.21, ink);
        canvas.drawCircle(
          Offset(s * 0.65, s * 0.54),
          s * 0.21,
          Paint()..color = LvColors.limePrimary,
        );
        canvas.drawCircle(Offset(s * 0.65, s * 0.54), s * 0.21, ink);

        final hugHeart = _buildHeartPath(Offset(s * 0.50, s * 0.56), s * 0.26);
        canvas.drawPath(hugHeart, Paint()..color = LvColors.coral);
        canvas.drawPath(hugHeart, ink..strokeWidth = s * 0.042);

        _drawSparklePath(
          canvas,
          center: Offset(s * 0.50, s * 0.22),
          radius: s * 0.09,
          color: LvColors.coral,
        );
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _LvStickerPainter oldDelegate) =>
      oldDelegate.stickerId != stickerId;
}

/// Bespoke zero-emoji thick-ink live mood badge for `happy`, `missing`,
/// `working`, `slacking`, `sleepy`, and `eating`.
///
/// Renders either a compact square/circular icon badge (`showLabel: false`) or
/// an editorial pill pairing the vector doodle with its Chinese mood label
/// (`showLabel: true`).
class LvMoodBadge extends StatelessWidget {
  const LvMoodBadge({
    super.key,
    required this.moodId,
    this.size = 32,
    this.showLabel = false,
  });

  final String moodId;
  final double size;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final preset = LvBrandCatalog.moodPresetFor(moodId);

    final borderColor = context.isDark
        ? LvColors.darkHairline
        : LvColors.charcoal.withValues(alpha: 0.09);

    if (!showLabel) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: preset.tintColor,
          shape: BoxShape.circle,
          border: Border.all(
            color: borderColor,
            width: 1.0,
          ),
        ),
        child: CustomPaint(
          painter: _LvMoodPainter(moodId: preset.id),
        ),
      );
    }

    final iconDim = math.max(18.0, size * 0.80);
    final labelFont = (size * 0.39).clamp(11.0, 13.5);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: math.max(8.0, size * 0.28),
        vertical: math.max(3.0, size * 0.11),
      ),
      decoration: BoxDecoration(
        color: preset.tintColor,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: borderColor,
          width: 1.0,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: iconDim,
            height: iconDim,
            child: CustomPaint(
              painter: _LvMoodPainter(moodId: preset.id),
            ),
          ),
          const SizedBox(width: 5),
          Text(
            preset.label,
            style: TextStyle(
              color: LvColors.charcoal,
              fontSize: labelFont,
              fontWeight: FontWeight.w600,
              height: 1.15,
            ),
          ),
        ],
      ),
    );
  }
}

class _LvMoodPainter extends CustomPainter {
  const _LvMoodPainter({required this.moodId});

  final String moodId;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final ink = Paint()
      ..color = LvColors.charcoal
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.065
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (moodId) {
      case 'happy':
        // Sunny smiling orb with joyful ^ ^ eyes, coral blush & crown spark rays
        final rayPaint = Paint()
          ..color = LvColors.coral
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * 0.055
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(
          Offset(s * 0.50, s * 0.11),
          Offset(s * 0.50, s * 0.19),
          rayPaint,
        );
        canvas.drawLine(
          Offset(s * 0.24, s * 0.20),
          Offset(s * 0.30, s * 0.26),
          rayPaint,
        );
        canvas.drawLine(
          Offset(s * 0.76, s * 0.20),
          Offset(s * 0.70, s * 0.26),
          rayPaint,
        );

        final faceCenter = Offset(s * 0.50, s * 0.56);
        final faceRadius = s * 0.29;
        canvas.drawCircle(
          faceCenter,
          faceRadius,
          Paint()..color = const Color(0xFFFFDC52),
        );
        canvas.drawCircle(faceCenter, faceRadius, ink);

        // Joyful squinting eyes (^ ^)
        final eyeStroke = Paint()
          ..color = LvColors.charcoal
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * 0.058
          ..strokeCap = StrokeCap.round;
        canvas.drawPath(
          Path()
            ..moveTo(s * 0.35, s * 0.53)
            ..quadraticBezierTo(s * 0.40, s * 0.45, s * 0.45, s * 0.53),
          eyeStroke,
        );
        canvas.drawPath(
          Path()
            ..moveTo(s * 0.55, s * 0.53)
            ..quadraticBezierTo(s * 0.60, s * 0.45, s * 0.65, s * 0.53),
          eyeStroke,
        );
        // Rosy blush ovals
        final blush = Paint()..color = LvColors.coral.withValues(alpha: 0.75);
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset(s * 0.33, s * 0.61),
            width: s * 0.11,
            height: s * 0.065,
          ),
          blush,
        );
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset(s * 0.67, s * 0.61),
            width: s * 0.11,
            height: s * 0.065,
          ),
          blush,
        );
        // Wide happy smile
        canvas.drawPath(
          Path()
            ..moveTo(s * 0.41, s * 0.63)
            ..quadraticBezierTo(s * 0.50, s * 0.75, s * 0.59, s * 0.63),
          eyeStroke,
        );
        break;

      case 'missing':
        // Plump coral heart with tiny smiling face + floating lime mini-heart
        final mainHeart = _buildHeartPath(Offset(s * 0.46, s * 0.56), s * 0.54);
        canvas.drawPath(mainHeart, Paint()..color = LvColors.coral);
        canvas.drawPath(mainHeart, ink);

        // Cute white specular eyes & smile inside heart
        canvas.drawCircle(
          Offset(s * 0.38, s * 0.52),
          s * 0.036,
          Paint()..color = Colors.white,
        );
        canvas.drawCircle(
          Offset(s * 0.54, s * 0.52),
          s * 0.036,
          Paint()..color = Colors.white,
        );
        canvas.drawPath(
          Path()
            ..moveTo(s * 0.41, s * 0.61)
            ..quadraticBezierTo(s * 0.46, s * 0.67, s * 0.51, s * 0.61),
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = s * 0.048
            ..strokeCap = StrokeCap.round,
        );

        // Floating lime mini heart + sparkle
        final miniHeart = _buildHeartPath(Offset(s * 0.76, s * 0.28), s * 0.22);
        canvas.drawPath(miniHeart, Paint()..color = LvColors.limePrimary);
        canvas.drawPath(miniHeart, ink..strokeWidth = s * 0.045);
        _drawSparklePath(
          canvas,
          center: Offset(s * 0.22, s * 0.25),
          radius: s * 0.09,
          color: LvColors.coral,
        );
        break;

      case 'working':
        // Crisp thick-ink laptop with focus spark & lime status bar
        _drawSparklePath(
          canvas,
          center: Offset(s * 0.76, s * 0.20),
          radius: s * 0.095,
          color: LvColors.limeDeep,
        );
        final screenOuter = RRect.fromRectAndRadius(
          Rect.fromLTWH(s * 0.22, s * 0.26, s * 0.56, s * 0.39),
          Radius.circular(s * 0.08),
        );
        canvas.drawRRect(screenOuter, Paint()..color = Colors.white);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(s * 0.28, s * 0.32, s * 0.44, s * 0.27),
            Radius.circular(s * 0.04),
          ),
          Paint()..color = const Color(0xFF93C5FD),
        );
        // Code / progress lines inside screen
        final linePaint = Paint()
          ..color = LvColors.charcoal
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * 0.048
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(
          Offset(s * 0.34, s * 0.41),
          Offset(s * 0.56, s * 0.41),
          linePaint,
        );
        canvas.drawLine(
          Offset(s * 0.34, s * 0.50),
          Offset(s * 0.63, s * 0.50),
          linePaint..color = LvColors.limePrimary,
        );
        canvas.drawRRect(screenOuter, ink);

        // Laptop keyboard deck
        final deck = RRect.fromRectAndRadius(
          Rect.fromLTWH(s * 0.14, s * 0.66, s * 0.72, s * 0.12),
          Radius.circular(s * 0.06),
        );
        canvas.drawRRect(deck, Paint()..color = LvColors.limePrimary);
        canvas.drawRRect(deck, ink);
        break;

      case 'slacking':
        // Playful smiling little fish ("摸鱼") gliding over gentle wave lines
        final tail = Path()
          ..moveTo(s * 0.64, s * 0.44)
          ..lineTo(s * 0.84, s * 0.30)
          ..lineTo(s * 0.84, s * 0.58)
          ..close();
        canvas.drawPath(tail, Paint()..color = LvColors.coral);
        canvas.drawPath(tail, ink);

        final fishBody = Rect.fromCenter(
          center: Offset(s * 0.44, s * 0.44),
          width: s * 0.50,
          height: s * 0.34,
        );
        canvas.drawOval(fishBody, Paint()..color = LvColors.limePrimary);
        canvas.drawOval(fishBody, ink);

        // Cute eye & happy smile on fish
        canvas.drawCircle(
          Offset(s * 0.33, s * 0.40),
          s * 0.038,
          Paint()..color = LvColors.charcoal,
        );
        canvas.drawCircle(
          Offset(s * 0.25, s * 0.24),
          s * 0.042,
          Paint()..color = const Color(0xFF60A5FA),
        );

        // Gentle aqua wave arcs below fish
        final wavePaint = Paint()
          ..color = const Color(0xFF3B82F6)
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * 0.056
          ..strokeCap = StrokeCap.round;
        final wave = Path()
          ..moveTo(s * 0.16, s * 0.74)
          ..quadraticBezierTo(s * 0.32, s * 0.65, s * 0.48, s * 0.74)
          ..quadraticBezierTo(s * 0.64, s * 0.83, s * 0.82, s * 0.73);
        canvas.drawPath(wave, wavePaint);
        break;

      case 'sleepy':
        // Cozy golden crescent moon resting on puffy white cloud + vector Z strokes
        final moon = Path()
          ..moveTo(s * 0.46, s * 0.17)
          ..cubicTo(s * 0.24, s * 0.21, s * 0.19, s * 0.44, s * 0.32, s * 0.58)
          ..cubicTo(s * 0.44, s * 0.70, s * 0.62, s * 0.64, s * 0.66, s * 0.52)
          ..cubicTo(s * 0.52, s * 0.55, s * 0.41, s * 0.46, s * 0.41, s * 0.34)
          ..cubicTo(s * 0.41, s * 0.26, s * 0.43, s * 0.21, s * 0.46, s * 0.17)
          ..close();
        canvas.drawPath(moon, Paint()..color = const Color(0xFFFFD15C));
        canvas.drawPath(moon, ink);

        // Puffy cloud cushion along bottom
        final cloud = Path()
          ..moveTo(s * 0.22, s * 0.78)
          ..lineTo(s * 0.76, s * 0.78)
          ..cubicTo(s * 0.86, s * 0.78, s * 0.86, s * 0.61, s * 0.74, s * 0.61)
          ..cubicTo(s * 0.72, s * 0.50, s * 0.56, s * 0.49, s * 0.52, s * 0.58)
          ..cubicTo(s * 0.44, s * 0.53, s * 0.31, s * 0.57, s * 0.30, s * 0.65)
          ..cubicTo(s * 0.17, s * 0.64, s * 0.14, s * 0.78, s * 0.22, s * 0.78)
          ..close();
        canvas.drawPath(cloud, Paint()..color = Colors.white);
        canvas.drawPath(cloud, ink);

        // Crisp vector "Z" sleep stroke (pure Path, zero glyph/emoji)
        final zPaint = Paint()
          ..color = const Color(0xFF7C6CF6)
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * 0.056
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round;
        final zPath = Path()
          ..moveTo(s * 0.61, s * 0.22)
          ..lineTo(s * 0.79, s * 0.22)
          ..lineTo(s * 0.61, s * 0.40)
          ..lineTo(s * 0.79, s * 0.40);
        canvas.drawPath(zPath, zPaint);
        break;

      default: // 'eating'
        // Charming round rice bowl ("干饭") with fluffy rice mound & chopsticks
        final riceDome = Path()
          ..moveTo(s * 0.23, s * 0.50)
          ..cubicTo(s * 0.24, s * 0.28, s * 0.76, s * 0.28, s * 0.77, s * 0.50)
          ..close();
        canvas.drawPath(riceDome, Paint()..color = Colors.white);
        canvas.drawPath(riceDome, ink);

        // Twin angled chopsticks resting across the rice
        final chopstickPaint = Paint()
          ..color = const Color(0xFFD97706)
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * 0.055
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(
          Offset(s * 0.42, s * 0.39),
          Offset(s * 0.82, s * 0.18),
          chopstickPaint,
        );
        canvas.drawLine(
          Offset(s * 0.50, s * 0.45),
          Offset(s * 0.86, s * 0.28),
          chopstickPaint,
        );

        // Bowl body with warm coral stripe
        final bowl = Path()
          ..moveTo(s * 0.18, s * 0.50)
          ..lineTo(s * 0.82, s * 0.50)
          ..cubicTo(s * 0.80, s * 0.73, s * 0.68, s * 0.80, s * 0.50, s * 0.80)
          ..cubicTo(s * 0.32, s * 0.80, s * 0.20, s * 0.73, s * 0.18, s * 0.50)
          ..close();
        canvas.drawPath(bowl, Paint()..color = LvColors.coral);
        // Lime accent stripe across bowl rim
        canvas.drawLine(
          Offset(s * 0.23, s * 0.58),
          Offset(s * 0.77, s * 0.58),
          Paint()
            ..color = LvColors.limePrimary
            ..style = PaintingStyle.stroke
            ..strokeWidth = s * 0.065
            ..strokeCap = StrokeCap.round,
        );
        canvas.drawPath(bowl, ink);
        // Bowl base foot
        canvas.drawLine(
          Offset(s * 0.36, s * 0.82),
          Offset(s * 0.64, s * 0.82),
          ink,
        );
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _LvMoodPainter oldDelegate) =>
      oldDelegate.moodId != moodId;
}

/// Watermark motifs for Phone Report metric cards.
enum LvWatermarkType {
  padlock,
  clock,
  eye,
  shield,
  wifi,
}

/// Subtle translucent geometric watermark designed to anchor Phone Report
/// metric cards with editorial polish.
class LvWatermarkIcon extends StatelessWidget {
  const LvWatermarkIcon({
    super.key,
    required this.type,
    this.size = 76,
    this.color,
    this.opacity = 0.14,
  });

  /// Convenience constructor accepting string names (`padlock`, `clock`, `eye`,
  /// `shield`, `wifi`).
  factory LvWatermarkIcon.byName(
    String name, {
    Key? key,
    double size = 76,
    Color? color,
    double opacity = 0.14,
  }) {
    final parsed = switch (name.trim().toLowerCase()) {
      'padlock' || 'lock' || 'unlock' => LvWatermarkType.padlock,
      'clock' || 'time' || 'screen' => LvWatermarkType.clock,
      'eye' || 'watch' || 'peek' => LvWatermarkType.eye,
      'shield' || 'privacy' || 'guard' => LvWatermarkType.shield,
      'wifi' || 'network' || 'signal' => LvWatermarkType.wifi,
      _ => LvWatermarkType.shield,
    };
    return LvWatermarkIcon(
      key: key,
      type: parsed,
      size: size,
      color: color,
      opacity: opacity,
    );
  }

  final LvWatermarkType type;
  final double size;
  final Color? color;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final defaultColor =
        context.isDark ? LvColors.darkTextPrimary : LvColors.charcoal;
    final resolvedColor =
        (color ?? defaultColor).withValues(alpha: opacity.clamp(0.0, 1.0));
    return IgnorePointer(
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _LvWatermarkPainter(type: type, color: resolvedColor),
        ),
      ),
    );
  }
}

class _LvWatermarkPainter extends CustomPainter {
  const _LvWatermarkPainter({required this.type, required this.color});

  final LvWatermarkType type;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.068
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final softFill = Paint()..color = color.withValues(alpha: color.a * 0.38);

    switch (type) {
      case LvWatermarkType.padlock:
        // Geometric padlock with subtle unlocked/locked shackle silhouette
        final shackle = Path()
          ..moveTo(s * 0.34, s * 0.44)
          ..lineTo(s * 0.34, s * 0.32)
          ..arcToPoint(
            Offset(s * 0.66, s * 0.32),
            radius: Radius.circular(s * 0.16),
          )
          ..lineTo(s * 0.66, s * 0.44);
        canvas.drawPath(shackle, stroke);

        final body = RRect.fromRectAndRadius(
          Rect.fromLTWH(s * 0.22, s * 0.44, s * 0.56, s * 0.40),
          Radius.circular(s * 0.11),
        );
        canvas.drawRRect(body, softFill);
        canvas.drawRRect(body, stroke);

        canvas.drawCircle(
          Offset(s * 0.50, s * 0.61),
          s * 0.055,
          Paint()..color = color,
        );
        canvas.drawLine(
          Offset(s * 0.50, s * 0.65),
          Offset(s * 0.50, s * 0.74),
          stroke..strokeWidth = s * 0.052,
        );
        break;

      case LvWatermarkType.clock:
        final center = Offset(s * 0.50, s * 0.50);
        canvas.drawCircle(center, s * 0.35, softFill);
        canvas.drawCircle(center, s * 0.35, stroke);
        // Hands
        canvas.drawLine(center, Offset(s * 0.50, s * 0.30), stroke);
        canvas.drawLine(center, Offset(s * 0.66, s * 0.58), stroke);
        canvas.drawCircle(center, s * 0.045, Paint()..color = color);
        break;

      case LvWatermarkType.eye:
        final eyePath = Path()
          ..moveTo(s * 0.14, s * 0.50)
          ..quadraticBezierTo(s * 0.50, s * 0.16, s * 0.86, s * 0.50)
          ..quadraticBezierTo(s * 0.50, s * 0.84, s * 0.14, s * 0.50)
          ..close();
        canvas.drawPath(eyePath, softFill);
        canvas.drawPath(eyePath, stroke);
        canvas.drawCircle(Offset(s * 0.50, s * 0.50), s * 0.14, stroke);
        canvas.drawCircle(
          Offset(s * 0.50, s * 0.50),
          s * 0.06,
          Paint()..color = color,
        );
        break;

      case LvWatermarkType.shield:
        final shield = Path()
          ..moveTo(s * 0.50, s * 0.14)
          ..lineTo(s * 0.80, s * 0.26)
          ..lineTo(s * 0.80, s * 0.50)
          ..cubicTo(s * 0.80, s * 0.70, s * 0.64, s * 0.82, s * 0.50, s * 0.87)
          ..cubicTo(s * 0.36, s * 0.82, s * 0.20, s * 0.70, s * 0.20, s * 0.50)
          ..lineTo(s * 0.20, s * 0.26)
          ..close();
        canvas.drawPath(shield, softFill);
        canvas.drawPath(shield, stroke);
        // Checkmark inside
        final check = Path()
          ..moveTo(s * 0.37, s * 0.51)
          ..lineTo(s * 0.47, s * 0.61)
          ..lineTo(s * 0.65, s * 0.41);
        canvas.drawPath(check, stroke);
        break;

      case LvWatermarkType.wifi:
        final origin = Offset(s * 0.50, s * 0.74);
        for (final radius in [0.22, 0.38, 0.54]) {
          canvas.drawArc(
            Rect.fromCircle(center: origin, radius: s * radius),
            -math.pi * 0.78,
            math.pi * 0.56,
            false,
            stroke,
          );
        }
        canvas.drawCircle(origin, s * 0.068, Paint()..color = color);
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _LvWatermarkPainter oldDelegate) =>
      oldDelegate.type != type || oldDelegate.color != color;
}

/// Shared smooth iconic heart curve helper centered at [center] with height
/// proportional to [scale].
Path _buildHeartPath(Offset center, double scale) {
  final cx = center.dx;
  final cy = center.dy;
  final u = scale * 0.50;
  return Path()
    ..moveTo(cx, cy + u * 0.94)
    ..cubicTo(
      cx - u * 0.16,
      cy + u * 0.82,
      cx - u * 0.98,
      cy + u * 0.26,
      cx - u * 0.98,
      cy - u * 0.30,
    )
    ..cubicTo(
      cx - u * 0.98,
      cy - u * 0.76,
      cx - u * 0.64,
      cy - u * 0.98,
      cx - u * 0.32,
      cy - u * 0.98,
    )
    ..cubicTo(
      cx - u * 0.12,
      cy - u * 0.98,
      cx - u * 0.02,
      cy - u * 0.84,
      cx,
      cy - u * 0.68,
    )
    ..cubicTo(
      cx + u * 0.02,
      cy - u * 0.84,
      cx + u * 0.12,
      cy - u * 0.98,
      cx + u * 0.32,
      cy - u * 0.98,
    )
    ..cubicTo(
      cx + u * 0.64,
      cy - u * 0.98,
      cx + u * 0.98,
      cy - u * 0.76,
      cx + u * 0.98,
      cy - u * 0.30,
    )
    ..cubicTo(
      cx + u * 0.98,
      cy + u * 0.26,
      cx + u * 0.16,
      cy + u * 0.82,
      cx,
      cy + u * 0.94,
    )
    ..close();
}

/// Shared crisp concave 4-point sparkle painter helper.
void _drawSparklePath(
  Canvas canvas, {
  required Offset center,
  required double radius,
  required Color color,
}) {
  final cx = center.dx;
  final cy = center.dy;
  final k = radius * 0.19;
  final path = Path()
    ..moveTo(cx, cy - radius)
    ..quadraticBezierTo(cx + k, cy - k, cx + radius, cy)
    ..quadraticBezierTo(cx + k, cy + k, cx, cy + radius)
    ..quadraticBezierTo(cx - k, cy + k, cx - radius, cy)
    ..quadraticBezierTo(cx - k, cy - k, cx, cy - radius)
    ..close();
  canvas.drawPath(path, Paint()..color = color);
}

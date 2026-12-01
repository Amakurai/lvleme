import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/theme/lv_illustrations.dart';
import 'package:lvleme/core/theme/lv_theme.dart';
import 'package:material_ui/material_ui.dart';

const String _kTinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a8b8AAAAASUVORK5CYII=';

double _wcagLinearChannel(double c) =>
    c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

double _wcagContrastRatio(Color fg, Color bg) {
  final effectiveFg = fg.a < 1.0 ? Color.alphaBlend(fg, bg) : fg;
  double lum(Color color) {
    final r = _wcagLinearChannel(color.r);
    final g = _wcagLinearChannel(color.g);
    final b = _wcagLinearChannel(color.b);
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
  }

  final l1 = lum(effectiveFg);
  final l2 = lum(bg);
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  group('LvBrandCatalog', () {
    test('defines 6 bundled illustrated avatars matching kDefaultAvatarKeys',
        () {
      expect(LvBrandCatalog.avatars.length, equals(6));
      final keys = LvBrandCatalog.avatars.map((a) => a.key).toList();
      expect(keys, equals(kDefaultAvatarKeys));
      for (final preset in LvBrandCatalog.avatars) {
        expect(preset.label, isNotEmpty);
        expect(
          preset.assetPath,
          equals('assets/avatars/${preset.key}.png'),
        );
      }
    });

    test('defines 5 quick care stickers matching kQuickStickerIds', () {
      expect(LvBrandCatalog.stickers.length, equals(5));
      final ids = LvBrandCatalog.stickers.map((s) => s.id).toList();
      expect(ids, equals(kQuickStickerIds));
      for (final sticker in LvBrandCatalog.stickers) {
        expect(sticker.label, isNotEmpty);
        expect(sticker.defaultMessage, isNotEmpty);
      }
    });

    test('normalizes keys, shorthands, legacy symbols, and unknown inputs', () {
      expect(LvBrandCatalog.normalizeAvatarKey('avatar_cat'), 'avatar_cat');
      expect(LvBrandCatalog.normalizeAvatarKey('SHIBA'), 'avatar_shiba');
      expect(LvBrandCatalog.normalizeAvatarKey('🥑'), 'avatar_cat');
      expect(LvBrandCatalog.normalizeAvatarKey('🐰'), 'avatar_bunny');
      expect(LvBrandCatalog.normalizeAvatarKey('🐸'), 'avatar_frog');
      expect(LvBrandCatalog.normalizeAvatarKey('🦊'), 'avatar_fox');
      expect(LvBrandCatalog.normalizeAvatarKey('unknown-key'), 'avatar_bear');
      expect(LvBrandCatalog.normalizeAvatarKey(null), 'avatar_bear');

      expect(
        LvBrandCatalog.avatarAssetPath('fox'),
        equals('assets/avatars/avatar_fox.png'),
      );
      expect(
        LvBrandCatalog.stickerPresetFor('hug').label,
        equals('抱抱你'),
      );
      expect(
        LvBrandCatalog.stickerPresetFor('unknown_sticker').id,
        equals('miss_you'),
      );
    });

    testWidgets('brand illustrations and avatars render cleanly',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: LvTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  const LvAvatarView(avatarKey: 'avatar_cat', size: 52),
                  const LvAvatarView(
                    avatarKey: 'avatar_bear',
                    imageBase64: 'invalid-base64-falls-back',
                    size: 48,
                  ),
                  const LvCoupleHeartsDoodle(size: 56),
                  const LvSparkleDoodle(size: 18),
                  const LvRingingBellIllustration(size: 56),
                  for (final cat in [
                    'home',
                    'company',
                    'school',
                    'park',
                    'cafe',
                    'custom',
                  ])
                    LvPlaceCategoryIcon(category: cat, size: 36),
                  for (final sticker in LvBrandCatalog.stickers)
                    LvStickerBadge(stickerId: sticker.id, size: 48),
                  LvWatermarkIcon.byName('padlock'),
                  LvWatermarkIcon.byName('wifi'),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.byType(LvAvatarView), findsNWidgets(2));
      expect(find.byType(LvCoupleHeartsDoodle), findsOneWidget);
      expect(find.byType(LvRingingBellIllustration), findsOneWidget);
      expect(find.byType(LvPlaceCategoryIcon), findsNWidgets(6));
      expect(find.byType(LvStickerBadge), findsNWidgets(5));
    });
  });

  group('WCAG AA contrast & LvColors tokens', () {
    test('light theme semantic text tokens satisfy WCAG AA (>= 4.5:1)', () {
      final coralOnSoft =
          _wcagContrastRatio(LvColors.coralText, LvColors.coralSoft);
      final coralOnSurface =
          _wcagContrastRatio(LvColors.coralText, LvColors.surfaceBg);
      final coralOnWhite =
          _wcagContrastRatio(LvColors.coralText, LvColors.cardWhite);
      final limeOnTint =
          _wcagContrastRatio(LvColors.limeText, LvColors.limeTint);
      final mutedOnSurface =
          _wcagContrastRatio(LvColors.textMuted, LvColors.surfaceBg);
      final mutedOnWhite =
          _wcagContrastRatio(LvColors.textMuted, LvColors.cardWhite);

      expect(coralOnSoft, greaterThanOrEqualTo(4.5));
      expect(coralOnSurface, greaterThanOrEqualTo(4.5));
      expect(coralOnWhite, greaterThanOrEqualTo(5.0));
      expect(limeOnTint, greaterThanOrEqualTo(5.2));
      expect(mutedOnSurface, greaterThanOrEqualTo(5.0));
      expect(mutedOnWhite, greaterThanOrEqualTo(5.0));

      // Verify built-in LvColors.contrastRatio matches WCAG 2.1 calculation.
      expect(
        LvColors.contrastRatio(LvColors.coralText, LvColors.coralSoft),
        closeTo(coralOnSoft, 0.05),
      );
      expect(
        LvColors.contrastRatio(LvColors.limeText, LvColors.limeTint),
        closeTo(limeOnTint, 0.05),
      );
    });

    test('warm charcoal dark palette text pairs satisfy WCAG AA (>= 4.5:1)',
        () {
      expect(
        _wcagContrastRatio(LvColors.darkTextPrimary, LvColors.darkSurfaceBg),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _wcagContrastRatio(LvColors.darkTextPrimary, LvColors.darkCard),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _wcagContrastRatio(LvColors.darkTextSecondary, LvColors.darkCard),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _wcagContrastRatio(LvColors.darkTextMuted, LvColors.darkCard),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _wcagContrastRatio(LvColors.darkTextMuted, LvColors.darkCardElevated),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _wcagContrastRatio(LvColors.darkLimeText, LvColors.darkLimeTint),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _wcagContrastRatio(LvColors.darkCoralText, LvColors.darkCoralSoft),
        greaterThanOrEqualTo(4.5),
      );
    });
  });

  group('LvAdaptiveColors, LvTheme.darkTheme & adaptive widgets', () {
    test('LvAdaptiveColors resolves light and dark bundles accurately', () {
      final light = LvAdaptiveColors.fromBrightness(Brightness.light);
      expect(light.isDark, isFalse);
      expect(light.surfaceBg, equals(LvColors.surfaceBg));
      expect(light.card, equals(LvColors.cardWhite));
      expect(light.hairline, equals(LvColors.hairline));
      expect(light.textPrimary, equals(LvColors.textPrimary));
      expect(light.textSecondary, equals(LvColors.textSecondary));
      expect(light.textMuted, equals(LvColors.textMuted));
      expect(light.limeTint, equals(LvColors.limeTint));
      expect(light.limeText, equals(LvColors.limeText));
      expect(light.coralSoft, equals(LvColors.coralSoft));
      expect(light.coralText, equals(LvColors.coralText));

      final dark = LvAdaptiveColors.fromBrightness(Brightness.dark);
      expect(dark.isDark, isTrue);
      expect(dark.surfaceBg, equals(LvColors.darkSurfaceBg));
      expect(dark.card, equals(LvColors.darkCard));
      expect(dark.cardElevated, equals(LvColors.darkCardElevated));
      expect(dark.hairline, equals(LvColors.darkHairline));
      expect(dark.textPrimary, equals(LvColors.darkTextPrimary));
      expect(dark.textSecondary, equals(LvColors.darkTextSecondary));
      expect(dark.textMuted, equals(LvColors.darkTextMuted));
      expect(dark.limeTint, equals(LvColors.darkLimeTint));
      expect(dark.limeText, equals(LvColors.darkLimeText));
      expect(dark.coralSoft, equals(LvColors.darkCoralSoft));
      expect(dark.coralText, equals(LvColors.darkCoralText));
    });

    test('both lightTheme and darkTheme configure segmentedButton & switch',
        () {
      final light = LvTheme.lightTheme;
      final dark = LvTheme.darkTheme;

      expect(light.brightness, equals(Brightness.light));
      expect(light.scaffoldBackgroundColor, equals(LvColors.surfaceBg));
      expect(light.segmentedButtonTheme.style, isNotNull);
      expect(light.switchTheme.trackColor, isNotNull);
      expect(light.switchTheme.thumbColor, isNotNull);

      expect(dark.brightness, equals(Brightness.dark));
      expect(dark.colorScheme.brightness, equals(Brightness.dark));
      expect(dark.colorScheme.primary, equals(LvColors.limePrimary));
      expect(dark.scaffoldBackgroundColor, equals(LvColors.darkSurfaceBg));
      expect(dark.segmentedButtonTheme.style, isNotNull);
      expect(dark.switchTheme.trackColor, isNotNull);
      expect(dark.switchTheme.thumbColor, isNotNull);
      expect(
        dark.switchTheme.trackColor!.resolve({WidgetState.selected}),
        equals(LvColors.limePrimary),
      );
      expect(
        dark.segmentedButtonTheme.style!.backgroundColor!
            .resolve({WidgetState.selected}),
        equals(LvColors.limePrimary),
      );
    });

    testWidgets(
      'LvThemeContextX resolves dark/light tokens and full darkTheme tree renders cleanly',
      (tester) async {
        late bool observedDark;
        late Color observedSurface;
        late Color observedCard;
        late Color observedHairline;
        late Color observedPrimary;
        late Color observedSecondary;
        late Color observedMuted;
        late Color observedLimeTint;
        late Color observedLimeText;
        late Color observedCoralSoft;
        late Color observedCoralText;

        Widget buildHarness(ThemeData theme) {
          return MaterialApp(
            theme: theme,
            home: Builder(
              builder: (context) {
                observedDark = context.isDark;
                observedSurface = context.lvSurfaceBg;
                observedCard = context.lvCard;
                observedHairline = context.lvHairline;
                observedPrimary = context.lvTextPrimary;
                observedSecondary = context.lvTextSecondary;
                observedMuted = context.lvTextMuted;
                observedLimeTint = context.lvLimeTint;
                observedLimeText = context.lvLimeText;
                observedCoralSoft = context.lvCoralSoft;
                observedCoralText = context.lvCoralText;

                return Scaffold(
                  appBar: AppBar(title: const Text('绿了么主题校验')),
                  body: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        LvSurfaceCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const LvSectionHeader(
                                title: '实时守护',
                                subtitle: '暖炭黑夜间模式自适应测试',
                                badge: '已加密',
                              ),
                              const LvPillBadge(label: '默认徽章'),
                              const SizedBox(height: 12),
                              SegmentedButton<String>(
                                showSelectedIcon: false,
                                segments: const [
                                  ButtonSegment(value: 'a', label: Text('自适应')),
                                  ButtonSegment(value: 'b', label: Text('省电')),
                                ],
                                selected: const {'a'},
                                onSelectionChanged: (_) {},
                              ),
                              SwitchListTile(
                                title: const Text('后台守护'),
                                value: true,
                                onChanged: (_) {},
                              ),
                              const TextField(
                                decoration:
                                    InputDecoration(hintText: '输入测试内容'),
                              ),
                              const SizedBox(height: 12),
                              LvTactileButton(
                                label: '确认操作',
                                expanded: true,
                                onPressed: () {},
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        const Row(
                          children: [
                            LvAvatarView(
                              avatarKey: 'avatar_cat',
                              size: 48,
                              showShadow: true,
                            ),
                            SizedBox(width: 10),
                            LvAvatarView(
                              avatarKey: 'avatar_fox',
                              imageBase64: '!!!corrupted-b64!!!',
                              borderWidth: 2,
                              size: 48,
                            ),
                            SizedBox(width: 10),
                            LvCoupleAvatarStack(
                              myAvatarKey: 'avatar_bear',
                              partnerAvatarKey: 'avatar_bunny',
                              statusDotColor: LvColors.limePrimary,
                            ),
                            SizedBox(width: 10),
                            LvWatermarkIcon(type: LvWatermarkType.shield),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          );
        }

        // 1. Light mode check
        await tester.pumpWidget(buildHarness(LvTheme.lightTheme));
        expect(observedDark, isFalse);
        expect(observedSurface, equals(LvColors.surfaceBg));
        expect(observedCard, equals(LvColors.cardWhite));
        expect(observedHairline, equals(LvColors.hairline));
        expect(observedPrimary, equals(LvColors.textPrimary));
        expect(observedSecondary, equals(LvColors.textSecondary));
        expect(observedMuted, equals(LvColors.textMuted));
        expect(observedLimeTint, equals(LvColors.limeTint));
        expect(observedLimeText, equals(LvColors.limeText));
        expect(observedCoralSoft, equals(LvColors.coralSoft));
        expect(observedCoralText, equals(LvColors.coralText));

        // 2. Dark mode check
        await tester.pumpWidget(buildHarness(LvTheme.darkTheme));
        await tester.pumpAndSettle();
        expect(observedDark, isTrue);
        expect(observedSurface, equals(LvColors.darkSurfaceBg));
        expect(observedCard, equals(LvColors.darkCard));
        expect(observedHairline, equals(LvColors.darkHairline));
        expect(observedPrimary, equals(LvColors.darkTextPrimary));
        expect(observedSecondary, equals(LvColors.darkTextSecondary));
        expect(observedMuted, equals(LvColors.darkTextMuted));
        expect(observedLimeTint, equals(LvColors.darkLimeTint));
        expect(observedLimeText, equals(LvColors.darkLimeText));
        expect(observedCoralSoft, equals(LvColors.darkCoralSoft));
        expect(observedCoralText, equals(LvColors.darkCoralText));
        // Verify LvSurfaceCard renders with darkCard fill & darkHairline border.
        final cardContainer = tester.widget<Container>(
          find
              .descendant(
                of: find.byType(LvSurfaceCard),
                matching: find.byType(Container),
              )
              .first,
        );
        final cardDecoration = cardContainer.decoration! as BoxDecoration;
        expect(cardDecoration.color, equals(LvColors.darkCard));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'LvTactileButton preserves Semantics, >= 44dp min height, and grows safely under 2x text scale',
      (tester) async {
        var tapped = 0;
        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: LvTheme.darkTheme,
              home: MediaQuery(
                data: const MediaQueryData(
                  textScaler: TextScaler.linear(2.0),
                ),
                child: Scaffold(
                  body: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: LvTactileButton(
                        key: const ValueKey('scaled-tactile-btn'),
                        height: 36,
                        label: '大字号无障碍按钮',
                        onPressed: () => tapped++,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          final btnFinder = find.byKey(const ValueKey('scaled-tactile-btn'));
          final size = tester.getSize(btnFinder);
          expect(size.height, greaterThanOrEqualTo(44.0));
          expect(tester.takeException(), isNull);

          final node = tester.getSemantics(btnFinder);
          expect(node.label, equals('大字号无障碍按钮'));

          await tester.tap(btnFinder);
          await tester.pump();
          expect(tapped, equals(1));
        } finally {
          semanticsHandle.dispose();
        }
      },
    );
  });

  group('LvDecodedImageCache', () {
    setUp(LvDecodedImageCache.clear);
    tearDown(LvDecodedImageCache.clear);

    test('uses lightweight O(1) content fingerprint and returns identical bytes',
        () {
      // Synthesize a ~240KB Base64 payload to verify multi-slice fingerprinting.
      final rawBytesA = Uint8List.fromList(
        List<int>.generate(180 * 1024, (i) => (i * 31 + 7) & 0xff),
      );
      final rawBytesMidChanged = Uint8List.fromList(rawBytesA);
      rawBytesMidChanged[rawBytesMidChanged.length ~/ 2] ^= 0xff;
      final rawBytesTailChanged = Uint8List.fromList(rawBytesA);
      rawBytesTailChanged[rawBytesTailChanged.length - 3] ^= 0xff;

      final b64A = base64Encode(rawBytesA);
      final b64Mid = base64Encode(rawBytesMidChanged);
      final b64Tail = base64Encode(rawBytesTailChanged);
      final b64ADataUri = '  data:image/jpeg;base64, $b64A  ';

      final keyA = LvDecodedImageCache.cacheKey(b64A);
      final keyADataUri = LvDecodedImageCache.cacheKey(b64ADataUri);
      final keyMid = LvDecodedImageCache.cacheKey(b64Mid);
      final keyTail = LvDecodedImageCache.cacheKey(b64Tail);

      expect(keyA, isNotEmpty);
      expect(keyA.length, lessThan(48));
      expect(keyA, equals(keyADataUri));
      expect(LvDecodedImageCache.cacheSignature(b64A), equals(keyA));
      expect(keyA, isNot(equals(keyMid)));
      expect(keyA, isNot(equals(keyTail)));
      expect(LvDecodedImageCache.cacheKey(null), isEmpty);
      expect(LvDecodedImageCache.cacheKey('   '), isEmpty);

      final decoded1 = LvDecodedImageCache.decode(b64A);
      final decoded2 = LvDecodedImageCache.decode(b64A); // reference fast-path
      final decoded3 =
          LvDecodedImageCache.decode(b64ADataUri); // fingerprint hit

      expect(decoded1, isNotNull);
      expect(identical(decoded1, decoded2), isTrue);
      expect(identical(decoded1, decoded3), isTrue);
      expect(LvDecodedImageCache.entryCount, equals(1));
      expect(LvDecodedImageCache.currentBytes, equals(rawBytesA.length));
    });

    test('enforces maxEntries LRU eviction and promotes recently accessed items',
        () {
      final payloads = List<String>.generate(50, (i) {
        final bytes = Uint8List.fromList(
          List<int>.generate(64, (j) => (i * 17 + j) & 0xff),
        );
        return base64Encode(bytes);
      });

      final firstRef = LvDecodedImageCache.decode(payloads[0]);
      final secondRef = LvDecodedImageCache.decode(payloads[1]);
      for (var i = 2; i < LvDecodedImageCache.maxEntries; i++) {
        LvDecodedImageCache.decode(payloads[i]);
      }
      expect(
        LvDecodedImageCache.entryCount,
        equals(LvDecodedImageCache.maxEntries),
      );

      // Touch entry 0 so it becomes MRU; entry 1 is now the LRU victim.
      expect(identical(LvDecodedImageCache.decode(payloads[0]), firstRef),
          isTrue);

      // Inserting entry 48 should evict entry 1, NOT entry 0.
      LvDecodedImageCache.decode(payloads[48]);
      expect(
        LvDecodedImageCache.entryCount,
        equals(LvDecodedImageCache.maxEntries),
      );
      expect(
        identical(LvDecodedImageCache.decode(payloads[0]), firstRef),
        isTrue,
      );
      // Entry 1 was evicted, so decoding again yields a fresh Uint8List.
      expect(
        identical(LvDecodedImageCache.decode(payloads[1]), secondRef),
        isFalse,
      );
    });

    test('enforces maxBytes (8 MiB) byte-budget LRU eviction', () {
      const chunkBytes = 2 * 1024 * 1024; // 2 MiB per image
      final largePayloads = List<String>.generate(5, (i) {
        final data = Uint8List(chunkBytes);
        data[0] = i + 1;
        data[chunkBytes ~/ 2] = (i * 13 + 5) & 0xff;
        data[chunkBytes - 1] = (i * 29 + 9) & 0xff;
        return base64Encode(data);
      });

      final ref0 = LvDecodedImageCache.decode(largePayloads[0]);
      final ref1 = LvDecodedImageCache.decode(largePayloads[1]);
      final ref2 = LvDecodedImageCache.decode(largePayloads[2]);
      final ref3 = LvDecodedImageCache.decode(largePayloads[3]);

      expect(LvDecodedImageCache.entryCount, equals(4));
      expect(
        LvDecodedImageCache.currentBytes,
        equals(LvDecodedImageCache.maxBytes),
      );

      // Adding a 5th 2 MiB image (10 MiB total) must evict image 0 under 8 MiB.
      final ref4 = LvDecodedImageCache.decode(largePayloads[4]);
      expect(LvDecodedImageCache.entryCount, equals(4));
      expect(
        LvDecodedImageCache.currentBytes,
        lessThanOrEqualTo(LvDecodedImageCache.maxBytes),
      );

      // Images 1..4 stay cached with identical Uint8List references.
      expect(identical(LvDecodedImageCache.decode(largePayloads[1]), ref1),
          isTrue);
      expect(identical(LvDecodedImageCache.decode(largePayloads[2]), ref2),
          isTrue);
      expect(identical(LvDecodedImageCache.decode(largePayloads[3]), ref3),
          isTrue);
      expect(identical(LvDecodedImageCache.decode(largePayloads[4]), ref4),
          isTrue);

      // Image 0 was evicted, so re-decoding creates a new Uint8List instance.
      expect(identical(LvDecodedImageCache.decode(largePayloads[0]), ref0),
          isFalse);
    });

    testWidgets(
      'LvAvatarView safely falls back on valid-base64 corrupted image bytes',
      (tester) async {
        final corruptImageB64 = base64Encode(Uint8List.fromList([1, 2, 3, 4]));
        await tester.pumpWidget(
          MaterialApp(
            theme: LvTheme.darkTheme,
            home: Scaffold(
              body: Column(
                children: [
                  LvAvatarView(
                    avatarKey: 'avatar_shiba',
                    imageBase64: corruptImageB64,
                    size: 52,
                  ),
                  const LvAvatarView(
                    avatarKey: 'avatar_cat',
                    imageBase64: _kTinyPngBase64,
                    size: 52,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(LvAvatarView), findsNWidgets(2));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('showLvEmergencyConfirmDialog', () {
    testWidgets('cancelling returns false without calling onConfirm',
        (tester) async {
      var called = false;
      bool? dialogResult;

      await tester.pumpWidget(
        MaterialApp(
          theme: LvTheme.lightTheme,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  dialogResult = await showLvEmergencyConfirmDialog(
                    context,
                    partnerName: '小荔枝',
                    onConfirm: (_) async {
                      called = true;
                    },
                  );
                },
                child: const Text('打开弹窗'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开弹窗'));
      await tester.pumpAndSettle();

      expect(find.text('立即呼叫 小荔枝'), findsOneWidget);
      expect(find.byType(LvRingingBellIllustration), findsOneWidget);
      expect(
        find.text('联系不上你啦，看到马上回我一下！'),
        findsWidgets,
      );

      await tester.tap(find.byKey(const ValueKey('lv-emergency-dialog-cancel')));
      await tester.pumpAndSettle();

      expect(called, isFalse);
      expect(dialogResult, isFalse);
    });

    testWidgets(
      'confirming submits custom message in darkTheme, blocks duplicate taps, and returns true',
      (tester) async {
        final completer = Completer<void>();
        final submittedMessages = <String>[];
        bool? dialogResult;

        await tester.pumpWidget(
          MaterialApp(
            theme: LvTheme.darkTheme,
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    dialogResult = await showLvEmergencyConfirmDialog(
                      context,
                      partnerName: '阿绿',
                      onConfirm: (msg) {
                        submittedMessages.add(msg);
                        return completer.future;
                      },
                    );
                  },
                  child: const Text('触发紧急呼叫'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('触发紧急呼叫'));
        await tester.pumpAndSettle();

        // Tap a quick preset chip first, then customize the text field.
        await tester.tap(find.text('有急事找你，请立刻回复我！'));
        await tester.pump();
        final inputFinder =
            find.byKey(const ValueKey('lv-emergency-dialog-input'));
        await tester.enterText(inputFinder, '  到楼下了快开门！  ');
        await tester.pump();

        final confirmBtn =
            find.byKey(const ValueKey('lv-emergency-dialog-confirm'));
        await tester.tap(confirmBtn);
        await tester.pump();

        // Second tap while submitting must be ignored.
        await tester.tap(confirmBtn);
        await tester.pump();
        expect(submittedMessages, equals(['到楼下了快开门！']));
        expect(find.text('正在呼叫...'), findsOneWidget);

        completer.complete();
        await tester.pumpAndSettle();

        expect(dialogResult, isTrue);
        expect(find.byKey(const ValueKey('lv-emergency-dialog-input')),
            findsNothing);
      },
    );

    testWidgets('displays inline error and supports retry when onConfirm fails',
        (tester) async {
      var attempts = 0;
      bool? dialogResult;

      await tester.pumpWidget(
        MaterialApp(
          theme: LvTheme.lightTheme,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  dialogResult = await showLvEmergencyConfirmDialog(
                    context,
                    partnerName: '小桃',
                    onConfirm: (_) async {
                      attempts++;
                      if (attempts == 1) {
                        throw Exception('network_timeout');
                      }
                    },
                  );
                },
                child: const Text('测试失败重试'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('测试失败重试'));
      await tester.pumpAndSettle();

      final confirmBtn =
          find.byKey(const ValueKey('lv-emergency-dialog-confirm'));
      await tester.tap(confirmBtn);
      await tester.pumpAndSettle();

      expect(attempts, equals(1));
      expect(find.text('发送紧急提醒失败，请稍后重试'), findsOneWidget);
      expect(dialogResult, isNull);

      // Retry succeeds and dismisses dialog.
      await tester.tap(confirmBtn);
      await tester.pumpAndSettle();

      expect(attempts, equals(2));
      expect(dialogResult, isTrue);
    });
  });
}

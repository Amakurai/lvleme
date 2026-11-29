import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/theme/lv_illustrations.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('LvBrandCatalog', () {
    test('defines 6 bundled illustrated avatars matching kDefaultAvatarKeys', () {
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
}

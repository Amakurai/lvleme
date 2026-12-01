import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/models/lv_models.dart';
import 'core/state/lv_app_controller.dart';
import 'core/theme/lv_theme.dart';
import 'features/auth_pairing/onboarding_pairing_screen.dart';
import 'features/auth_pairing/pairing_screen.dart';
import 'features/auth_pairing/permission_wizard_screen.dart';
import 'features/auto_report/auto_report_chat_screen.dart';
import 'features/emergency/emergency_overlay_screen.dart';
import 'features/footprints/footprints_screen.dart';
import 'features/map_live/live_map_screen.dart';
import 'features/phone_report/phone_report_screen.dart';
import 'features/settings/advanced_security_screen.dart';
import 'features/settings/settings_screen.dart';

/// Root MaterialApp widget for 「绿了么 (LvLeMe)」.
class LvLeMeApp extends ConsumerWidget {
  const LvLeMeApp({super.key, this.enableNetworkTiles = true});

  final bool enableNetworkTiles;

  static ThemeMode _resolveThemeMode(String preference) {
    return switch (preference) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themePref = ref.watch(
      lvAppProvider.select((s) => s.themeModePreference),
    );
    return MaterialApp(
      title: '绿了么 LvLeMe',
      debugShowCheckedModeBanner: false,
      theme: LvTheme.lightTheme,
      darkTheme: LvTheme.darkTheme,
      themeMode: _resolveThemeMode(themePref),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [
        Locale('zh', 'CN'),
        Locale('en', 'US'),
      ],
      locale: const Locale('zh', 'CN'),
      builder: (context, child) => _GlobalEmergencyHost(
        child: child ?? const SizedBox.shrink(),
      ),
      home: LvHomeShell(enableNetworkTiles: enableNetworkTiles),
    );
  }
}

/// Global top-level emergency takeover wrapper hosted inside
/// [MaterialApp.builder] above the root [Navigator], ensuring incoming
/// emergency alerts immediately cover any secondary route, lightbox, bottom
/// sheet, or modal dialog and can always be acknowledged on the spot.
class _GlobalEmergencyHost extends ConsumerWidget {
  const _GlobalEmergencyHost({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeEmergency = ref.watch(
      lvAppProvider.select((s) => s.activeEmergency),
    );
    final emergencyPartnerVisual = ref.watch(
      lvAppProvider.select(
        (s) => s.activeEmergency == null
            ? null
            : (
                avatarEmoji: s.partnerState.avatarEmoji,
                avatarKey: s.partnerState.avatarKey,
                avatarImageB64: s.partnerState.avatarImageB64,
              ),
      ),
    );

    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (activeEmergency != null && emergencyPartnerVisual != null)
          Positioned.fill(
            child: EmergencyOverlayScreen(
              alert: activeEmergency,
              partnerAvatarEmoji: emergencyPartnerVisual.avatarEmoji,
              partnerAvatarKey: emergencyPartnerVisual.avatarKey,
              partnerAvatarImageB64: emergencyPartnerVisual.avatarImageB64,
              onAcknowledge: () =>
                  ref.read(lvAppProvider.notifier).acknowledgeEmergency(),
            ),
          ),
      ],
    );
  }
}

class LvHomeShell extends ConsumerStatefulWidget {
  const LvHomeShell({super.key, this.enableNetworkTiles = true});

  final bool enableNetworkTiles;

  @override
  ConsumerState<LvHomeShell> createState() => _LvHomeShellState();
}

class _LvHomeShellState extends ConsumerState<LvHomeShell>
    with WidgetsBindingObserver {
  int _tabIndex = 0;
  String? _lastShownBannerMessage;
  String? _lastHandledDeepLinkCode;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final current = ref.read(lvAppProvider);
      if (current.isInitialized) {
        _maybeShowStatusBanner(current.statusBannerMessage);
        _maybeHandlePendingDeepLink(current);
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final ctrl = ref.read(lvAppProvider.notifier);
    final inForeground = state == AppLifecycleState.resumed;
    ctrl.setAppForegroundState(inForeground);
    if (inForeground) {
      unawaited(ctrl.onAppResumed());
    }
  }

  void _selectTab(int idx) {
    if (idx < 0 || idx > 3) return;
    setState(() => _tabIndex = idx);
    ref.read(lvAppProvider.notifier).setActiveTabIndex(idx);
  }

  void _openSettings() {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              SettingsScreen(enableNetworkTiles: widget.enableNetworkTiles),
        ),
      ),
    );
  }

  void _openAdvancedSecurity() {
    if (!mounted) return;
    final nav = Navigator.maybeOf(context);
    if (nav == null) return;
    unawaited(
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => const AdvancedSecurityScreen(),
        ),
      ),
    );
  }

  void _maybeShowStatusBanner(String? message) {
    final trimmed = message?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      _lastShownBannerMessage = null;
      return;
    }
    if (_lastShownBannerMessage == trimmed) return;
    _lastShownBannerMessage = trimmed;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger == null) return;
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text(trimmed),
          duration: const Duration(seconds: 4),
        ),
      );
    });
  }

  void _maybeHandlePendingDeepLink(LvAppState current) {
    final code = current.pendingDeepLinkInviteCode?.trim();
    if (code == null || code.isEmpty) {
      _lastHandledDeepLinkCode = null;
      return;
    }

    // OnboardingPairingScreen handles & consumes deep-link codes directly.
    final showingOnboarding = !current.session.isDemoMode &&
        !current.session.isSoloMode &&
        current.session.status == PairingStatus.unpaired;
    if (showingOnboarding || current.session.isPaired) {
      return;
    }

    if (_lastHandledDeepLinkCode == code) return;
    _lastHandledDeepLinkCode = code;

    if (current.config.hasSupabaseConfig) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final nav = Navigator.maybeOf(context);
        if (nav == null) return;
        unawaited(
          nav.push(
            MaterialPageRoute<void>(
              builder: (_) => const PairingScreen(),
            ),
          ),
        );
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger == null) return;
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '收到配对邀请码 $code，请先在「高级与安全验证」填入 Supabase 配置后再配对',
            ),
            duration: const Duration(seconds: 5),
            action: SnackBarAction(
              label: '去配置',
              onPressed: _openAdvancedSecurity,
            ),
          ),
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // Deep-link cross-tab navigation (e.g. tapping an auto-report card in Chat).
    // Strictly guard previous != next so unrelated state updates never enqueue
    // duplicate post-frame callbacks.
    ref.listen<int?>(
      lvAppProvider.select((s) => s.pendingTabIndex),
      (previous, next) {
        if (previous == next || next == null || next < 0 || next >= 4) {
          return;
        }
        if (_tabIndex != next) {
          setState(() => _tabIndex = next);
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            final notifier = ref.read(lvAppProvider.notifier);
            notifier.setActiveTabIndex(next);
            notifier.clearPendingNavigation();
          }
        });
      },
    );

    // Surface cloud/sync status banner messages with deduplication so real
    // bootstrap, offline dissolve, and security notices are never silently lost.
    ref.listen<String?>(
      lvAppProvider.select((s) => s.statusBannerMessage),
      (previous, next) {
        if (previous == next) return;
        _maybeShowStatusBanner(next);
      },
    );

    // Globally react to incoming `lvleme://pair?code=...` deep links while
    // unpaired in cloud (including Demo and Solo modes).
    ref.listen<({bool isInitialized, String? code})>(
      lvAppProvider.select(
        (s) => (
          isInitialized: s.isInitialized,
          code: s.pendingDeepLinkInviteCode,
        ),
      ),
      (previous, next) {
        if (!next.isInitialized) return;
        if (previous?.code == next.code &&
            previous?.isInitialized == next.isInitialized) {
          return;
        }
        _maybeHandlePendingDeepLink(ref.read(lvAppProvider));
      },
    );

    // Pop any lingering secondary route (Settings, GeofenceEditor, Lightbox,
    // etc.) back to root whenever the remote partner dissolves the pairing.
    ref.listen<({bool isPaired, PairingStatus status, String? banner})>(
      lvAppProvider.select(
        (s) => (
          isPaired: s.session.isPaired,
          status: s.session.status,
          banner: s.statusBannerMessage,
        ),
      ),
      (previous, next) {
        final isDissolve = previous != null &&
            previous.isPaired &&
            !next.isPaired &&
            next.status == PairingStatus.unpaired &&
            (next.banner?.contains('解除配对') == true ||
                next.banner?.contains('解绑') == true);
        if (!isDissolve) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final nav = Navigator.maybeOf(context);
          if (nav != null && nav.canPop()) {
            nav.popUntil((route) => route.isFirst);
          }
        });
      },
    );

    final showOnboarding = ref.watch(
      lvAppProvider.select(
        (s) =>
            !s.session.isDemoMode &&
            !s.session.isSoloMode &&
            s.session.status == PairingStatus.unpaired,
      ),
    );

    // When connected to a live Supabase backend before pairing completes
    // (and the user has not chosen to enter Solo mode), show the dedicated
    // mutual-pairing onboarding flow.
    if (showOnboarding) {
      return const OnboardingPairingScreen();
    }

    final adaptive = context.lvColors;
    final unreadReportCount = ref.watch(
      lvAppProvider.select((s) => s.unreadTimelineCount),
    );
    final showPermissionWizard = ref.watch(
      lvAppProvider.select(
        (s) =>
            !s.session.isDemoMode &&
            s.session.status == PairingStatus.active &&
            s.needsPermissionWizard,
      ),
    );

    final pages = [
      TickerMode(
        enabled: _tabIndex == 0,
        child: LiveMapScreen(
          enableNetworkTiles: widget.enableNetworkTiles,
          onOpenChat: () => _selectTab(1),
          onOpenSettings: _openSettings,
        ),
      ),
      TickerMode(
        enabled: _tabIndex == 1,
        child: const AutoReportChatScreen(),
      ),
      TickerMode(
        enabled: _tabIndex == 2,
        child: FootprintsScreen(enableNetworkTiles: widget.enableNetworkTiles),
      ),
      TickerMode(
        enabled: _tabIndex == 3,
        child: const PhoneReportScreen(),
      ),
    ];

    return Stack(
      children: [
        Scaffold(
          backgroundColor: adaptive.surfaceBg,
          body: IndexedStack(
            index: _tabIndex,
            children: pages,
          ),
          bottomNavigationBar: _FloatingPillDock(
            selectedIndex: _tabIndex,
            unreadReportCount: unreadReportCount,
            onSelect: _selectTab,
          ),
        ),

        // Post-pairing one-tap permission health wizard (real cloud mode)
        if (showPermissionWizard)
          const Positioned.fill(
            child: PermissionWizardScreen(isModal: true),
          ),
      ],
    );
  }
}

class _DockDestination {
  const _DockDestination({
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

class _FloatingPillDock extends StatelessWidget {
  const _FloatingPillDock({
    required this.selectedIndex,
    required this.unreadReportCount,
    required this.onSelect,
  });

  final int selectedIndex;
  final int unreadReportCount;
  final ValueChanged<int> onSelect;

  static const _destinations = [
    _DockDestination(
      label: '定位',
      icon: Icons.location_on_outlined,
      selectedIcon: Icons.location_on_rounded,
    ),
    _DockDestination(
      label: '报备',
      icon: Icons.chat_bubble_outline_rounded,
      selectedIcon: Icons.chat_bubble_rounded,
    ),
    _DockDestination(
      label: '足迹',
      icon: Icons.route_outlined,
      selectedIcon: Icons.route_rounded,
    ),
    _DockDestination(
      label: '手机报告',
      icon: Icons.phone_android_outlined,
      selectedIcon: Icons.phone_android_rounded,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return ColoredBox(
      key: const ValueKey('floating-pill-dock-outer'),
      color: adaptive.surfaceBg,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
          child: Container(
            key: const ValueKey('floating-pill-dock-bar'),
            height: 60,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: adaptive.card,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: adaptive.hairline,
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: (adaptive.isDark ? Colors.black : LvColors.charcoal)
                      .withValues(alpha: adaptive.isDark ? 0.28 : 0.05),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Row(
              children: [
                for (var i = 0; i < _destinations.length; i++)
                  Expanded(
                    child: _FloatingDockItem(
                      destination: _destinations[i],
                      selected: selectedIndex == i,
                      unreadCount: i == 1 ? unreadReportCount : 0,
                      onTap: () => onSelect(i),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FloatingDockItem extends StatelessWidget {
  const _FloatingDockItem({
    required this.destination,
    required this.selected,
    required this.unreadCount,
    required this.onTap,
  });

  final _DockDestination destination;
  final bool selected;
  final int unreadCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return Semantics(
      button: true,
      selected: selected,
      label: unreadCount > 0
          ? '${destination.label}，$unreadCount条未读'
          : destination.label,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          height: double.infinity,
          decoration: BoxDecoration(
            color: selected ? adaptive.limeTint : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            border: selected
                ? Border.all(
                    color: adaptive.limeText.withValues(
                      alpha: adaptive.isDark ? 0.28 : 0.18,
                    ),
                    width: 1,
                  )
                : null,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(
                    selected ? destination.selectedIcon : destination.icon,
                    size: 20,
                    color: selected
                        ? adaptive.limeText
                        : adaptive.textSecondary,
                  ),
                  if (unreadCount > 0)
                    Positioned(
                      top: -4,
                      right: -10,
                      child: Container(
                        key: const ValueKey('dock-unread-badge'),
                        constraints: const BoxConstraints(
                          minWidth: 16,
                          minHeight: 16,
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: LvColors.coral,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: adaptive.card,
                            width: 1.5,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          unreadCount > 99 ? '99+' : '$unreadCount',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                            height: 1.0,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                destination.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? adaptive.limeText : adaptive.textSecondary,
                  height: 1.15,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/models/lv_models.dart';
import 'core/state/lv_app_controller.dart';
import 'core/theme/lv_theme.dart';
import 'features/auth_pairing/onboarding_pairing_screen.dart';
import 'features/auth_pairing/permission_wizard_screen.dart';
import 'features/auto_report/auto_report_chat_screen.dart';
import 'features/emergency/emergency_overlay_screen.dart';
import 'features/footprints/footprints_screen.dart';
import 'features/map_live/live_map_screen.dart';
import 'features/phone_report/phone_report_screen.dart';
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
      darkTheme: LvTheme.lightTheme, // WAVE2A_MERGE: LvTheme.darkTheme
      themeMode: _resolveThemeMode(themePref),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [
        Locale('zh', 'CN'),
        Locale('en', 'US'),
      ],
      locale: const Locale('zh', 'CN'),
      home: LvHomeShell(enableNetworkTiles: enableNetworkTiles),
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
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
      ctrl.onAppResumed();
    }
  }

  void _selectTab(int idx) {
    if (idx < 0 || idx > 3) return;
    setState(() => _tabIndex = idx);
    ref.read(lvAppProvider.notifier).setActiveTabIndex(idx);
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            SettingsScreen(enableNetworkTiles: widget.enableNetworkTiles),
      ),
    );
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
          backgroundColor: LvColors.surfaceBg,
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

        // Full-screen emergency takeover whenever an incoming alert arrives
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
    return ColoredBox(
      color: LvColors.surfaceBg,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
          child: Container(
            height: 60,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: LvColors.cardWhite,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: LvColors.cardBorder,
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: LvColors.charcoal.withValues(alpha: 0.05),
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
            color: selected ? LvColors.limeSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            border: selected
                ? Border.all(
                    color: LvColors.limeDeep.withValues(alpha: 0.18),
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
                        ? LvColors.charcoal
                        : LvColors.textSecondary,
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
                            color: Colors.white,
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
                  color: selected ? LvColors.charcoal : LvColors.textSecondary,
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

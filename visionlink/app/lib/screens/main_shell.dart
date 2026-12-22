import 'package:flutter/material.dart';

import '../app_state.dart';
import '../theme.dart';
import '../translator.dart';
import '../visionlink_link.dart';
import '../widgets.dart';
import 'glasses_screen.dart';
import 'history_screen.dart';
import 'settings_screen.dart';
import 'sign_screen.dart';

/// The four tabs: Live (sign language, like the Capstone prototype), History,
/// Glasses and Settings.
class MainShell extends StatefulWidget {
  const MainShell({
    super.key,
    required this.link,
    required this.prefs,
    required this.history,
    required this.languages,
  });

  final VisionLinkLink link;
  final AppPrefs prefs;
  final HistoryStore history;
  final TranslationSettings languages;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  static const _liveTab = 0;
  static const _glassesTab = 2;
  int _tab = _liveTab;

  /// Bumped to ask the Live tab to use the glasses camera.
  final _useGlassesRequests = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    widget.link.addListener(_rememberConnection);
    // Reconnect to the glasses used last time, without a tap.
    if (widget.prefs.autoConnect) widget.link.connect();
  }

  @override
  void dispose() {
    widget.link.removeListener(_rememberConnection);
    _useGlassesRequests.dispose();
    super.dispose();
  }

  void _rememberConnection() {
    if (widget.link.isConnected) widget.prefs.setAutoConnect(true);
  }

  /// From the Glasses tab: go to Live and read signs through the glasses.
  void _readSignsWithGlasses() {
    setState(() => _tab = _liveTab);
    _useGlassesRequests.value++;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          // The camera only runs while the Live tab is showing.
          SignScreen(
            link: widget.link,
            prefs: widget.prefs,
            history: widget.history,
            embedded: true,
            active: _tab == _liveTab,
            onOpenGlasses: () => setState(() => _tab = _glassesTab),
            useGlassesRequests: _useGlassesRequests,
          ),
          HistoryScreen(link: widget.link, prefs: widget.prefs, history: widget.history),
          GlassesScreen(
            link: widget.link,
            prefs: widget.prefs,
            history: widget.history,
            languages: widget.languages,
            onReadSigns: _readSignsWithGlasses,
          ),
          SettingsScreen(prefs: widget.prefs, history: widget.history),
        ],
      ),
      bottomNavigationBar: DecoratedBox(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: VL.divider)),
        ),
        child: NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: (i) => setState(() => _tab = i),
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          destinations: const [
            NavigationDestination(icon: Icon(Icons.sign_language_outlined), label: 'Live'),
            NavigationDestination(icon: Icon(Icons.history), label: 'History'),
            NavigationDestination(icon: GlassesIcon(), label: 'Glasses'),
            NavigationDestination(icon: Icon(Icons.settings_outlined), label: 'Settings'),
          ],
        ),
      ),
    );
  }
}

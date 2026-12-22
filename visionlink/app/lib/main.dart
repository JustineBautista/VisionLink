import 'package:flutter/material.dart';

import 'app_state.dart';
import 'intro/intro_screen.dart';
import 'screens/main_shell.dart';
import 'screens/sign_screen.dart';
import 'theme.dart';
import 'translator.dart';
import 'visionlink_link.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = AppPrefs();
  await prefs.load();
  final history = HistoryStore(prefs);
  await history.load();
  final languages = TranslationSettings();
  await languages.load();
  runApp(VisionLinkApp(prefs: prefs, history: history, languages: languages));
}

class VisionLinkApp extends StatefulWidget {
  const VisionLinkApp({
    super.key,
    required this.prefs,
    required this.history,
    required this.languages,
  });

  final AppPrefs prefs;
  final HistoryStore history;
  final TranslationSettings languages;

  @override
  State<VisionLinkApp> createState() => _VisionLinkAppState();
}

class _VisionLinkAppState extends State<VisionLinkApp> {
  final _link = VisionLinkLink();

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Vision Link',
      debugShowCheckedModeBanner: false,
      theme: visionLinkTheme(),
      navigatorObservers: [pageRouteObserver],
      home: IntroScreen(
        next: (_) => MainShell(
          link: _link,
          prefs: widget.prefs,
          history: widget.history,
          languages: widget.languages,
        ),
      ),
    );
  }
}

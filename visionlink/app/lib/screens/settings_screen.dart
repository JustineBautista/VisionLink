import 'package:flutter/material.dart';

import '../app_state.dart';
import '../theme.dart';
import '../widgets.dart';

/// Phone-side settings: speech, captions and history.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.prefs,
    required this.history,
  });

  final AppPrefs prefs;
  final HistoryStore history;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Future<void> _setSaveHistory(bool value) async {
    await widget.prefs.setSaveHistory(value);
    await widget.history.save();
  }

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Clear history?', style: displayFont(size: 20)),
        content: Text(
          'This deletes every saved translation and reply from this phone.',
          style: bodyFont(size: 14, color: VL.muted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            style: TextButton.styleFrom(foregroundColor: VL.text),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: VL.danger),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok == true) await widget.history.clear();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.prefs, widget.history]),
      builder: (context, _) {
        final prefs = widget.prefs;
        return SafeArea(
          bottom: false,
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              const PageHeader('Settings'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SectionLabel('Speech'),
                    Panel(children: [
                      SettingRow(
                        label: 'Say each letter',
                        subtitle: 'Glasses say every letter as it is added',
                        onTap: () => prefs.setSpeakLetters(!prefs.speakLetters),
                        trailing:
                            Switch(value: prefs.speakLetters, onChanged: prefs.setSpeakLetters),
                      ),
                      SettingRow(
                        label: 'Auto speak aloud',
                        subtitle: 'Glasses say each finished word',
                        onTap: () => prefs.setAutoSpeak(!prefs.autoSpeak),
                        trailing: Switch(value: prefs.autoSpeak, onChanged: prefs.setAutoSpeak),
                      ),
                    ]),
                    const SectionLabel('Display'),
                    Panel(
                      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text('Caption size', style: bodyFont()),
                            const SizedBox(height: 12),
                            ChoiceRow<CaptionSize>(
                              options: CaptionSize.values,
                              selected: prefs.captionSize,
                              label: (s) => s.label,
                              fontSize: (s) => s.sampleSize,
                              onSelected: prefs.setCaptionSize,
                              expand: true,
                              radius: 12,
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SectionLabel('Privacy'),
                    Panel(children: [
                      SettingRow(
                        label: 'Save conversation history',
                        subtitle: 'Kept on this phone only',
                        onTap: () => _setSaveHistory(!prefs.saveHistory),
                        trailing: Switch(
                          value: prefs.saveHistory,
                          onChanged: _setSaveHistory,
                        ),
                      ),
                      SettingRow(
                        label: 'Clear history',
                        color: VL.danger,
                        onTap: widget.history.entries.isEmpty ? null : _confirmClear,
                      ),
                    ]),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

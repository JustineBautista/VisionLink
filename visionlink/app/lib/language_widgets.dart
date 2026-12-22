import 'package:flutter/material.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import 'theme.dart';
import 'translator.dart';
import 'widgets.dart';

/// Opens a searchable list of languages and returns the one picked, if any.
Future<TranslateLanguage?> pickLanguage(
  BuildContext context, {
  required String title,
  TranslateLanguage? selected,
}) =>
    showModalBottomSheet<TranslateLanguage>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _LanguageSheet(title: title, selected: selected),
    );

/// The language bar wired to [TranslationSettings]: pick either side or swap.
class TranslationLanguageBar extends StatelessWidget {
  const TranslationLanguageBar(
      {super.key, required this.languages, this.onSwap, this.compact = false});

  final TranslationSettings languages;

  /// Runs instead of a plain swap, e.g. to move the result into the input.
  final VoidCallback? onSwap;
  final bool compact;

  Future<void> _pick(BuildContext context, {required bool source}) async {
    final current = source ? languages.source : languages.target;
    final picked = await pickLanguage(
      context,
      title: source ? 'Translate from' : 'Translate to',
      selected: current,
    );
    if (picked == null || picked == current) return;
    await (source ? languages.setSource(picked) : languages.setTarget(picked));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: languages,
      builder: (context, _) {
        if (!languages.loaded) return const SizedBox(height: 60);
        final bar = LanguageBar(
          source: languages.source!,
          target: languages.target!,
          onPickSource: () => _pick(context, source: true),
          onPickTarget: () => _pick(context, source: false),
          onSwap: onSwap ?? languages.swap,
        );
        if (languages.source != languages.target) return bar;
        // Same language on both sides would show the text unchanged.
        return Column(mainAxisSize: MainAxisSize.min, children: [
          bar,
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: VL.dangerSurface,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              'Both sides are ${languageName(languages.target!)}. Tap a language to change it.',
              textAlign: TextAlign.center,
              style: bodyFont(size: 12, color: VL.danger),
            ),
          ),
        ]);
      },
    );
  }
}

/// "English  ⇄  Spanish": tap a language to change it, or swap them.
class LanguageBar extends StatelessWidget {
  const LanguageBar({
    super.key,
    required this.source,
    required this.target,
    required this.onPickSource,
    required this.onPickTarget,
    required this.onSwap,
  });

  final TranslateLanguage source;
  final TranslateLanguage target;
  final VoidCallback onPickSource;
  final VoidCallback onPickTarget;
  final VoidCallback onSwap;

  @override
  Widget build(BuildContext context) {
    return Panel(
      radius: 20,
      bordered: true,
      padding: const EdgeInsets.all(6),
      children: [
        Row(children: [
          Expanded(
            child: _LanguageButton(
                label: languageName(source), hint: 'Translate from', onTap: onPickSource),
          ),
          IconButton(
            onPressed: onSwap,
            tooltip: 'Swap languages',
            icon: const Icon(Icons.swap_horiz_rounded, color: VL.accent),
          ),
          Expanded(
            child: _LanguageButton(
                label: languageName(target), hint: 'Translate to', onTap: onPickTarget),
          ),
        ]),
      ],
    );
  }
}

class _LanguageButton extends StatelessWidget {
  const _LanguageButton({required this.label, required this.hint, required this.onTap});

  final String label;
  final String hint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '$hint: $label',
      excludeSemantics: true,
      child: Material(
        color: VL.background,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Flexible(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: bodyFont(weight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 2),
                const Icon(Icons.expand_more, size: 18, color: VL.muted),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class DownloadPrompt extends StatelessWidget {
  const DownloadPrompt({super.key, required this.downloading, required this.onDownload});

  final bool downloading;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    return Panel(
      radius: 20,
      padding: const EdgeInsets.all(14),
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.cloud_download_outlined, size: 20, color: VL.lavender),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'These languages need a one-time download (about 30 MB each). '
                  'After that, translation works offline.',
                  style: bodyFont(size: 14, height: 1.4),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: downloading ? null : onDownload,
              icon: downloading
                  ? const SizedBox.square(
                      dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.download, size: 18),
              label: Text(downloading ? 'Downloading…' : 'Download language packs'),
            ),
          ],
        ),
      ],
    );
  }
}

/// Searchable list of every supported language.
class _LanguageSheet extends StatefulWidget {
  const _LanguageSheet({required this.title, required this.selected});

  final String title;
  final TranslateLanguage? selected;

  @override
  State<_LanguageSheet> createState() => _LanguageSheetState();
}

class _LanguageSheetState extends State<_LanguageSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final matches = [
      for (final l in sortedLanguages)
        if (q.isEmpty || l.name.contains(q) || l.bcpCode.toLowerCase() == q) l,
    ];
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (context, scroll) => Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(widget.title, style: displayFont(size: 20)),
            const SizedBox(height: 12),
            TextField(
              autofocus: false,
              onChanged: (v) => setState(() => _query = v),
              style: bodyFont(),
              decoration: const InputDecoration(
                hintText: 'Search languages',
                prefixIcon: Icon(Icons.search, color: VL.muted),
                fillColor: VL.background,
              ),
            ),
          ]),
        ),
        Expanded(
          child: matches.isEmpty
              ? Center(
                  child: Text('No language matches', style: bodyFont(color: VL.muted)),
                )
              : ListView.builder(
                  controller: scroll,
                  itemCount: matches.length,
                  itemBuilder: (context, i) {
                    final l = matches[i];
                    final on = l == widget.selected;
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                      title: Text(
                        languageName(l),
                        style: bodyFont(
                          weight: on ? FontWeight.w600 : FontWeight.w400,
                          color: on ? VL.accent : VL.text,
                        ),
                      ),
                      trailing: on ? const Icon(Icons.check, color: VL.accent) : null,
                      selected: on,
                      onTap: () => Navigator.pop(context, l),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}

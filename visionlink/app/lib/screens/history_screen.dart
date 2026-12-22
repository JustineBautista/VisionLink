import 'package:flutter/material.dart';

import '../app_state.dart';
import '../theme.dart';
import '../visionlink_link.dart';
import '../widgets.dart';

enum _Filter {
  all('All'),
  translations('Read & translated'),
  replies('You said');

  const _Filter(this.label);
  final String label;
}

/// Past translations and replies, newest first, grouped by day.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({
    super.key,
    required this.link,
    required this.prefs,
    required this.history,
  });

  final VisionLinkLink link;
  final AppPrefs prefs;
  final HistoryStore history;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  String _query = '';
  _Filter _filter = _Filter.all;

  bool _matches(HistoryEntry e) {
    final kindOk = switch (_filter) {
      _Filter.all => true,
      _Filter.translations => e.kind == EntryKind.translation,
      _Filter.replies => e.kind == EntryKind.reply,
    };
    if (!kindOk) return false;
    final q = _query.trim().toLowerCase();
    return q.isEmpty ||
        e.text.toLowerCase().contains(q) ||
        (e.original?.toLowerCase().contains(q) ?? false);
  }

  void _showEntry(HistoryEntry entry) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => _EntrySheet(
        entry: entry,
        link: widget.link,
        onDelete: () {
          Navigator.pop(sheetContext);
          widget.history.remove(entry);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.history, widget.prefs]),
      builder: (context, _) {
        final all = widget.history.entries;
        final shown = all.reversed.where(_matches).toList();

        final rows = <Widget>[];
        String? day;
        for (final e in shown) {
          final label = dayLabel(context, e.at);
          if (label != day) {
            day = label;
            rows.add(SectionLabel(label));
          }
          rows.add(Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _EntryCard(entry: e, onTap: () => _showEntry(e)),
          ));
        }

        return SafeArea(
          bottom: false,
          child: Column(children: [
            const PageHeader('History'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(children: [
                TextField(
                  onChanged: (v) => setState(() => _query = v),
                  style: bodyFont(),
                  textInputAction: TextInputAction.search,
                  decoration: const InputDecoration(
                    hintText: 'Search conversations',
                    prefixIcon: Icon(Icons.search, color: VL.muted, size: 20),
                  ),
                ),
                const SizedBox(height: 14),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: ChoiceRow<_Filter>(
                    options: _Filter.values,
                    selected: _filter,
                    label: (f) => f.label,
                    onSelected: (f) => setState(() => _filter = f),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 4),
            Expanded(
              child: shown.isEmpty
                  ? _Empty(
                      hasAny: all.isNotEmpty,
                      saving: widget.prefs.saveHistory,
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                      children: rows,
                    ),
            ),
          ]),
        );
      },
    );
  }
}

class _EntryCard extends StatelessWidget {
  const _EntryCard({required this.entry, required this.onTap});

  final HistoryEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isReply = entry.kind == EntryKind.reply;
    final kind = entry.label;
    const shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(20)),
      side: BorderSide(color: VL.border),
    );
    return Material(
      color: isReply ? VL.replyBar : VL.surface,
      shape: isReply ? shape.copyWith(side: const BorderSide(color: VL.replyBorder)) : shape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(
                  child: Text(
                    kind,
                    style: bodyFont(size: 12, color: isReply ? VL.lavender : VL.muted),
                  ),
                ),
                Text(clockTime(context, entry.at), style: bodyFont(size: 12, color: VL.muted)),
              ]),
              const SizedBox(height: 6),
              Text(
                entry.text,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: bodyFont(size: 16, weight: FontWeight.w500, height: 1.35),
              ),
              if (entry.original != null && entry.original!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  entry.original!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: bodyFont(size: 13, color: VL.muted),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _EntrySheet extends StatelessWidget {
  const _EntrySheet({required this.entry, required this.link, required this.onDelete});

  final HistoryEntry entry;
  final VisionLinkLink link;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${dayLabel(context, entry.at)} · ${clockTime(context, entry.at)}',
                style: bodyFont(size: 12, color: VL.muted),
              ),
              const SizedBox(height: 8),
              SelectableText(entry.text, style: displayFont(size: 24, height: 1.25)),
              if (entry.original != null && entry.original!.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text('Original', style: bodyFont(size: 12, color: VL.muted)),
                const SizedBox(height: 4),
                SelectableText(entry.original!, style: bodyFont(size: 15, color: VL.muted)),
              ],
              const SizedBox(height: 24),
              ListenableBuilder(
                listenable: link,
                builder: (context, _) => FilledButton.icon(
                  onPressed: link.isConnected
                      ? () => runWithToast(
                            context,
                            () => link.send({
                              'type': 'speak',
                              'text': entry.text,
                              if (entry.voice != null) 'voice': entry.voice,
                            }),
                          )
                      : null,
                  icon: const Icon(Icons.volume_up_outlined, size: 18),
                  label: Text(link.isConnected ? 'Speak on glasses' : 'Connect glasses to speak'),
                ),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: onDelete,
                style: TextButton.styleFrom(
                  foregroundColor: VL.danger,
                  minimumSize: const Size(0, 48),
                ),
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('Delete'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.hasAny, required this.saving});

  final bool hasAny;
  final bool saving;

  @override
  Widget build(BuildContext context) {
    final (title, body) = hasAny
        ? ('No matches', 'Try a different word or filter.')
        : (
            'No conversations yet',
            saving
                ? 'Translations from the camera and replies you send will appear here.'
                : 'Saving history is off in Settings, so this list clears when the app closes.',
          );
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.history, size: 40, color: VL.border),
          const SizedBox(height: 12),
          Text(title, style: displayFont(size: 18)),
          const SizedBox(height: 6),
          Text(body, textAlign: TextAlign.center, style: bodyFont(size: 14, color: VL.muted)),
        ]),
      ),
    );
  }
}

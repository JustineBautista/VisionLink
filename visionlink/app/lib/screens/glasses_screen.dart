import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../theme.dart';
import '../translator.dart';
import '../visionlink_link.dart';
import '../widgets.dart';
import 'camera_screen.dart';

/// Connecting to the glasses, the camera, and the glasses' own sound settings.
class GlassesScreen extends StatefulWidget {
  const GlassesScreen({
    super.key,
    required this.link,
    required this.prefs,
    required this.history,
    required this.languages,
    this.onReadSigns,
  });

  /// Goes to the Live tab and reads signs through the glasses camera.
  final VoidCallback? onReadSigns;

  final VisionLinkLink link;
  final AppPrefs prefs;
  final HistoryStore history;
  final TranslationSettings languages;

  @override
  State<GlassesScreen> createState() => _GlassesScreenState();
}

class _GlassesScreenState extends State<GlassesScreen> {
  // Values being dragged; otherwise the glasses' own settings are shown.
  double? _volumeDraft;
  double? _speedDraft;

  Map<String, dynamic> get _settings => widget.link.settings;
  double get _volume => _volumeDraft ?? ((_settings['volume'] ?? 70) as num).toDouble();
  double get _speed => _speedDraft ?? ((_settings['speed'] ?? 160) as num).toDouble();

  Future<void> _save({double? volume, double? speed}) async {
    await runWithToast(
      context,
      () => widget.link.request({
        'type': 'set_settings',
        'settings': {
          'volume': (volume ?? _volume).round(),
          'speed': (speed ?? _speed).round(),
          // The glasses always speak English; no language to choose.
          'voice': 'en',
        },
      }, 'settings'),
      success: 'Saved on the glasses',
    );
    if (mounted) {
      setState(() {
        _volumeDraft = null;
        _speedDraft = null;
      });
    }
  }

  /// Asks for a letter or word and has the glasses say it (to test the
  /// speakers with exactly the sound you want).
  Future<void> _saySomething() async {
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Say something', style: displayFont(size: 20)),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(hintText: 'A letter or a word'),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            style: TextButton.styleFrom(foregroundColor: VL.text),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Say it'),
          ),
        ],
      ),
    );
    controller.dispose();
    final say = text?.trim() ?? '';
    if (say.isEmpty || !mounted) return;
    await runWithToast(
      context,
      () => widget.link.request(
        {'type': 'speak', 'text': say, 'id': 'say-something'},
        'done',
        timeout: const Duration(seconds: 20),
      ),
      success: 'Played “$say” on the glasses',
    );
  }

  void _openCamera() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CameraScreen(
          link: widget.link,
          prefs: widget.prefs,
          history: widget.history,
          languages: widget.languages,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.link,
      builder: (context, _) {
        final link = widget.link;
        final connected = link.isConnected;
        return SafeArea(
          bottom: false,
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              const PageHeader('Glasses'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _DeviceCard(link: link),
                    if (connected && widget.onReadSigns != null) ...[
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: widget.onReadSigns,
                        style: FilledButton.styleFrom(minimumSize: const Size(0, 56)),
                        icon: const Icon(Icons.sign_language_outlined),
                        label: const Text('Read signs with the glasses'),
                      ),
                    ],
                    const SectionLabel('Controls'),
                    Panel(children: [
                      SettingRow(
                        label: 'Test the speakers',
                        subtitle: connected
                            ? 'The glasses say “Hello from VisionLink”'
                            : 'Connect to your glasses first',
                        onTap: connected
                            // Waits for the glasses to finish speaking, so the
                            // result (or the Pi's error) shows on the phone.
                            ? () => runWithToast(
                                  context,
                                  () => link.request(
                                    {
                                      'type': 'speak',
                                      'text': 'Hello from VisionLink',
                                      'id': 'speaker-test',
                                    },
                                    'done',
                                    timeout: const Duration(seconds: 20),
                                  ),
                                  success: 'Played on the glasses',
                                )
                            : null,
                        trailing: Icon(
                          Icons.volume_up_outlined,
                          color: connected ? VL.muted : VL.border,
                        ),
                      ),
                      SettingRow(
                        label: 'Say something',
                        subtitle: connected
                            ? 'Type a letter or word for the glasses to say'
                            : 'Connect to your glasses first',
                        onTap: connected ? _saySomething : null,
                        trailing: Icon(
                          Icons.keyboard_outlined,
                          color: connected ? VL.muted : VL.border,
                        ),
                      ),
                      SettingRow(
                        label: 'Glasses camera',
                        subtitle: connected
                            ? 'See what the glasses see and read the text in front of you'
                            : 'Connect to your glasses first',
                        onTap: connected ? _openCamera : null,
                        trailing: Icon(
                          Icons.chevron_right,
                          color: connected ? VL.muted : VL.border,
                        ),
                      ),
                    ]),
                    if (link.hotspotSsid != null) ...[
                      const SectionLabel('Glasses Wi-Fi'),
                      Panel(children: [
                        SettingRow(
                          label: link.hotspotSsid!,
                          subtitle: 'Password: ${link.hotspotPassword ?? '—'}\n'
                              'Join this from a laptop to update the glasses (address 10.42.0.1). '
                              'It is on only while the glasses camera is open.',
                          onTap: () {
                            Clipboard.setData(ClipboardData(text: link.hotspotPassword ?? ''));
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Password copied')),
                            );
                          },
                          trailing: const Icon(Icons.copy, color: VL.muted),
                        ),
                      ]),
                    ],
                    const SectionLabel('Sound'),
                    Panel(
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
                      children: [_soundControls(connected)],
                    ),
                    if (connected) ...[
                      const SizedBox(height: 20),
                      OutlinedButton(
                        onPressed: () {
                          // Chosen on purpose, so don't reconnect next time.
                          widget.prefs.setAutoConnect(false);
                          link.disconnect();
                        },
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 52),
                          foregroundColor: VL.danger,
                          side: const BorderSide(color: VL.dangerBorder),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(18),
                          ),
                        ),
                        child: const Text('Disconnect glasses'),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _soundControls(bool connected) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!connected) ...[
          const InfoBanner(
            icon: Icons.bluetooth_disabled,
            message: 'Connect to the glasses to change these.',
            color: VL.muted,
          ),
          const SizedBox(height: 8),
        ],
        _SliderLabel(label: 'Volume', value: '${_volume.round()}'),
        Slider(
          value: _volume.clamp(0, 100),
          min: 0,
          max: 100,
          divisions: 20,
          label: '${_volume.round()}',
          onChanged: connected ? (v) => setState(() => _volumeDraft = v) : null,
          onChangeEnd: (v) => _save(volume: v),
        ),
        _SliderLabel(label: 'Speaking speed', value: '${_speed.round()} wpm'),
        Slider(
          value: _speed.clamp(80, 300),
          min: 80,
          max: 300,
          divisions: 22,
          label: '${_speed.round()} wpm',
          onChanged: connected ? (v) => setState(() => _speedDraft = v) : null,
          onChangeEnd: (v) => _save(speed: v),
        ),
      ],
    );
  }
}

class _DeviceCard extends StatelessWidget {
  const _DeviceCard({required this.link});

  final VisionLinkLink link;

  @override
  Widget build(BuildContext context) {
    final busy = link.state == LinkState.scanning || link.state == LinkState.connecting;
    final (status, dot) = switch (link.state) {
      LinkState.connected => ('Connected via Bluetooth', VL.accent),
      LinkState.scanning => ('Looking for your glasses…', VL.lavender),
      LinkState.connecting => ('Connecting…', VL.lavender),
      LinkState.disconnected =>
        link.reconnecting ? ('Connection lost, reconnecting…', VL.lavender) : ('Not connected', VL.muted),
    };
    final settings = link.settings;

    return Panel(
      radius: 28,
      bordered: true,
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
      children: [
        Column(children: [
          Container(
            width: 200,
            height: 110,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: VL.background,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: VL.border),
            ),
            child: GlassesArt(color: link.isConnected ? VL.accent : VL.muted),
          ),
          const SizedBox(height: 16),
          Text('Vision Link Glasses', style: displayFont(size: 20)),
          const SizedBox(height: 4),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            StatusDot(color: dot),
            const SizedBox(width: 8),
            Text(status, style: bodyFont(size: 13, color: dot)),
          ]),
          if (link.error != null) ...[
            const SizedBox(height: 16),
            InfoBanner(
              icon: Icons.error_outline,
              message: link.error!,
              color: VL.danger,
              background: VL.dangerSurface,
            ),
          ],
          const SizedBox(height: 16),
          if (link.isConnected &&
              (link.batteryPercent ?? 100) <= lowBatteryPercent &&
              link.batteryCharging != true) ...[
            InfoBanner(
              icon: Icons.battery_alert,
              message: 'Glasses battery is low (${link.batteryPercent}%). Charge them soon.',
              color: VL.danger,
              background: VL.dangerSurface,
            ),
            const SizedBox(height: 12),
          ],
          if (link.isConnected)
            Row(children: [
              Expanded(child: _Stat(label: 'Volume', value: '${settings['volume'] ?? '—'}')),
              const SizedBox(width: 10),
              Expanded(child: _Stat(label: 'Speed', value: '${settings['speed'] ?? '—'}')),
              const SizedBox(width: 10),
              Expanded(child: _BatteryStat(link: link)),
            ])
          else if (busy)
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: const LinearProgressIndicator(minHeight: 6),
            )
          else ...[
            Text(
              'Switch on your glasses and keep them nearby.',
              textAlign: TextAlign.center,
              style: bodyFont(size: 14, color: VL.muted),
            ),
            const SizedBox(height: 14),
            if (link.needsLocation) ...[
              // Opens Location settings; connects by itself once it's on.
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: link.turnOnLocation,
                  icon: const Icon(Icons.location_on_outlined, size: 18),
                  label: const Text('Turn on Location'),
                ),
              ),
              const SizedBox(height: 6),
              TextButton(onPressed: link.connect, child: const Text('Try again')),
            ] else
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: link.connect,
                  icon: const Icon(Icons.bluetooth, size: 18),
                  label: const Text('Connect'),
                ),
              ),
          ],
        ]),
      ],
    );
  }
}

/// The glasses' battery: percent with a battery icon, red when low.
class _BatteryStat extends StatelessWidget {
  const _BatteryStat({required this.link});

  final VisionLinkLink link;

  @override
  Widget build(BuildContext context) {
    final percent = link.batteryPercent;
    final charging = link.batteryCharging;
    return _Stat(
      label: charging == true ? 'Charging' : 'Battery',
      value: percent == null ? '—' : '$percent%',
      icon: percent == null ? null : batteryIcon(percent, charging: charging),
      color: batteryColor(percent, charging: charging),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value, this.icon, this.color = VL.text});

  final String label;
  final String value;
  final IconData? icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: VL.background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: bodyFont(size: 11, color: VL.muted)),
          const SizedBox(height: 4),
          Row(children: [
            if (icon != null) ...[
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 2),
            ],
            Flexible(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: displayFont(size: 18, color: color),
              ),
            ),
          ]),
        ],
      ),
    );
  }
}

class _SliderLabel extends StatelessWidget {
  const _SliderLabel({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(children: [
        Expanded(child: Text(label, style: bodyFont())),
        Text(value, style: bodyFont(size: 14, weight: FontWeight.w600, color: VL.accent)),
      ]),
    );
  }
}

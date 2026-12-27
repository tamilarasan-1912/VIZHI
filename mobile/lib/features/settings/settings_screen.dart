import 'package:adaptive_scheduler/adaptive_scheduler.dart';
import 'package:contracts/contracts.dart';
import 'package:diagnostics/diagnostics.dart';
import 'package:flutter/material.dart';
import 'package:localization/localization.dart';
import 'package:storage/storage.dart';
import '../../data/services/native_platform_bridge.dart';

class SettingsScreen extends StatefulWidget {
  final VizhiUserSettings settings;
  final RuntimeDiagnostics diagnostics;
  final ValueChanged<VizhiUserSettings> onChanged;
  final Future<void> Function() onClearData;

  const SettingsScreen({
    super.key,
    required this.settings,
    required this.diagnostics,
    required this.onChanged,
    required this.onClearData,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final NativePlatformBridge _bridge = NativePlatformBridge();
  late VizhiUserSettings _current;
  DeviceCapabilities? _caps;
  DeviceProfile _profile = DeviceProfile.balanced;

  VizhiStrings get _str =>
      VizhiStrings(VizhiLanguage.fromCode(_current.languageCode));

  @override
  void initState() {
    super.initState();
    _current = widget.settings;
    _loadCaps();
  }

  Future<void> _loadCaps() async {
    final DeviceCapabilities c = await _bridge.getDeviceCapabilities();
    final AdaptiveTaskScheduler sched = AdaptiveTaskScheduler();
    final DeviceProfile p = sched.selectProfile(c);
    if (!mounted) return;
    setState(() {
      _caps = c;
      _profile = p;
    });
  }

  void _update(VizhiUserSettings next) {
    setState(() => _current = next);
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final int? p50 = widget.diagnostics.p50Ms;
    final int? p95 = widget.diagnostics.p95Ms;
    return Scaffold(
      appBar: AppBar(title: Text(_str.settingsTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Text(
            _str.languageHeading,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            segments: const <ButtonSegment<String>>[
              ButtonSegment<String>(value: 'en', label: Text('English')),
              ButtonSegment<String>(value: 'ta', label: Text('தமிழ்')),
            ],
            selected: <String>{_current.languageCode},
            onSelectionChanged: (Set<String> s) {
              _update(_current.copyWith(languageCode: s.first));
            },
          ),
          const SizedBox(height: 16),
          SwitchListTile(
            title: Text(_str.hapticsToggle),
            value: _current.hapticsEnabled,
            onChanged: (bool v) => _update(_current.copyWith(hapticsEnabled: v)),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    _str.adaptiveHeading,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                  const SizedBox(height: 6),
                  Text('Profile: ${_profile.name.toUpperCase()}'),
                  if (_caps != null) ...<Widget>[
                    Text('RAM: ${_caps!.availableMemoryMb} MB / ${_caps!.totalMemoryMb} MB'),
                    Text('Thermal: ${_caps!.thermalStatus}'),
                    Text('Gyroscope: ${_caps!.hasGyroscope ? "Available" : "Unavailable"}'),
                    Text('Accelerometer: ${_caps!.hasAccelerometer ? "Available" : "Unavailable"}'),
                    Text('On-Device OS Speech: ${_caps!.onDeviceSpeechAvailable ? "Available" : "Unavailable"}'),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    _str.diagnosticsHeading,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    p50 == null
                        ? 'No frames measured yet.'
                        : 'p50: ${p50}ms | p95: ${p95}ms (${widget.diagnostics.sampleCount} samples)',
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(_str.privacyNotice),
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton(
            onPressed: () async {
              await widget.onClearData();
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(_str.dataCleared)),
              );
            },
            child: Text(_str.clearData),
          ),
        ],
      ),
    );
  }
}

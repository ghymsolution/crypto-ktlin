import 'dart:convert';
import 'package:flutter/material.dart';
import 'scanner.dart';
import 'service.dart';

class Settings extends StatefulWidget {
  const Settings({super.key});
  @override
  State<Settings> createState() => _SettingsState();
}

class _SettingsState extends State<Settings> {
  // key: label, min, max, integer
  static const fields = {
    'vel': ('Volume velocity (x)', 0.1, 1000, false),
    'change': ('Minimum price change (%)', 0, 100, false),
    'pause': ('Scan pause (seconds)', 10, 3600, true),
    'markets': ('Number of markets', 10, 200, true),
    'minVolume': ('Minimum 24h volume (USDT)', 0, 1e12, false),
    'limit': ('Signal history limit', 1, 500, true),
  };
  final _c = {for (final k in fields.keys) k: TextEditingController()};
  Map<String, dynamic>? _cfg;
  String? _error;

  void _fill(Map<String, dynamic> v) => setState(() {
        _cfg = {...v};
        _error = null;
        for (final k in fields.keys) {
          _c[k]!.text = '${v[k]}';
        }
      });

  @override
  void initState() {
    super.initState();
    readCfg().then((v) {
      if (mounted) _fill(v);
    });
  }

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    for (final e in fields.entries) {
      final (label, lo, hi, whole) = e.value;
      final n = num.tryParse(_c[e.key]!.text.trim().replaceAll(',', '.'));
      if (n == null || n < lo || n > hi || (whole && n is! int)) {
        setState(() => _error = '$label: $lo to $hi');
        return;
      }
      _cfg![e.key] = n;
    }
    final before = await readCfg();
    if (before['sort'] != _cfg!['sort']) await write('sort', _cfg!['sort']);
    await write('cfg', jsonEncode(_cfg));
    if (mounted) Navigator.pop(context);
  }

  Widget _drop(String key, String label, Map<String, String> items) => ListTile(
        title: Text(label),
        trailing: DropdownButton<String>(
          value: _cfg![key],
          items: [for (final e in items.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
          onChanged: (v) => setState(() => _cfg![key] = v),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: _cfg == null
            ? const SizedBox()
            : ListView(padding: const EdgeInsets.all(16), children: [
                for (final e in fields.entries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextField(
                        controller: _c[e.key],
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(labelText: e.value.$1, border: const OutlineInputBorder())),
                  ),
                _drop('tf', 'Timeframe', const {'1m': '1 minute', '5m': '5 minutes'}),
                _drop('sort', 'Default sort', const {
                  'vel': 'Velocity', 'high': 'Change high', 'low': 'Change low', 'oi': 'OI change', 'new': 'Latest'
                }),
                SwitchListTile(
                    title: const Text('Notifications'),
                    value: _cfg!['notify'],
                    onChanged: (v) => setState(() => _cfg!['notify'] = v)),
                if (_error != null) Text(_error!, style: const TextStyle(color: Color(0xFFF6465D))),
                FilledButton(onPressed: _save, child: const Text('Save')),
                TextButton(onPressed: () => _fill(defaults), child: const Text('Restore defaults')),
              ]),
      );
}

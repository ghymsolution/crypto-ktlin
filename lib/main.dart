import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:url_launcher/url_launcher.dart';
import 'chart.dart';
import 'service.dart';
import 'settings.dart';

const bg = Color(0xFF181A20), cardColor = Color(0xFF24272D), yellow = Color(0xFFF0B90B);
const green = Color(0xFF0ECB81), red = Color(0xFFF6465D);
const text = Color(0xFFEAECEF), muted = Color(0xFF848E9C);
const sorts = {
  'vel': 'Velocity', 'high': 'Change: high', 'low': 'Change: low', 'oi': 'OI change', 'new': 'Latest'
};

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterForegroundTask.initCommunicationPort();
  runApp(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: const ColorScheme.dark(
          primary: yellow, onPrimary: bg, surface: bg, onSurface: text, onSurfaceVariant: muted),
      scaffoldBackgroundColor: bg,
      appBarTheme: const AppBarTheme(backgroundColor: bg),
    ),
    home: const Home(),
  ));
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  List _signals = [];
  String? _openId; // only one card has a live chart
  final _removed = <String>{};
  bool _running = false, _toggling = false;
  String _sort = 'vel', _filter = 'all', _markets = '0', _last = '--', _error = '', _state = '';

  @override
  void initState() {
    super.initState();
    FlutterForegroundTask.addTaskDataCallback(_onData);
    FlutterForegroundTask.init(
      androidNotificationOptions:
          AndroidNotificationOptions(channelId: 'service', channelName: 'Scanner'),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(
          eventAction: ForegroundTaskEventAction.repeat(1000),
          allowWakeLock: true,
          allowWifiLock: true),
    );
    _start();
  }

  Future<void> _start() async {
    _sort = await read('sort') ?? (await readCfg())['sort'];
    _filter = await read('filter') ?? 'all';
    await _load();
    final notes = FlutterLocalNotificationsPlugin();
    await notes.initialize(
        const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
        onDidReceiveNotificationResponse: (r) => _open(r.payload));
    final launch = await notes.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp ?? false) _open(launch!.notificationResponse?.payload);
  }

  Future<void> _load() async {
    final s = await readSignals();
    final m = await read('markets'), l = await read('last'), e = await read('error');
    final st = await read('state');
    final r = await FlutterForegroundTask.isRunningService;
    if (!mounted) return;
    setState(() {
      _signals = s.where((a) => !_removed.contains(idOf(a))).toList();
      _markets = m ?? '0';
      _last = l ?? '--';
      _error = e ?? '';
      _state = st ?? '';
      _running = r;
    });
  }

  void _onData(Object _) => _load();

  Future<void> _open(String? id) async {
    await _load();
    final hit = _signals.where((a) => idOf(a) == id);
    if (hit.isEmpty || !mounted) return;
    showModalBottomSheet(context: context, builder: (_) => SafeArea(child: _card(hit.first, false)));
  }

  Future<void> _market(String symbol) async {
    final url = Uri.parse('https://www.binance.com/en/futures/$symbol');
    var ok = false;
    try {
      ok = await launchUrl(url, mode: LaunchMode.externalNonBrowserApplication);
    } catch (_) {}
    try {
      if (!ok) ok = await launchUrl(url, mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not open Binance')));
    }
  }

  Future<void> _delete(String? id) async {
    final ids = id == null ? _signals.map((a) => idOf(a)).toList() : [id];
    _removed.addAll(ids);
    setState(() => _signals.removeWhere((a) => ids.contains(idOf(a))));
    if (await FlutterForegroundTask.isRunningService) {
      FlutterForegroundTask.sendDataToTask(id == null ? 'clear' : 'del:$id');
    } else {
      await write('alerts', jsonEncode(_signals));
    }
  }

  Future<void> _showLog() async {
    final List log = jsonDecode(await read('log') ?? '[]');
    if (!mounted) return;
    showModalBottomSheet(
        context: context,
        builder: (_) => SafeArea(
              child: log.isEmpty
                  ? const Center(child: Text('Log is empty'))
                  : ListView(padding: const EdgeInsets.all(16), children: [
                      for (final line in log)
                        Text('$line',
                            style: TextStyle(
                                fontSize: 13,
                                height: 1.8,
                                color: '$line'.contains('OK:') ? muted : text)),
                    ]),
            ));
  }

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
              title: const Text('Clear all signals?'),
              content: const Text('This will remove all saved signal cards. Scanning will continue.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Clear All')),
              ],
            ));
    if (ok == true) await _delete(null);
  }

  Future<void> _toggle() async {
    if (_toggling) return;
    _toggling = true;
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      } else {
        await FlutterForegroundTask.requestNotificationPermission();
        if (!await FlutterForegroundTask.isIgnoringBatteryOptimizations) {
          await FlutterForegroundTask.requestIgnoreBatteryOptimization();
        }
        await FlutterForegroundTask.startService(
            serviceId: 100,
            notificationTitle: 'Velocity Scanner',
            notificationText: 'Scanning Binance Futures',
            callback: startCallback);
      }
      await _load();
    } finally {
      _toggling = false;
    }
  }

  @override
  void dispose() {
    FlutterForegroundTask.removeTaskDataCallback(_onData);
    super.dispose();
  }

  List get _visible {
    double v(a, String k) => (a[k] as num).toDouble();
    final list = _signals
        .where((a) => _filter == 'all' || (a['change'] > 0) == (_filter == 'up'))
        .toList();
    list.sort((a, b) => switch (_sort) {
          'high' => v(b, 'change').compareTo(v(a, 'change')),
          'low' => v(a, 'change').compareTo(v(b, 'change')),
          'oi' => ((b['oi'] ?? double.negativeInfinity) as num)
              .compareTo((a['oi'] ?? double.negativeInfinity) as num),
          'new' => (b['at'] as String).compareTo(a['at']),
          _ => v(b, 'vel').compareTo(v(a, 'vel')),
        });
    return list;
  }

  Widget _card(Map a, [bool closable = true]) {
    final up = a['change'] > 0;
    final color = up ? green : red;
    final open = closable && _openId == idOf(a);
    final symbol = '${a['symbol']}'.endsWith('USDT') ? '${a['symbol']}' : '${a['symbol']}USDT';
    final oi = a['oi'] == null ? 'n/a' : '${a['oi'].toStringAsFixed(2)}%';
    final fr = a['funding'] == null ? '' : '  FR ${a['funding'].toStringAsFixed(4)}%';
    const small = TextStyle(color: muted, fontSize: 12);
    return Card(
      key: ValueKey(idOf(a)),
      color: cardColor,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16), side: BorderSide(color: color.withAlpha(70))),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          if (!closable) Navigator.pop(context);
          setState(() => _openId = open ? null : idOf(a));
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 6, 12),
          child: Column(children: [
            Row(children: [
              Text(symbol, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              IconButton(
                  tooltip: 'Open in Binance',
                  icon: const Icon(Icons.open_in_new, size: 16, color: muted),
                  onPressed: () => _market(symbol)),
              const Spacer(),
              Text('${up ? '+' : ''}${a['change'].toStringAsFixed(2)}%',
                  style: TextStyle(color: color, fontSize: 16, fontWeight: FontWeight.bold)),
              if (closable)
                IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => _delete(idOf(a)))
              else
                const SizedBox(width: 8, height: 48),
            ]),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Column(children: [
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text('${a['vel'].toStringAsFixed(1)}×',
                      style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                  Text('${up ? 'Price Up' : 'Price Down'} · ${a['price'] ?? 'n/a'}', style: small),
                ]),
                const SizedBox(height: 6),
                TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: (a['vel'] / 10).clamp(0.0, 1.0).toDouble()),
                    duration: const Duration(milliseconds: 400),
                    builder: (_, value, __) => LinearProgressIndicator(
                        value: value, color: color, backgroundColor: bg,
                        minHeight: 7, borderRadius: BorderRadius.circular(4))),
                const SizedBox(height: 8),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text('${a['at']}'.substring(11, 16), style: small),
                  Text('OI $oi$fr', style: small),
                ]),
              ]),
            ),
          ]),
        ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeInOut,
          alignment: Alignment.topCenter,
          child: open
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                  child: LiveChart(symbol, key: ValueKey('chart-$symbol')))
              : const SizedBox(width: double.infinity),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = _visible;
    return Scaffold(
      appBar: AppBar(
        title: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Velocity Scanner', style: TextStyle(fontWeight: FontWeight.bold)),
          Text('Binance Futures', style: TextStyle(fontSize: 12, color: muted)),
        ]),
        actions: [
          IconButton(tooltip: 'Log', icon: const Icon(Icons.receipt_long), onPressed: _showLog),
          IconButton(
              icon: const Icon(Icons.settings),
              onPressed: () async {
                setState(() => _openId = null);
                await Navigator.push(context, MaterialPageRoute(builder: (_) => const Settings()));
                _sort = await read('sort') ?? (await readCfg())['sort'];
                await _load();
              }),
        ],
      ),
      body: Column(children: [
        ListTile(
          leading: Icon(Icons.circle, size: 12, color: !_running ? muted : _error.isEmpty ? green : red),
          title: Text(_running ? (_state.isEmpty ? 'Starting...' : _state) : 'Stopped'),
          subtitle: Text('$_markets markets · last scan $_last${_error.isEmpty ? '' : '\n$_error'}',
              style: const TextStyle(color: muted)),
        ),
        Row(children: [
          const SizedBox(width: 12),
          PopupMenuButton<String>(
            onSelected: (v) {
              setState(() => _sort = v);
              write('sort', v);
            },
            itemBuilder: (_) => [for (final e in sorts.entries) PopupMenuItem(value: e.key, child: Text(e.value))],
            child: Padding(padding: const EdgeInsets.all(8), child: Text('Sort: ${sorts[_sort]} ▾')),
          ),
          const Spacer(),
          for (final f in const {'all': 'All', 'up': 'Up', 'down': 'Down'}.entries)
            TextButton(
                style: TextButton.styleFrom(
                    minimumSize: const Size(44, 40), foregroundColor: _filter == f.key ? yellow : muted),
                onPressed: () {
                  setState(() => _filter = f.key);
                  write('filter', f.key);
                },
                child: Text(f.value)),
          IconButton(
              tooltip: 'Clear All',
              icon: const Icon(Icons.delete_outline),
              onPressed: _signals.isEmpty ? null : _confirmClear),
        ]),
        Expanded(
          child: list.isEmpty
              ? Center(
                  child: Text(_signals.isEmpty ? 'No signals yet' : 'No signals match this filter',
                      style: const TextStyle(color: muted)))
              : ListView.builder(
                  itemCount: list.length,
                  findChildIndexCallback: (key) {
                    final i = list.indexWhere((a) => ValueKey(idOf(a)) == key);
                    return i < 0 ? null : i;
                  },
                  itemBuilder: (_, i) => _card(list[i])),
        ),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: _toggle,
              child: Text(_running ? 'Stop scanning' : 'Start scanning')),
        ),
      ),
    );
  }
}

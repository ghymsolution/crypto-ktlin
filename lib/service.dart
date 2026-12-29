import 'dart:async';
import 'dart:convert';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'scanner.dart';

Future<String?> read(String k) => FlutterForegroundTask.getData<String>(key: k);
Future<void> write(String k, String v) async =>
    FlutterForegroundTask.saveData(key: k, value: v);
Future<Map<String, dynamic>> readCfg() async =>
    {...defaults, ...jsonDecode(await read('cfg') ?? '{}')};
Future<List> readSignals() async => jsonDecode(await read('alerts') ?? '[]');
String idOf(Map a) => a['id'] ?? '${a['symbol']}-${a['at']}';

String friendly(Object? e) {
  final s = '$e';
  if (s.contains('SocketException') || s.contains('Failed host lookup') ||
      s.contains('ClientException') || s.contains('HandshakeException')) {
    return 'No internet connection';
  }
  if (e is TimeoutException) return 'Connection timeout';
  if (s.contains('451') || s.contains('403')) return 'Binance blocked this IP or region';
  if (s.contains('429') || s.contains('418') || s.contains('Rate limited')) {
    return 'Binance rate limit, waiting';
  }
  return s;
}

@pragma('vm:entry-point')
void startCallback() => FlutterForegroundTask.setTaskHandler(ScanTask());

class ScanTask extends TaskHandler {
  final _notes = FlutterLocalNotificationsPlugin();
  final _scanner = Scanner();
  Future<void> _queue = Future.value(); // one writer at a time
  bool _busy = false, _ready = false;
  DateTime _next = DateTime(2000);
  int _id = DateTime.now().millisecondsSinceEpoch % 100000;

  void _edit(List Function(List) change) {
    _queue = _queue.then((_) async {
      await write('alerts', jsonEncode(change(await readSignals())));
      FlutterForegroundTask.sendDataToMain('update');
    }).catchError((_) {});
  }

  Future<void> _status(String state) async {
    await write('state', state);
    FlutterForegroundTask.updateService(notificationText: state);
    FlutterForegroundTask.sendDataToMain('update');
  }

  Future<void> _log(String msg) async {
    final List old = jsonDecode(await read('log') ?? '[]');
    final time = DateTime.now().toString().substring(11, 19);
    await write('log', jsonEncode(['$time  $msg', ...old].take(100).toList()));
  }

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    await _notes.initialize(const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher')));
    await _log('Started');
    await _status('Starting...');
    _ready = true;
  }

  @override
  void onReceiveData(Object data) {
    if (data == 'clear') _edit((_) => []);
    if (data is String && data.startsWith('del:')) {
      _edit((l) => l..removeWhere((a) => idOf(a) == data.substring(4)));
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp) => _run();

  Future<void> _run() async {
    if (!_ready || _busy || DateTime.now().isBefore(_next)) return;
    _busy = true;
    var pause = 30;
    var state = '';
    try {
      await _status('Scanning now...');
      final cfg = await readCfg();
      pause = cfg['pause'];
      final hits = await _scanner.scan(cfg);
      if (hits.isNotEmpty) {
        _edit((l) => [...hits, ...l].take(cfg['limit'] as int).toList());
        await _queue;
      }
      if (cfg['notify']) {
        for (final a in hits) {
          final oi = a['oi'] == null ? 'n/a' : '${a['oi'].toStringAsFixed(2)}%';
          await _notes.show(
              _id++,
              '${a['symbol']}  ${a['change'].toStringAsFixed(2)}%  ${a['vel'].toStringAsFixed(1)}x',
              'OI $oi',
              const NotificationDetails(
                  android: AndroidNotificationDetails('alerts', 'Signals',
                      importance: Importance.max, priority: Priority.high)),
              payload: a['id']);
        }
      }
      await write('markets', '${_scanner.watched}');
      await write('last', DateTime.now().toString().substring(11, 19));
      var error = '';
      if (_scanner.failed > 0) {
        error = '${_scanner.failed} markets failed: ${friendly(_scanner.lastError)}';
      }
      await write('error', error);
      await _log(error.isEmpty ? 'OK: ${_scanner.watched} markets, ${hits.length} signals' : error);
      state = error.isNotEmpty && _scanner.watched == 0
          ? 'Error: ${friendly(_scanner.lastError)}'
          : 'OK, last scan ${DateTime.now().toString().substring(11, 19)}';
    } catch (e) {
      final msg = friendly(e);
      await write('error', msg);
      await _log('Error: $msg');
      state = 'Error: $msg';
    }
    await _status(state);
    _next = DateTime.now().add(Duration(seconds: pause));
    _busy = false;
  }

  @override
  Future<void> onDestroy(DateTime timestamp) => _log('Stopped');
}

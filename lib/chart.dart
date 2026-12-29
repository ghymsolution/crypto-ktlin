import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'main.dart';

class LiveChart extends StatefulWidget {
  final String symbol;
  const LiveChart(this.symbol, {super.key});
  @override
  State<LiveChart> createState() => _LiveChartState();
}

class _LiveChartState extends State<LiveChart> with WidgetsBindingObserver {
  // Each candle: [openTime, open, high, low, close, volume]
  List<List<double>> _data = [];
  String _tf = '1m';
  String? _error;
  bool _live = false;
  int _gen = 0, _retry = 0; // a new generation cancels older connections
  WebSocket? _ws;
  Timer? _timer;
  double _count = 60, _offset = 0, _baseCount = 60;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _connect();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _stop();
    if (state == AppLifecycleState.resumed && _ws == null) _connect();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.dispose();
  }

  void _stop() {
    _gen++;
    _timer?.cancel();
    _ws?.close();
    _ws = null;
    _live = false;
  }

  Future<void> _connect() async {
    _stop();
    final gen = _gen;
    bool stale() => !mounted || gen != _gen;
    void fail(String msg) {
      if (stale()) return;
      _stop();
      setState(() => _error = msg);
      _timer = Timer(Duration(seconds: min(30, 1 << min(_retry++, 5))), _connect);
    }

    try {
      // Open the stream first and buffer, so nothing is lost while history loads
      final pending = <List<double>>[];
      var loaded = false;
      final connecting = WebSocket.connect(
          'wss://fstream.binance.com/market/ws/${widget.symbol.toLowerCase()}@kline_$_tf');
      final ws = await connecting.timeout(const Duration(seconds: 10), onTimeout: () {
        connecting.then((w) => w.close()).ignore();
        throw TimeoutException('WebSocket');
      });
      if (stale()) {
        ws.close();
        return;
      }
      _ws = ws;
      ws.pingInterval = const Duration(seconds: 20);
      ws.timeout(const Duration(seconds: 60)).listen((m) {
        if (stale()) return;
        final k = jsonDecode(m)['k'];
        if (k == null) return;
        final c = [
          (k['t'] as num).toDouble(),
          for (final f in ['o', 'h', 'l', 'c', 'v']) double.parse(k[f])
        ];
        if (!loaded) {
          pending.add(c);
          return;
        }
        setState(() {
          _merge(c);
          _live = true;
          _error = null;
          _retry = 0;
        });
      }, onError: (_) => fail('Connection lost, retrying...'),
          onDone: () => fail('Connection lost, retrying...'), cancelOnError: true);

      final r = await http
          .get(Uri.https('fapi.binance.com', '/fapi/v1/klines',
              {'symbol': widget.symbol, 'interval': _tf, 'limit': '200'}))
          .timeout(const Duration(seconds: 12));
      if (stale()) return;
      if (r.statusCode != 200) {
        fail('Binance error ${r.statusCode}, retrying...');
        return;
      }
      final List rows = jsonDecode(r.body);
      setState(() {
        _data = [
          for (final k in rows)
            [(k[0] as num).toDouble(), for (var i = 1; i <= 5; i++) double.parse(k[i])]
        ];
        pending.forEach(_merge);
        loaded = true;
        _live = true;
        _error = null;
      });
    } catch (_) {
      fail('No connection, retrying...');
    }
  }

  void _merge(List<double> c) {
    if (_data.isEmpty || c[0] > _data.last[0]) {
      _data.add(c);
      if (_offset > 0) _offset++; // keep the view still while browsing history
      if (_data.length > 500) _data.removeAt(0);
    } else {
      final i = _data.lastIndexWhere((e) => e[0] == c[0]);
      if (i >= 0) _data[i] = c;
    }
  }

  void _zoom(double count) => setState(() => _count = count.clamp(20, 200).toDouble());

  void _setTf(String tf) {
    setState(() {
      _tf = tf;
      _data = [];
      _offset = 0;
      _error = null;
      _retry = 0;
    });
    _connect();
  }

  @override
  Widget build(BuildContext context) {
    Widget zoom(IconData icon, double factor) => IconButton(
        visualDensity: VisualDensity.compact,
        icon: Icon(icon, size: 18, color: muted),
        onPressed: () => _zoom(_count * factor));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        for (final tf in ['1m', '5m', '15m', '1h'])
          InkWell(
              onTap: () => _setTf(tf),
              child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                  child: Text(tf,
                      style: TextStyle(
                          color: tf == _tf ? yellow : muted, fontWeight: FontWeight.bold)))),
        const Spacer(),
        zoom(Icons.zoom_out, 1.3),
        zoom(Icons.zoom_in, 0.75),
      ]),
      SizedBox(
        height: 280,
        child: _data.isEmpty
            ? Center(
                child: _error == null
                    ? const CircularProgressIndicator()
                    : Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(_error!, style: const TextStyle(color: red)),
                        TextButton(onPressed: _connect, child: const Text('Retry now')),
                      ]))
            : LayoutBuilder(
                builder: (_, box) => GestureDetector(
                      onScaleStart: (_) => _baseCount = _count,
                      onScaleUpdate: (d) {
                        if (d.pointerCount > 1) {
                          _zoom(_baseCount / max(d.scale, 0.1));
                        } else {
                          final step = (box.maxWidth - _Painter.axis) / _count;
                          setState(() => _offset = (_offset + d.focalPointDelta.dx / step)
                              .clamp(0.0, max(0.0, _data.length - _count))
                              .toDouble());
                        }
                      },
                      child: RepaintBoundary(
                          child: CustomPaint(
                              size: Size(box.maxWidth, 280),
                              painter: _Painter(_data, _count.round(), _offset.round(), _tf))),
                    )),
      ),
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(
            '● ${_live ? 'Live' : (_error ?? 'Connecting...')} · Data: Binance Futures public API · Not affiliated with Binance',
            style: TextStyle(color: _live ? green : muted, fontSize: 10)),
      ),
    ]);
  }
}

class _Painter extends CustomPainter {
  static const axis = 62.0;
  final List<List<double>> data;
  final int count, offset;
  final String tf;
  _Painter(this.data, this.count, this.offset, this.tf);

  String _price(double p) => p.toStringAsFixed(p >= 1000 ? 2 : p >= 1 ? 4 : p >= 0.01 ? 5 : 7);

  void _text(Canvas c, String s, Offset at, [Color color = muted, double size = 10]) {
    final t = TextPainter(
        text: TextSpan(text: s, style: TextStyle(color: color, fontSize: size)),
        textDirection: TextDirection.ltr)
      ..layout();
    t.paint(c, at);
    t.dispose();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final end = (data.length - offset).clamp(1, data.length).toInt();
    final view = data.sublist(max(0, end - count), end);
    final w = size.width - axis, h = size.height - 16;
    final priceH = h * 0.78, step = w / count;
    var lo = view.map((e) => e[3]).reduce(min), hi = view.map((e) => e[2]).reduce(max);
    final pad = hi > lo ? (hi - lo) * 0.06 : hi * 0.001;
    lo -= pad;
    hi += pad;
    final maxVol = view.map((e) => e[5]).reduce(max);
    double y(double p) => (hi - p) / (hi - lo) * priceH;
    final paint = Paint();

    canvas.drawRect(Offset.zero & size, paint..color = bg);
    _text(canvas, 'Velocity Scanner', Offset(w / 2 - 60, priceH / 2 - 10),
        muted.withAlpha(45), 16);
    paint.color = muted.withAlpha(35);
    for (var i = 0; i <= 4; i++) {
      final gy = priceH * i / 4;
      canvas.drawLine(Offset(0, gy), Offset(w, gy), paint);
      _text(canvas, _price(hi - (hi - lo) * i / 4), Offset(w + 4, max(0, gy - 6)));
    }
    // Candles are right aligned
    final start = w - view.length * step;
    for (var i = 0; i < view.length; i++) {
      final [_, o, high, low, close, vol] = view[i];
      final x = start + step * (i + 0.5);
      final color = close >= o ? green : red;
      paint.color = color;
      canvas.drawRect(Rect.fromLTRB(x - 0.5, y(high), x + 0.5, y(low)), paint);
      final top = y(max(o, close));
      canvas.drawRect(
          Rect.fromLTRB(x - step * 0.35, top, x + step * 0.35, max(y(min(o, close)), top + 1)), paint);
      final vh = maxVol > 0 ? vol / maxVol * (h - priceH - 4) : 0.0;
      canvas.drawRect(Rect.fromLTRB(x - step * 0.35, h - vh, x + step * 0.35, h),
          paint..color = color.withAlpha(110));
    }
    final every = max(1, view.length ~/ 4);
    for (var i = every ~/ 2; i < view.length; i += every) {
      final d = DateTime.fromMillisecondsSinceEpoch(view[i][0].toInt());
      String two(int v) => '$v'.padLeft(2, '0');
      final time = '${two(d.hour)}:${two(d.minute)}';
      _text(canvas, tf == '1h' ? '${two(d.day)}/${two(d.month)} $time' : time,
          Offset(max(0, start + step * i - 14), h + 3));
    }
    // Last price line and tag
    final last = data.last[4];
    final color = last >= data.last[1] ? green : red;
    final ly = y(last).clamp(7.0, priceH - 7).toDouble();
    paint.color = color;
    for (var x = 0.0; x < w; x += 7) {
      canvas.drawLine(Offset(x, ly), Offset(x + 4, ly), paint);
    }
    canvas.drawRect(Rect.fromLTWH(w, ly - 8, axis, 16), paint);
    _text(canvas, _price(last), Offset(w + 4, ly - 6), bg);
  }

  @override
  bool shouldRepaint(_Painter old) => true;
}

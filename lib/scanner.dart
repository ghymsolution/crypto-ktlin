import 'dart:convert';
import 'dart:math';
import 'package:http/http.dart' as http;

const defaults = <String, dynamic>{
  'vel': 2, 'change': 1, 'tf': '1m', 'pause': 30, 'markets': 100,
  'minVolume': 0, 'limit': 100, 'sort': 'vel', 'notify': true,
};

const _excluded = {
  'USDC','FDUSD','TUSD','BUSD','USDP','DAI','BTC','ETH','SOL','PAXG','XAU','XAG',
  'KORU','SOXL','SKHYNIX','MU','SNDK','CL','SPCX','MSTR','BZ','SAMSUNG','NVDA',
  'CRCL','CLU','SKHY','DRAM','INTC','META','MRVL','QQQ','CBRS','AMD','HOOD',
  'TSLA','NBIS','COIN','LITE','SPY','ORCL'
};

class Scanner {
  final _sent = <String, int>{};
  Set<String> _valid = {};
  DateTime _validAt = DateTime(2000), _blocked = DateTime(2000);
  int watched = 0, failed = 0;
  Object? lastError;
  List<String> _top = [];
  DateTime _topAt = DateTime(2000);
  String _topKey = '';

  Future<dynamic> _get(String path, [Map<String, String>? q]) async {
    for (var attempt = 0;; attempt++) {
      if (DateTime.now().isBefore(_blocked)) throw Exception('Rate limited, waiting');
      try {
        final r = await http
            .get(Uri.https('fapi.binance.com', path, q))
            .timeout(const Duration(seconds: 12));
        if (r.statusCode == 200) return jsonDecode(r.body);
        if (r.statusCode == 429 || r.statusCode == 418) {
          final wait = int.tryParse(r.headers['retry-after'] ?? '') ?? 60;
          _blocked = DateTime.now().add(Duration(seconds: wait));
        }
        throw Exception('Binance ${r.statusCode}');
      } catch (_) {
        if (attempt >= 2) rethrow;
        await Future.delayed(Duration(seconds: 1 << attempt));
      }
    }
  }

  Future<List<String>> _markets(int count, double minVolume) async {
    if (DateTime.now().difference(_validAt).inMinutes >= 15) {
      final info = await _get('/fapi/v1/exchangeInfo');
      _valid = {
        for (final s in info['symbols'])
          if (s['status'] == 'TRADING' &&
              s['contractType'] == 'PERPETUAL' &&
              s['quoteAsset'] == 'USDT' &&
              !_excluded.contains(s['baseAsset']))
            s['symbol'] as String
      };
      _validAt = DateTime.now();
    }
    final List t = await _get('/fapi/v1/ticker/24hr');
    final list = t
        .where((e) => _valid.contains(e['symbol']) && double.parse(e['quoteVolume']) >= minVolume)
        .toList()
      ..sort((a, b) => double.parse(b['quoteVolume']).compareTo(double.parse(a['quoteVolume'])));
    return [for (final e in list.take(count)) e['symbol'] as String];
  }

  Future<Map<String, dynamic>?> _check(String s, Map cfg) async {
    final tf = cfg['tf'] as String;
    final dur = tf == '5m' ? 300 : 60;
    final n = 3600 ~/ dur; // closed candles in one hour
    try {
      final List k = await _get('/fapi/v1/klines', {'symbol': s, 'interval': tf, 'limit': '${n + 1}'});
      if (k.length < n + 1) return null;
      final avg = k.take(n).fold<double>(0, (v, c) => v + double.parse(c[7])) / n;
      final last = k.last;
      // Volatility: high-low range of the last hour, in %
      final high = k.map((c) => double.parse(c[2])).reduce(max);
      final low = k.map((c) => double.parse(c[3])).reduce(min);
      final secs = (DateTime.now().millisecondsSinceEpoch - (last[0] as int)) / 1000;
      final vel = avg > 0 ? double.parse(last[7]) * dur / secs.clamp(dur / 3, dur) / avg : 0.0;
      final open = double.parse(last[1]);
      final change = (double.parse(last[4]) - open) / open * 100;
      return {
        'id': '$s-$tf-${last[0]}', 'symbol': s, 'time': last[0],
        'price': last[4], 'volatility': (high - low) / low * 100, 'vel': vel, 'change': change,
      };
    } catch (e) {
      lastError = e;
      failed++;
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> scan(Map cfg) async {
    // Top list is rebuilt every 15 min, or when its settings change
    final key = '${cfg['markets']}-${cfg['minVolume']}';
    if (key != _topKey || DateTime.now().difference(_topAt).inMinutes >= 15) {
      _top = await _markets(cfg['markets'], (cfg['minVolume'] as num).toDouble());
      _topAt = DateTime.now();
      _topKey = key;
    }
    final markets = _top;
    failed = 0;
    final checked = <Map<String, dynamic>>[];
    for (var i = 0; i < markets.length; i += 10) {
      final part = markets.sublist(i, min(i + 10, markets.length));
      final res = await Future.wait(part.map((s) => _check(s, cfg)));
      checked.addAll(res.nonNulls);
    }
    // Keep the 40 most volatile of the list
    checked.sort((a, b) => (b['volatility'] as double).compareTo(a['volatility'] as double));
    final hits = checked
        .take(40)
        .where((c) => c['vel'] > cfg['vel'] && (c['change'] as double).abs() > cfg['change'])
        .toList();
    watched = markets.length - failed;
    final old = DateTime.now().millisecondsSinceEpoch - 900000;
    _sent.removeWhere((_, t) => t < old);
    hits.removeWhere((c) => _sent.containsKey(c['id']));

    for (final c in hits) {
      _sent[c['id']] = c['time'];
      c['at'] = DateTime.now().toIso8601String();
      try {
        final List h = await _get('/futures/data/openInterestHist',
            {'symbol': c['symbol'], 'period': '5m', 'limit': '2'});
        final a = double.parse(h.first['sumOpenInterest']);
        final b = double.parse(h.last['sumOpenInterest']);
        if (h.length == 2 && a > 0) c['oi'] = (b - a) / a * 100;
      } catch (_) {}
      try {
        final p = await _get('/fapi/v1/premiumIndex', {'symbol': c['symbol']});
        c['funding'] = double.parse(p['lastFundingRate']) * 100;
      } catch (_) {}
    }
    return hits;
  }
}

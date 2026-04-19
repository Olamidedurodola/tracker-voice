import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class SpeedLimitResult {
  final int? limitKmh;
  final String? rawTag;
  final String? roadName;

  const SpeedLimitResult({this.limitKmh, this.rawTag, this.roadName});

  bool get hasLimit => limitKmh != null;
}

class SpeedLimitService {
  static const _endpoint = 'https://overpass-api.de/api/interpreter';

  Future<SpeedLimitResult?> fetchNearest(double lat, double lon) async {
    final query = '[out:json][timeout:8];'
        'way(around:40,$lat,$lon)[highway][maxspeed];'
        'out tags 1;';
    try {
      final resp = await http
          .post(Uri.parse(_endpoint), body: {'data': query})
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return null;
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final elements = data['elements'] as List?;
      if (elements == null || elements.isEmpty) {
        return const SpeedLimitResult();
      }
      final tags = elements.first['tags'] as Map<String, dynamic>?;
      if (tags == null) return const SpeedLimitResult();
      final raw = tags['maxspeed'] as String?;
      if (raw == null) return const SpeedLimitResult();
      final name = tags['name'] as String? ?? tags['ref'] as String?;
      final kmh = _parseMaxspeedToKmh(raw);
      return SpeedLimitResult(limitKmh: kmh, rawTag: raw, roadName: name);
    } catch (_) {
      return null;
    }
  }

  static int? _parseMaxspeedToKmh(String raw) {
    final lower = raw.toLowerCase().trim();
    if (lower == 'none' || lower == 'signals' || lower == 'variable' || lower == 'walk') {
      return null;
    }
    final isMph = lower.contains('mph');
    final numMatch = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(lower);
    if (numMatch == null) return null;
    final n = double.parse(numMatch.group(1)!);
    if (isMph) return (n * 1.609344).round();
    return n.round();
  }
}

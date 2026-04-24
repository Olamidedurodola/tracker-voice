import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'map_matcher.dart';

class SpeedLimitResult {
  final int? limitKmh;
  final String? rawTag;
  final String? roadName;
  final String? highwayType; // 'motorway', 'trunk', 'primary', etc.
  final bool isDefault; // true if limit is a fallback guess, not from OSM

  const SpeedLimitResult({
    this.limitKmh,
    this.rawTag,
    this.roadName,
    this.highwayType,
    this.isDefault = false,
  });

  bool get hasLimit => limitKmh != null;
}

class SpeedLimitService {
  static const _endpoint = 'https://overpass-api.de/api/interpreter';
  final MapMatcher _mapMatcher = MapMatcher();

  /// Snap to the best road at (lat, lon) using map-matching with caching.
  /// Returns a RoadSegment if found, null otherwise.
  Future<RoadSegment?> snapToRoad(double lat, double lon) async {
    // Check cache first
    final cached = _mapMatcher.getCachedRoad(lat, lon);
    if (cached != null) {
      return cached;
    }

    // Fetch nearest road from OSM
    final result = await fetchNearest(lat, lon);
    if (result == null) {
      _mapMatcher.cacheRoad(lat, lon, null);
      return null;
    }

    // Convert SpeedLimitResult to RoadSegment for map-matching
    final segment = RoadSegment(
      roadName: result.roadName ?? 'Unknown',
      highwayType: result.highwayType,
      speedLimitKmh: result.limitKmh,
      lat: lat,
      lon: lon,
      isDefault: result.isDefault,
    );

    // Apply map-matching hysteresis
    final snapped = _mapMatcher.snapToRoad(segment, lat, lon, null);
    _mapMatcher.cacheRoad(lat, lon, snapped);
    return snapped;
  }

  /// Clear map-matching cache (call on tracking stop)
  void clearCache() {
    _mapMatcher.clearCache();
  }

  Future<SpeedLimitResult?> fetchNearest(double lat, double lon) async {
    // First query: look for ways with explicit maxspeed
    final query = '[out:json][timeout:8];'
        'way(around:40,$lat,$lon)[highway][maxspeed];'
        'out tags 1;';
    try {
      final resp = await http
          .post(Uri.parse(_endpoint), body: {'data': query})
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) {
        // Network error; try fallback query
        return _fetchWithFallback(lat, lon);
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final elements = data['elements'] as List?;
      if (elements != null && elements.isNotEmpty) {
        final tags = elements.first['tags'] as Map<String, dynamic>?;
        if (tags != null) {
          final raw = tags['maxspeed'] as String?;
          if (raw != null) {
            final name = tags['name'] as String? ?? tags['ref'] as String?;
            final kmh = _parseMaxspeedToKmh(raw);
            final highway = tags['highway'] as String?;
            return SpeedLimitResult(
              limitKmh: kmh,
              rawTag: raw,
              roadName: name,
              highwayType: highway,
              isDefault: false,
            );
          }
        }
      }
      // No explicit maxspeed; try fallback based on highway type
      return _fetchWithFallback(lat, lon);
    } catch (_) {
      // Exception; try fallback
      return _fetchWithFallback(lat, lon);
    }
  }

  Future<SpeedLimitResult?> _fetchWithFallback(double lat, double lon) async {
    // Query for highway type (without requiring maxspeed tag)
    final query = '[out:json][timeout:8];'
        'way(around:40,$lat,$lon)[highway];'
        'out tags 1;';
    try {
      final resp = await http
          .post(Uri.parse(_endpoint), body: {'data': query})
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return null;
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final elements = data['elements'] as List?;
      if (elements == null || elements.isEmpty) return null;
      final tags = elements.first['tags'] as Map<String, dynamic>?;
      if (tags == null) return null;
      final highway = tags['highway'] as String?;
      if (highway == null) return null;
      final name = tags['name'] as String? ?? tags['ref'] as String?;
      final fallbackKmh = _fallbackLimitForRoadType(highway);
      return SpeedLimitResult(
        limitKmh: fallbackKmh,
        rawTag: 'default:$highway',
        roadName: name,
        highwayType: highway,
        isDefault: true,
      );
    } catch (_) {
      return null;
    }
  }

  static int? _fallbackLimitForRoadType(String highway) {
    switch (highway.toLowerCase()) {
      // High-speed roads (km/h)
      case 'motorway':
      case 'motorway_link':
        return 120; // typical motorway limit
      case 'trunk':
      case 'trunk_link':
        return 100;
      case 'primary':
      case 'primary_link':
        return 90;
      case 'secondary':
      case 'secondary_link':
        return 80;
      case 'tertiary':
      case 'tertiary_link':
        return 60;
      // Urban and local roads
      case 'residential':
        return 50;
      case 'living_street':
        return 20;
      case 'unclassified':
        return 60;
      case 'service':
      case 'road':
        return 40;
      default:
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

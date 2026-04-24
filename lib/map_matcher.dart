import 'package:geolocator/geolocator.dart';

/// Lightweight map-matching: snap GPS to the best OSM road, with hysteresis
/// to avoid flickering between nearby parallel roads.

class RoadSegment {
  final String roadName;
  final String? highwayType; // 'motorway', 'residential', etc.
  final int? speedLimitKmh;
  final double lat;
  final double lon;
  final bool isDefault; // true if speedLimitKmh is a fallback guess

  RoadSegment({
    required this.roadName,
    this.highwayType,
    this.speedLimitKmh,
    required this.lat,
    required this.lon,
    this.isDefault = false,
  });

  /// Distance from this segment to a GPS point (in meters)
  double distanceTo(double lat, double lon) {
    return Geolocator.distanceBetween(this.lat, this.lon, lat, lon);
  }

  @override
  bool operator ==(Object other) =>
      other is RoadSegment &&
      roadName == other.roadName &&
      lat == other.lat &&
      lon == other.lon;

  @override
  int get hashCode => Object.hash(roadName, lat, lon);
}

class MapMatcher {
  /// Cache of recently queried roads: [lat,lon] → RoadSegment
  /// Keyed by rounded coordinates to batch nearby points
  final Map<String, RoadSegment?> _roadCache = {};

  /// Current best-match road (hysteresis state)
  RoadSegment? _currentRoad;

  /// How far from current road before we switch to a new one (meters)
  static const double _switchThreshold = 50.0;

  /// How close is "snapped" (trust this road) vs "near but uncertain"
  static const double _confidenceThreshold = 30.0;

  /// Find the best road at a GPS position, respecting hysteresis.
  ///
  /// Returns the current road if you're still on it (within _switchThreshold).
  /// Otherwise, picks the closest matching road. Prefers roads closer than
  /// _confidenceThreshold for higher confidence.
  RoadSegment? snapToRoad(RoadSegment? nearestRoad, double currentLat,
      double currentLon, double? heading) {
    if (nearestRoad == null) {
      _currentRoad = null;
      return null;
    }

    // If we have a current road and we're still reasonably close, stick with it
    if (_currentRoad != null) {
      final distToCurrent = _currentRoad!.distanceTo(currentLat, currentLon);
      if (distToCurrent <= _switchThreshold) {
        // Still on the same road (hysteresis)
        return _currentRoad;
      }
    }

    // We've moved far enough to consider switching roads
    // Pick the nearest one (already provided as nearestRoad)
    _currentRoad = nearestRoad;
    return nearestRoad;
  }

  /// Get the cache key for a GPS position (rounded to 0.01 degree ~ 1km)
  static String _getCacheKey(double lat, double lon) {
    final roundedLat = (lat * 100).round() / 100;
    final roundedLon = (lon * 100).round() / 100;
    return '$roundedLat,$roundedLon';
  }

  /// Check if we have a cached road near this position
  RoadSegment? getCachedRoad(double lat, double lon) {
    return _roadCache[_getCacheKey(lat, lon)];
  }

  /// Cache a road for this position
  void cacheRoad(double lat, double lon, RoadSegment? road) {
    _roadCache[_getCacheKey(lat, lon)] = road;
  }

  /// Clear the cache (useful on tracking stop)
  void clearCache() {
    _roadCache.clear();
    _currentRoad = null;
  }

  /// Get confidence in the snap (0.0 = uncertain, 1.0 = confident)
  double getSnapConfidence(double distanceToRoad) {
    if (distanceToRoad <= _confidenceThreshold) {
      return 1.0;
    }
    // Linearly degrade confidence up to 2x threshold
    final max = _confidenceThreshold * 2;
    if (distanceToRoad >= max) {
      return 0.0;
    }
    return 1.0 - ((distanceToRoad - _confidenceThreshold) / _confidenceThreshold);
  }
}

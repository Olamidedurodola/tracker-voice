import 'dart:async';
import 'dart:ui';

import 'package:flutter_activity_recognition/flutter_activity_recognition.dart'
    as ar;
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'speed_limit_service.dart';

// Shared-preference keys (kept in sync with main.dart)
const _prefUnit = 'unit';
const _prefLimitKmh = 'limit_kmh';
const _prefAuto = 'auto_mode';
const _prefBgMode = 'background_mode';
const _prefDriveDetect = 'drive_detect';

const _notifChannelId = 'tracker_voice_service';
const _notifId = 4277;

const _overspeedRepeat = Duration(seconds: 10);
const _autoMinInterval = Duration(seconds: 10);
const _autoMaxInterval = Duration(seconds: 60);
const _autoMinMoveMeters = 15.0;

// After we've been armed by IN_VEHICLE, stay armed for this long even if
// activity updates stop or flicker (tunnels, lost satellites, etc.)
const _disarmAfterIdle = Duration(minutes: 3);

Future<void> initializeBackgroundService() async {
  final service = FlutterBackgroundService();
  await service.configure(
    androidConfiguration: AndroidConfiguration(
      onStart: onServiceStart,
      autoStart: false,
      autoStartOnBoot: true,
      isForegroundMode: true,
      notificationChannelId: _notifChannelId,
      initialNotificationTitle: 'Tracker Voice',
      initialNotificationContent: 'Monitoring your speed',
      foregroundServiceNotificationId: _notifId,
      foregroundServiceTypes: [AndroidForegroundType.location],
    ),
    iosConfiguration: IosConfiguration(
      autoStart: false,
      onForeground: _iosStub,
      onBackground: _iosBgStub,
    ),
  );
}

bool _iosStub(ServiceInstance s) => true;
Future<bool> _iosBgStub(ServiceInstance s) async => true;

@pragma('vm:entry-point')
void onServiceStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();

  final prefs = await SharedPreferences.getInstance();
  // Guard: don't boot-start unless user had bg mode enabled.
  if (prefs.getBool(_prefBgMode) != true) {
    service.stopSelf();
    return;
  }

  final tts = FlutterTts();
  final limitService = SpeedLimitService();
  await tts.setSpeechRate(0.5);
  await tts.setVolume(1.0);

  // ── Settings state ──────────────────────────────────────────────────────
  int unitIdx = prefs.getInt(_prefUnit) ?? 0;
  int? limitKmh = prefs.getInt(_prefLimitKmh);
  bool autoMode = prefs.getBool(_prefAuto) ?? true;
  bool driveDetect = prefs.getBool(_prefDriveDetect) ?? true;

  bool isKmh() => unitIdx == 0;
  double toDisplay(double mps) =>
      isKmh() ? mps * 3.6 : mps * 2.2369362920544;
  int? limitInUserUnit() {
    if (limitKmh == null) return null;
    return isKmh() ? limitKmh : (limitKmh! / 1.609344).round();
  }

  String unitSpoken() =>
      isKmh() ? 'kilometers per hour' : 'miles per hour';
  String unitShort() => isKmh() ? 'km/h' : 'mph';

  // ── OSM auto-detect throttle ────────────────────────────────────────────
  DateTime? lastAutoQueryAt;
  double? lastAutoLat;
  double? lastAutoLon;
  bool autoInFlight = false;
  String? autoRoadName;

  // ── Tracking state ──────────────────────────────────────────────────────
  DateTime? lastOver;
  final List<double> speedWindow = [];
  StreamSubscription<Position>? posSub;
  StreamSubscription<ar.Activity>? activitySub;
  bool armed = !driveDetect; // if drive detect off → armed from the start
  DateTime? lastVehicleAt;

  // ── Real-time limit change tracking (background) ──────────────────────────
  int? lastKnownLimitKmh;
  String? lastKnownRoadName;

  void setNotif(String title, String content) {
    if (service is AndroidServiceInstance) {
      service.setForegroundNotificationInfo(title: title, content: content);
    }
  }

  void checkAndAnnounceLimitChange(
      int? newLimitKmh, String? newRoadName, bool isDefault) {
    // Announce when the limit changes (entering a new road)
    if (newLimitKmh == null) return;

    final changed = newLimitKmh != lastKnownLimitKmh ||
        newRoadName != lastKnownRoadName;

    if (changed) {
      lastKnownLimitKmh = newLimitKmh;
      lastKnownRoadName = newRoadName;

      String announcement;
      if (newRoadName != null && newRoadName.isNotEmpty) {
        announcement =
            'Speed limit on $newRoadName is $newLimitKmh ${unitSpoken()}.';
      } else {
        announcement = 'Speed limit is $newLimitKmh ${unitSpoken()}.';
      }

      if (isDefault) {
        announcement += ' Based on road type.';
      }

      // Fire-and-forget
      tts.speak(announcement);
    }
  }

  bool shouldQueryAuto(Position pos) {
    if (!autoMode) return false;
    if (autoInFlight) return false;
    final now = DateTime.now();
    if (lastAutoQueryAt == null) return true;
    final age = now.difference(lastAutoQueryAt!);
    if (age < _autoMinInterval) return false;
    if (age >= _autoMaxInterval) return true;
    if (lastAutoLat != null && lastAutoLon != null) {
      final dist = Geolocator.distanceBetween(
          lastAutoLat!, lastAutoLon!, pos.latitude, pos.longitude);
      if (dist >= _autoMinMoveMeters) return true;
    }
    return false;
  }

  Future<void> fetchAutoLimit(Position pos) async {
    autoInFlight = true;
    lastAutoQueryAt = DateTime.now();
    lastAutoLat = pos.latitude;
    lastAutoLon = pos.longitude;
    try {
      // Use map-matching to snap to the best road (with hysteresis)
      final snappedRoad =
          await limitService.snapToRoad(pos.latitude, pos.longitude);
      if (snappedRoad != null && snappedRoad.speedLimitKmh != null) {
        limitKmh = snappedRoad.speedLimitKmh;
        autoRoadName = snappedRoad.roadName;
        await prefs.setInt(_prefLimitKmh, snappedRoad.speedLimitKmh!);
        service.invoke('autoLimit', {
          'limitKmh': snappedRoad.speedLimitKmh,
          'roadName': snappedRoad.roadName,
        });
      }
    } catch (_) {
      // swallow
    } finally {
      autoInFlight = false;
    }
  }

  String firstOverspeedLine(int diff, int limit) {
    final road = autoRoadName;
    if (road != null && road.isNotEmpty) {
      return 'On $road, the speed limit is $limit ${unitSpoken()}. '
          'You are $diff above. Please reduce your speed.';
    }
    return 'You are now above the speed limit. '
        'You are $diff ${unitSpoken()} above. Please reduce your speed.';
  }

  String repeatOverspeedLine(int diff) {
    final road = autoRoadName;
    if (road != null && road.isNotEmpty) {
      return 'Still $diff ${unitSpoken()} above the limit on $road. '
          'Please reduce your speed.';
    }
    return 'You are $diff ${unitSpoken()} above the limit. '
        'Please reduce your speed.';
  }

  void onGpsTick(Position pos) async {
    final mps = pos.speed.isFinite && pos.speed > 0 ? pos.speed : 0.0;
    final rawDisplay = toDisplay(mps);

    // 3-reading rolling average — smooths GPS spikes
    speedWindow.add(rawDisplay);
    if (speedWindow.length > 3) speedWindow.removeAt(0);
    final smoothed = speedWindow.reduce((a, b) => a + b) / speedWindow.length;
    final rounded = smoothed.round();

    if (shouldQueryAuto(pos)) {
      fetchAutoLimit(pos); // fire and forget
    }

    // ── Announce real-time limit changes ────────────────────────────────────
    if (autoMode && limitKmh != null) {
      checkAndAnnounceLimitChange(limitKmh, autoRoadName, false);
    }

    final limitDisp = limitInUserUnit();
    final over = limitDisp != null && rounded > limitDisp;

    final payload = {
      'speed': rounded,
      'unit': unitShort(),
      'limit': limitDisp,
      'over': over,
      'road': ?autoRoadName,
    };
    service.invoke('tick', payload);
    try {
      await FlutterOverlayWindow.shareData(payload);
    } catch (_) {}

    if (over) {
      final diff = rounded - limitDisp;
      final now = DateTime.now();
      final first = lastOver == null;
      final canRepeat =
          !first && now.difference(lastOver!) >= _overspeedRepeat;
      if (first) {
        // Fire-and-forget so GPS stream doesn't lag waiting for TTS
        tts.speak(firstOverspeedLine(diff, limitDisp));
        lastOver = now;
      } else if (canRepeat) {
        // Fire-and-forget
        tts.speak(repeatOverspeedLine(diff));
        lastOver = now;
      }
      setNotif('Tracker Voice — OVER LIMIT',
          'You are $diff ${unitShort()} above the limit');
    } else {
      if (lastOver != null) {
        // Fire-and-forget
        tts.speak('Within the speed limit.');
        lastOver = null;
      }
      setNotif(
          'Tracker Voice',
          limitDisp == null
              ? 'Speed $rounded ${unitShort()} — no limit set'
              : 'Speed $rounded / $limitDisp ${unitShort()}');
    }
  }

  Future<void> armGps() async {
    if (posSub != null) return;
    posSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: 0,
      ),
    ).listen(onGpsTick, onError: (e) {
      service.invoke('tick', {'error': e.toString()});
    });
    setNotif('Tracker Voice', 'Driving detected — tracking speed');
  }

  Future<void> disarmGps({String? reason}) async {
    await posSub?.cancel();
    posSub = null;
    await tts.stop();
    lastOver = null;
    service.invoke('tick', {'speed': 0, 'unit': unitShort(), 'limit': limitInUserUnit(), 'over': false, 'paused': true});
    try {
      await FlutterOverlayWindow.shareData(
          {'speed': 0, 'unit': unitShort(), 'limit': limitInUserUnit(), 'over': false, 'paused': true});
    } catch (_) {}
    setNotif('Tracker Voice',
        reason ?? 'Waiting for drive detection (saving battery)');
  }

  Future<void> stop() async {
    await posSub?.cancel();
    posSub = null;
    await activitySub?.cancel();
    activitySub = null;
    await tts.stop();
    limitService.clearCache();
    try {
      await FlutterOverlayWindow.closeOverlay();
    } catch (_) {}
    service.stopSelf();
  }

  service.on('stopService').listen((_) => stop());

  service.on('updateSettings').listen((data) {
    if (data == null) return;
    if (data['unitIdx'] is int) unitIdx = data['unitIdx'] as int;
    if (data.containsKey('limitKmh')) {
      final v = data['limitKmh'];
      limitKmh = v is int ? v : null;
    }
    if (data['autoMode'] is bool) {
      autoMode = data['autoMode'] as bool;
      if (!autoMode) autoRoadName = null;
    }
    if (data['driveDetect'] is bool) {
      final newVal = data['driveDetect'] as bool;
      if (newVal != driveDetect) {
        driveDetect = newVal;
        // Flip arming based on new policy
        if (!driveDetect) {
          armed = true;
          armGps();
        } else {
          // go back to waiting for activity
          armed = false;
          lastVehicleAt = null;
          disarmGps();
        }
      }
    }
  });

  if (service is AndroidServiceInstance) {
    service.setAsForegroundService();
  }

  // Reset limit change tracking on service startup
  lastKnownLimitKmh = null;
  lastKnownRoadName = null;

  // ── Kick off either full tracking or activity-gated tracking ──
  if (armed) {
    await armGps();
  } else {
    setNotif('Tracker Voice', 'Waiting for drive detection…');
  }

  // Subscribe to activity updates (always — cheap, it's OS-driven)
  if (driveDetect) {
    try {
      activitySub = ar.FlutterActivityRecognition.instance.activityStream.listen(
        (activity) async {
          final isVehicle = activity.type == ar.ActivityType.IN_VEHICLE;
          final isBikeOrVehicle = isVehicle ||
              activity.type == ar.ActivityType.ON_BICYCLE;
          final high = activity.confidence == ar.ActivityConfidence.HIGH ||
              activity.confidence == ar.ActivityConfidence.MEDIUM;
          if (isBikeOrVehicle && high) {
            lastVehicleAt = DateTime.now();
            if (!armed) {
              armed = true;
              await armGps();
            }
          } else if (armed) {
            // Only disarm if we've been non-vehicle for a while
            final since = lastVehicleAt;
            if (since == null ||
                DateTime.now().difference(since) > _disarmAfterIdle) {
              armed = false;
              await disarmGps();
            }
          }
        },
        onError: (_) {
          // If activity stream fails, fall back to always-armed
          if (!armed) {
            armed = true;
            armGps();
          }
        },
      );
    } catch (_) {
      // Plugin failed (Play Services missing?) — fall back to always-armed
      armed = true;
      if (posSub == null) await armGps();
    }
  }
}

import 'dart:async';
import 'dart:ui';

import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Shared-preference keys (kept in sync with main.dart)
const _prefUnit = 'unit';
const _prefLimitKmh = 'limit_kmh';

const _notifChannelId = 'tracker_voice_service';
const _notifId = 4277;

const _overspeedRepeat = Duration(seconds: 10);

Future<void> initializeBackgroundService() async {
  final service = FlutterBackgroundService();
  await service.configure(
    androidConfiguration: AndroidConfiguration(
      onStart: onServiceStart,
      autoStart: false,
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
  final tts = FlutterTts();
  await tts.setSpeechRate(0.5);
  await tts.setVolume(1.0);

  // Unit is stored as SpeedUnit.values index in shared_preferences (0 = kmh, 1 = mph)
  int unitIdx = prefs.getInt(_prefUnit) ?? 0;
  int? limitKmh = prefs.getInt(_prefLimitKmh);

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

  DateTime? lastOver;
  StreamSubscription<Position>? posSub;

  Future<void> stop() async {
    await posSub?.cancel();
    posSub = null;
    await tts.stop();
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
  });

  // Notify the service is up and running
  if (service is AndroidServiceInstance) {
    service.setAsForegroundService();
    service.setForegroundNotificationInfo(
      title: 'Tracker Voice',
      content: 'Monitoring speed in the background',
    );
  }

  // Start GPS
  posSub = Geolocator.getPositionStream(
    locationSettings: const LocationSettings(
      accuracy: LocationAccuracy.best,
      distanceFilter: 0,
    ),
  ).listen((pos) async {
    final mps = pos.speed.isFinite && pos.speed > 0 ? pos.speed : 0.0;
    final display = toDisplay(mps);
    final rounded = display.round();
    final limitDisp = limitInUserUnit();
    final over = limitDisp != null && rounded > limitDisp;

    // Push to UI + overlay
    final payload = {
      'speed': rounded,
      'unit': unitShort(),
      'limit': limitDisp,
      'over': over,
    };
    service.invoke('tick', payload);
    try {
      await FlutterOverlayWindow.shareData(payload);
    } catch (_) {}

    // Voice cautions (same phrasing as foreground)
    if (over) {
      final diff = rounded - limitDisp;
      final now = DateTime.now();
      final first = lastOver == null;
      final canRepeat = !first && now.difference(lastOver!) >= _overspeedRepeat;
      if (first) {
        await tts.speak(
            'You are now above the speed limit. You are $diff ${unitSpoken()} above. Please reduce your speed.');
        lastOver = now;
      } else if (canRepeat) {
        await tts.speak(
            'You are $diff ${unitSpoken()} above the limit. Please reduce your speed.');
        lastOver = now;
      }
      // Update notification content
      if (service is AndroidServiceInstance) {
        service.setForegroundNotificationInfo(
          title: 'Tracker Voice — OVER LIMIT',
          content: 'You are $diff ${unitShort()} above the limit',
        );
      }
    } else {
      if (lastOver != null) {
        await tts.speak('Within the speed limit.');
        lastOver = null;
      }
      if (service is AndroidServiceInstance) {
        service.setForegroundNotificationInfo(
          title: 'Tracker Voice',
          content: limitDisp == null
              ? 'Speed $rounded ${unitShort()} — no limit set'
              : 'Speed $rounded / $limitDisp ${unitShort()}',
        );
      }
    }
  }, onError: (e) {
    service.invoke('tick', {'error': e.toString()});
  });
}

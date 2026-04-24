import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_activity_recognition/flutter_activity_recognition.dart'
    as ar;
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'background_service.dart';
import 'contact_dialog.dart';
import 'disclaimer_dialog.dart';
import 'speed_limit_service.dart';

bool get _canRunBackground => !kIsWeb && Platform.isAndroid;

// True on iPhone/iPad — whether we're running as an iOS native build or as
// a PWA / Safari page (Flutter sets defaultTargetPlatform from the UA on web).
bool get _isIOS {
  if (kIsWeb) return defaultTargetPlatform == TargetPlatform.iOS;
  return Platform.isIOS;
}

// True when visiting the PWA from an Android browser (not the installed APK).
bool get _isAndroidWeb =>
    kIsWeb && defaultTargetPlatform == TargetPlatform.android;

const _apkDownloadUrl =
    'https://github.com/Olamidedurodola/tracker-voice/releases/download/latest/app-release.apk';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (_canRunBackground) {
    await initializeBackgroundService();
  }
  runApp(const TrackerVoiceApp());
}

class TrackerVoiceApp extends StatelessWidget {
  const TrackerVoiceApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tracker Voice',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.indigo,
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const HomeScreen(),
    );
  }
}

enum SpeedUnit { kmh, mph }

enum AutoStatus { idle, searching, offline, noData, found }

enum OverlaySize { small, medium, large }

extension OverlaySizeX on OverlaySize {
  int get width {
    switch (this) {
      case OverlaySize.small:
        return 200;
      case OverlaySize.medium:
        return 260;
      case OverlaySize.large:
        return 320;
    }
  }

  int get height {
    switch (this) {
      case OverlaySize.small:
        return 70;
      case OverlaySize.medium:
        return 90;
      case OverlaySize.large:
        return 110;
    }
  }

  String get label {
    switch (this) {
      case OverlaySize.small:
        return 'S';
      case OverlaySize.medium:
        return 'M';
      case OverlaySize.large:
        return 'L';
    }
  }
}

extension SpeedUnitX on SpeedUnit {
  String get label => this == SpeedUnit.kmh ? 'km/h' : 'mph';
  String get spoken =>
      this == SpeedUnit.kmh ? 'kilometers per hour' : 'miles per hour';
  double fromMps(double mps) =>
      this == SpeedUnit.kmh ? mps * 3.6 : mps * 2.2369362920544;
  int fromKmh(int kmh) =>
      this == SpeedUnit.kmh ? kmh : (kmh / 1.609344).round();
  int toKmh(int value) =>
      this == SpeedUnit.kmh ? value : (value * 1.609344).round();
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const _prefUnit = 'unit';
  static const _prefLimitKmh = 'limit_kmh';
  static const _prefAuto = 'auto_mode';
  static const _prefDisclaimer = 'disclaimer_accepted_v1';
  static const _prefWakeOnDrive = 'wake_on_drive';
  static const _prefBgMode = 'background_mode';
  static const _prefDriveDetect = 'drive_detect';
  static const _prefOverlaySize = 'overlay_size'; // 0=small,1=medium,2=large
  static const _prefOverlayX = 'overlay_x';
  static const _prefOverlayY = 'overlay_y';
  static const _prefIosNoticeDismissed = 'ios_notice_dismissed_v1';
  static const _prefApkBannerDismissed = 'apk_banner_dismissed_v1';
  static const _overspeedRepeat = Duration(seconds: 10);
  static const _autoMinInterval = Duration(seconds: 10);
  static const _autoMaxInterval = Duration(seconds: 60);
  static const _autoMinMoveMeters = 15.0;
  // Motion threshold: sustained speed > this km/h for N consecutive readings.
  static const _wakeSpeedKmh = 12.0;
  static const _wakeReadingsNeeded = 3;

  final FlutterTts _tts = FlutterTts();
  final SpeedLimitService _limitService = SpeedLimitService();
  StreamSubscription<Position>? _posSub;
  StreamSubscription<Position>? _idleSub;
  SharedPreferences? _prefs;

  SpeedUnit _unit = SpeedUnit.kmh;
  int? _limitKmh;
  bool _autoMode = true;
  bool _wakeOnDrive = false;
  bool _bgMode = false;
  bool _driveDetect = true;
  bool _iosNoticeDismissed = false;
  bool _apkBannerDismissed = false;
  OverlaySize _overlaySize = OverlaySize.medium;
  Timer? _overlayPositionTimer;
  StreamSubscription? _bgTickSub;
  int _fastReadings = 0;
  double _currentSpeed = 0;
  final List<double> _speedWindow = [];
  DateTime? _lastOverspeedAnnouncement;
  bool _tracking = false;
  String _status = 'Tap Start to begin';
  AutoStatus _autoStatus = AutoStatus.idle;

  // ── Session summary tracking ─────────────────────────────────────────────
  DateTime? _sessionStart;
  int _overspeedEventCount = 0;   // distinct times we crossed into over-limit
  double _maxSpeedSession = 0;    // peak speed (user unit) this session
  double _maxOverspeedAmount = 0; // peak amount above limit (user unit)
  Duration _totalOverLimitTime = Duration.zero;
  DateTime? _overLimitSince;      // when the current over-limit streak started
  final Set<String> _overspeedRoads = {}; // road names where we were over
  String? _autoRoadName;

  // ── Real-time limit change tracking ──────────────────────────────────────
  int? _lastKnownLimitKmh;      // last announced/tracked limit (to detect changes)
  String? _lastKnownRoadName;   // last announced road name

  DateTime? _lastAutoQueryAt;
  double? _lastAutoLat;
  double? _lastAutoLon;
  bool _autoInFlight = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _prefs = await SharedPreferences.getInstance();
    final unitIdx = _prefs!.getInt(_prefUnit) ?? 0;
    final savedLimit = _prefs!.getInt(_prefLimitKmh);
    final auto = _prefs!.getBool(_prefAuto) ?? true;
    final wake = _prefs!.getBool(_prefWakeOnDrive) ?? false;
    final bg = _prefs!.getBool(_prefBgMode) ?? false;
    final drive = _prefs!.getBool(_prefDriveDetect) ?? true;
    final sizeIdx = _prefs!.getInt(_prefOverlaySize) ?? 1;
    final iosDismissed = _prefs!.getBool(_prefIosNoticeDismissed) ?? false;
    final apkDismissed = _prefs!.getBool(_prefApkBannerDismissed) ?? false;
    await _tts.setSpeechRate(0.5);
    await _tts.setVolume(1.0);
    await _tts.setLanguage('en-US');
    // If the service is already running (app reopened while service alive),
    // reflect that and re-subscribe to its ticks.
    if (_canRunBackground && bg) {
      final running = await FlutterBackgroundService().isRunning();
      if (running) {
        _bgMode = true;
        _subscribeBgTicks();
      }
    }
    setState(() {
      _unit = SpeedUnit.values[unitIdx];
      _limitKmh = savedLimit;
      _autoMode = auto;
      _wakeOnDrive = wake;
      _driveDetect = drive;
      _overlaySize = OverlaySize.values[sizeIdx.clamp(0, 2)];
      _iosNoticeDismissed = iosDismissed;
      _apkBannerDismissed = apkDismissed;
    });
    if (_prefs!.getBool(_prefDisclaimer) != true) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _showDisclaimer());
    } else if (_wakeOnDrive && !_bgMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _startIdleWatcher());
    }
  }

  StreamSubscription? _bgAutoLimitSub;

  void _subscribeBgTicks() {
    _bgTickSub?.cancel();
    _bgAutoLimitSub?.cancel();
    final svc = FlutterBackgroundService();
    _bgTickSub = svc.on('tick').listen((data) {
      if (!mounted || data == null) return;
      final s = data['speed'];
      if (s is int) {
        setState(() {
          _currentSpeed = s.toDouble();
          _tracking = true;
          _status = 'Background tracking…';
        });
      }
    });
    _bgAutoLimitSub = svc.on('autoLimit').listen((data) async {
      if (!mounted || data == null) return;
      final kmh = data['limitKmh'];
      final road = data['roadName'];
      if (kmh is int) {
        setState(() {
          _limitKmh = kmh;
          _autoStatus = AutoStatus.found;
          if (road is String) _autoRoadName = road;
        });
        await _prefs?.setInt(_prefLimitKmh, kmh);
      }
    });
  }

  Future<void> _pushSettingsToService() async {
    if (!_bgMode) return;
    FlutterBackgroundService().invoke('updateSettings', {
      'unitIdx': _unit.index,
      'limitKmh': _limitKmh,
      'autoMode': _autoMode,
      'driveDetect': _driveDetect,
    });
  }

  Future<void> _setDriveDetect(bool on) async {
    setState(() => _driveDetect = on);
    await _prefs?.setBool(_prefDriveDetect, on);
    await _pushSettingsToService();
    if (on && _bgMode) {
      // Make sure we have AR permission
      await _ensureActivityRecognitionPermission(silent: false);
    }
  }

  Future<void> _saveOverlayPosition() async {
    try {
      final pos = await FlutterOverlayWindow.getOverlayPosition();
      await _prefs?.setDouble(_prefOverlayX, pos.x);
      await _prefs?.setDouble(_prefOverlayY, pos.y);
    } catch (_) {
      // Overlay not active — nothing to save
    }
  }

  void _startOverlayPositionPolling() {
    _overlayPositionTimer?.cancel();
    _overlayPositionTimer =
        Timer.periodic(const Duration(seconds: 20), (_) => _saveOverlayPosition());
  }

  Future<void> _setOverlaySize(OverlaySize s) async {
    setState(() => _overlaySize = s);
    await _prefs?.setInt(_prefOverlaySize, s.index);
    if (_bgMode) {
      try {
        await FlutterOverlayWindow.resizeOverlay(s.width, s.height, true);
      } catch (_) {}
    }
  }

  Future<bool> _ensureActivityRecognitionPermission({bool silent = true}) async {
    if (!_canRunBackground) return false;
    try {
      final perm = await ar.FlutterActivityRecognition.instance.checkPermission();
      if (perm == ar.ActivityPermission.GRANTED) return true;
      if (silent) return false;
      final req = await ar.FlutterActivityRecognition.instance.requestPermission();
      return req == ar.ActivityPermission.GRANTED;
    } catch (_) {
      return false;
    }
  }

  Future<void> _setBgMode(bool on) async {
    if (!_canRunBackground) return;
    if (on) {
      // Must have location permission first
      final ok = await _ensurePermission();
      if (!ok) return;
      // Overlay permission (SYSTEM_ALERT_WINDOW)
      final hasOverlay = await FlutterOverlayWindow.isPermissionGranted();
      if (!hasOverlay) {
        await FlutterOverlayWindow.requestPermission();
        final nowHas = await FlutterOverlayWindow.isPermissionGranted();
        if (!nowHas) {
          if (mounted) {
            setState(() =>
                _status = 'Overlay permission needed for background mode');
          }
          return;
        }
      }
      // Android 13+ notification permission
      await Permission.notification.request();
      // ActivityRecognition (optional — only matters if drive-detect is on)
      if (_driveDetect) {
        await _ensureActivityRecognitionPermission(silent: false);
      }
      // Stop foreground tracking if active — service will take over
      if (_tracking) await _stop();
      await _stopIdleWatcher();
      await _prefs?.setBool(_prefBgMode, true);
      setState(() => _bgMode = true);
      final started = await FlutterBackgroundService().startService();
      if (!started) {
        if (mounted) {
          setState(() {
            _bgMode = false;
            _status = 'Could not start background service';
          });
        }
        await _prefs?.setBool(_prefBgMode, false);
        return;
      }
      _subscribeBgTicks();
      await _pushSettingsToService();
      // Float the overlay pill at remembered size + position
      try {
        final savedX = _prefs?.getDouble(_prefOverlayX);
        final savedY = _prefs?.getDouble(_prefOverlayY);
        await FlutterOverlayWindow.showOverlay(
          enableDrag: true,
          overlayTitle: 'Tracker Voice',
          overlayContent: 'Speed',
          flag: OverlayFlag.defaultFlag,
          visibility: NotificationVisibility.visibilityPublic,
          positionGravity: PositionGravity.auto,
          height: _overlaySize.height,
          width: _overlaySize.width,
          startPosition: (savedX != null && savedY != null)
              ? OverlayPosition(savedX, savedY)
              : null,
        );
      } catch (_) {}
      // Start polling position so we can remember where the user dragged it
      _startOverlayPositionPolling();
    } else {
      await _bgTickSub?.cancel();
      await _bgAutoLimitSub?.cancel();
      _bgTickSub = null;
      _bgAutoLimitSub = null;
      // Capture where the user left the overlay, so next time it's remembered
      await _saveOverlayPosition();
      _overlayPositionTimer?.cancel();
      _overlayPositionTimer = null;
      FlutterBackgroundService().invoke('stopService');
      try {
        await FlutterOverlayWindow.closeOverlay();
      } catch (_) {}
      await _prefs?.setBool(_prefBgMode, false);
      setState(() {
        _bgMode = false;
        _tracking = false;
        _currentSpeed = 0;
        _status = _wakeOnDrive ? 'Watching for motion…' : 'Tap Start to begin';
      });
      if (_wakeOnDrive) _startIdleWatcher();
    }
  }

  Future<void> _dismissIosNotice() async {
    setState(() => _iosNoticeDismissed = true);
    await _prefs?.setBool(_prefIosNoticeDismissed, true);
  }

  Future<void> _dismissApkBanner() async {
    setState(() => _apkBannerDismissed = true);
    await _prefs?.setBool(_prefApkBannerDismissed, true);
  }

  Future<void> _showDisclaimer() async {
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const DisclaimerDialog(),
    );
    if (accepted == true) {
      await _prefs?.setBool(_prefDisclaimer, true);
      if (_wakeOnDrive && !_tracking) _startIdleWatcher();
    }
  }

  Future<void> _openUrl(String url) async {
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  Future<void> _openContactDialog() async {
    await showDialog(
      context: context,
      builder: (_) => const ContactDialog(),
    );
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _idleSub?.cancel();
    _bgTickSub?.cancel();
    _bgAutoLimitSub?.cancel();
    _overlayPositionTimer?.cancel();
    WakelockPlus.disable();
    super.dispose();
  }

  Future<void> _startIdleWatcher() async {
    if (_idleSub != null || _tracking) return;
    final ok = await _ensurePermission(silent: true);
    if (!ok) return;
    _fastReadings = 0;
    _idleSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.medium,
        distanceFilter: 10,
      ),
    ).listen(_onIdlePosition, onError: (_) {});
    if (mounted) setState(() => _status = 'Watching for motion…');
  }

  Future<void> _stopIdleWatcher() async {
    await _idleSub?.cancel();
    _idleSub = null;
    _fastReadings = 0;
  }

  void _onIdlePosition(Position pos) {
    final kmh = (pos.speed.isFinite && pos.speed > 0 ? pos.speed : 0.0) * 3.6;
    if (kmh >= _wakeSpeedKmh) {
      _fastReadings++;
      if (_fastReadings >= _wakeReadingsNeeded) {
        _autoStartFromMotion();
      }
    } else {
      _fastReadings = 0;
    }
  }

  Future<void> _autoStartFromMotion() async {
    await _stopIdleWatcher();
    await _start();
    if (mounted && _tracking) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Auto-started — motion detected')),
      );
    }
  }

  Future<void> _setWakeOnDrive(bool on) async {
    setState(() => _wakeOnDrive = on);
    await _prefs?.setBool(_prefWakeOnDrive, on);
    if (on && !_tracking) {
      await _startIdleWatcher();
    } else {
      await _stopIdleWatcher();
      if (!_tracking && mounted) {
        setState(() => _status = 'Tap Start to begin');
      }
    }
  }

  Future<void> _toggleTracking() async {
    if (_tracking) {
      await _stop();
    } else {
      await _start();
    }
  }

  Future<void> _start() async {
    final ok = await _ensurePermission();
    if (!ok) return;
    await _stopIdleWatcher();
    await WakelockPlus.enable();

    // ── Web audio unlock ────────────────────────────────────────────────────
    // Browsers enforce an autoplay policy: audio started outside a user gesture
    // (e.g. from a GPS stream callback) is silently blocked. Calling speak()
    // here — inside the Start button tap, which IS a user gesture — unlocks the
    // audio context so all subsequent TTS calls from _onPosition work.
    if (kIsWeb) {
      await _tts.speak(' ');
      await Future.delayed(const Duration(milliseconds: 300));
      await _tts.stop();
    }

    _posSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 0,
      ),
    ).listen(_onPosition, onError: (e) {
      setState(() => _status = 'Location error: $e');
    });
    _speedWindow.clear();
    // Reset session summary counters
    _sessionStart = DateTime.now();
    _overspeedEventCount = 0;
    _maxSpeedSession = 0;
    _maxOverspeedAmount = 0;
    _totalOverLimitTime = Duration.zero;
    _overLimitSince = null;
    _overspeedRoads.clear();
    // Reset limit change tracking
    _lastKnownLimitKmh = null;
    _lastKnownRoadName = null;
    setState(() {
      _tracking = true;
      _status = 'Tracking…';
      _lastOverspeedAnnouncement = null;
    });
  }

  Future<void> _stop() async {
    await _posSub?.cancel();
    _posSub = null;
    await _tts.stop();
    await WakelockPlus.disable();

    // Clear map-matching cache
    _limitService.clearCache();

    // Close any open over-limit streak before showing the summary
    if (_overLimitSince != null) {
      _totalOverLimitTime += DateTime.now().difference(_overLimitSince!);
      _overLimitSince = null;
    }

    final sessionDuration = _sessionStart != null
        ? DateTime.now().difference(_sessionStart!)
        : Duration.zero;

    setState(() {
      _tracking = false;
      _currentSpeed = 0;
      _status = _wakeOnDrive ? 'Watching for motion…' : 'Stopped';
    });

    // Show summary if the session was at least 10 seconds long
    if (mounted && sessionDuration.inSeconds >= 10) {
      await showDialog<void>(
        context: context,
        builder: (_) => _SessionSummaryDialog(
          duration: sessionDuration,
          overspeedCount: _overspeedEventCount,
          maxSpeed: _maxSpeedSession,
          maxOverspeed: _maxOverspeedAmount,
          totalOverLimitTime: _totalOverLimitTime,
          overspeedRoads: List<String>.from(_overspeedRoads),
          unit: _unit,
        ),
      );
    }

    if (_wakeOnDrive) {
      _startIdleWatcher();
    }
  }

  void _checkAndAnnounceSpeedLimitChange(
      int? newLimitKmh, String? newRoadName, bool isDefault) {
    // Only announce if:
    // 1. We have a new limit (not null)
    // 2. It's different from the last known limit OR the road name changed
    // 3. We're actually tracking
    if (!_tracking || newLimitKmh == null) return;

    final limitInUserUnit = _unit.fromKmh(newLimitKmh);
    final changed = newLimitKmh != _lastKnownLimitKmh ||
        newRoadName != _lastKnownRoadName;

    if (changed) {
      _lastKnownLimitKmh = newLimitKmh;
      _lastKnownRoadName = newRoadName;

      // Build announcement
      String announcement;
      if (newRoadName != null && newRoadName.isNotEmpty) {
        announcement =
            'Speed limit on $newRoadName is $limitInUserUnit ${_unit.spoken}.';
      } else {
        announcement = 'Speed limit is $limitInUserUnit ${_unit.spoken}.';
      }

      // Add note if this is a fallback (estimated) limit
      if (isDefault) {
        announcement += ' Based on road type.';
      }

      _speak(announcement);
    }
  }

  Future<bool> _ensurePermission({bool silent = false}) async {
    final enabled = await Geolocator.isLocationServiceEnabled();
    if (!enabled) {
      if (!silent) setState(() => _status = 'Location services are disabled');
      return false;
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      if (silent) return false;
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      if (!silent) setState(() => _status = 'Location permission denied');
      return false;
    }
    return true;
  }

  void _onPosition(Position pos) {
    final mps = pos.speed.isFinite && pos.speed > 0 ? pos.speed : 0.0;
    final rawDisplay = _unit.fromMps(mps);

    // 3-reading rolling average to smooth GPS spikes
    _speedWindow.add(rawDisplay);
    if (_speedWindow.length > 3) _speedWindow.removeAt(0);
    final smoothed =
        _speedWindow.reduce((a, b) => a + b) / _speedWindow.length;

    setState(() {
      _currentSpeed = smoothed;
    });

    if (_autoMode && _shouldQueryAuto(pos)) {
      _fetchAutoLimit(pos);
    }

    // ── Announce real-time limit changes ────────────────────────────────────
    // When the limit changes (entering a new road), announce it immediately
    if (_autoMode && _limitKmh != null) {
      _checkAndAnnounceSpeedLimitChange(
        _limitKmh,
        _autoRoadName,
        false, // not a fallback (came from OSM query)
      );
    }

    final rounded = smoothed.round();
    final limitInUserUnit = _limitKmh == null ? null : _unit.fromKmh(_limitKmh!);
    final overspeeding = limitInUserUnit != null && rounded > limitInUserUnit;

    // ── Session summary: track peak speed every tick ────────────────────────
    if (smoothed > _maxSpeedSession) _maxSpeedSession = smoothed;

    if (overspeeding) {
      final diff = rounded - limitInUserUnit;
      final now = DateTime.now();
      final isFirst = _lastOverspeedAnnouncement == null;
      final canRepeat = !isFirst &&
          now.difference(_lastOverspeedAnnouncement!) >= _overspeedRepeat;
      if (isFirst) {
        _speak(_firstOverspeedLine(diff, limitInUserUnit));
        _lastOverspeedAnnouncement = now;
        // ── Summary: new overspeed event ──────────────────────────────────
        _overspeedEventCount++;
        _overLimitSince ??= now;
        if (diff > _maxOverspeedAmount) _maxOverspeedAmount = diff.toDouble();
        if (_autoRoadName != null && _autoRoadName!.isNotEmpty) {
          _overspeedRoads.add(_autoRoadName!);
        }
      } else if (canRepeat) {
        _speak(_repeatOverspeedLine(diff));
        _lastOverspeedAnnouncement = now;
        // ── Summary: update peak overspeed while still over ───────────────
        if (diff > _maxOverspeedAmount) _maxOverspeedAmount = diff.toDouble();
      }
      return;
    }

    // ── Summary: just dropped back under the limit ──────────────────────────
    if (_overLimitSince != null) {
      _totalOverLimitTime +=
          DateTime.now().difference(_overLimitSince!);
      _overLimitSince = null;
    }

    if (_lastOverspeedAnnouncement != null) {
      _speak('Within the speed limit.');
      _lastOverspeedAnnouncement = null;
    }
  }

  String _firstOverspeedLine(int diff, int limit) {
    final road = _autoRoadName;
    if (road != null && road.isNotEmpty) {
      return 'On $road, the speed limit is $limit ${_unit.spoken}. '
          'You are $diff above. Please reduce your speed.';
    }
    return 'You are now above the speed limit. '
        'You are $diff ${_unit.spoken} above. Please reduce your speed.';
  }

  String _repeatOverspeedLine(int diff) {
    final road = _autoRoadName;
    if (road != null && road.isNotEmpty) {
      return 'Still $diff ${_unit.spoken} above the limit on $road. '
          'Please reduce your speed.';
    }
    return 'You are $diff ${_unit.spoken} above the limit. '
        'Please reduce your speed.';
  }

  bool _shouldQueryAuto(Position pos) {
    if (_autoInFlight) return false;
    final now = DateTime.now();
    if (_lastAutoQueryAt == null) return true;
    final age = now.difference(_lastAutoQueryAt!);
    if (age < _autoMinInterval) return false;
    if (age >= _autoMaxInterval) return true;
    if (_lastAutoLat != null && _lastAutoLon != null) {
      final dist = Geolocator.distanceBetween(
          _lastAutoLat!, _lastAutoLon!, pos.latitude, pos.longitude);
      if (dist >= _autoMinMoveMeters) return true;
    }
    return false;
  }

  Future<void> _fetchAutoLimit(Position pos) async {
    _autoInFlight = true;
    _lastAutoQueryAt = DateTime.now();
    _lastAutoLat = pos.latitude;
    _lastAutoLon = pos.longitude;
    setState(() => _autoStatus = AutoStatus.searching);
    try {
      // Use map-matching to snap to the best road (with hysteresis)
      final snappedRoad =
          await _limitService.snapToRoad(pos.latitude, pos.longitude);
      if (!mounted) return;
      if (snappedRoad == null) {
        setState(() => _autoStatus = AutoStatus.offline);
      } else {
        setState(() {
          _limitKmh = snappedRoad.speedLimitKmh;
          _autoRoadName = snappedRoad.roadName;
          _autoStatus = AutoStatus.found;
        });
        if (snappedRoad.speedLimitKmh != null) {
          await _prefs?.setInt(_prefLimitKmh, snappedRoad.speedLimitKmh!);
          await _pushSettingsToService();
        }
      }
    } finally {
      _autoInFlight = false;
    }
  }

  void _speak(String text) {
    // Fire-and-forget: don't await speak() so GPS stream doesn't lag.
    // On web, calling stop() when nothing is playing can interfere with the
    // unlocked audio context. Only interrupt if already mid-speech.
    if (!kIsWeb) _tts.stop(); // don't await
    _tts.speak(text).catchError((_) {
      // TTS failed; swallow and continue (don't crash the GPS stream)
    });
  }

  Future<void> _setUnit(SpeedUnit u) async {
    setState(() => _unit = u);
    await _prefs?.setInt(_prefUnit, u.index);
    await _pushSettingsToService();
  }

  Future<void> _setAutoMode(bool on) async {
    setState(() {
      _autoMode = on;
      if (!on) _autoStatus = AutoStatus.idle;
    });
    await _prefs?.setBool(_prefAuto, on);
  }

  Future<void> _editLimit() async {
    final currentInUnit =
        _limitKmh == null ? '' : _unit.fromKmh(_limitKmh!).toString();
    final controller = TextEditingController(text: currentInUnit);
    final result = await showDialog<int?>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Speed limit (${_unit.label})'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(hintText: 'e.g. 70'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, -1),
            child: const Text('Clear'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final v = int.tryParse(controller.text.trim());
              Navigator.pop(ctx, v);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (result == null) return;
    if (result == -1) {
      setState(() => _limitKmh = null);
      await _prefs?.remove(_prefLimitKmh);
    } else if (result > 0) {
      final kmh = _unit.toKmh(result);
      setState(() {
        _limitKmh = kmh;
        _autoMode = false;
        _autoStatus = AutoStatus.idle;
      });
      await _prefs?.setInt(_prefLimitKmh, kmh);
      await _prefs?.setBool(_prefAuto, false);
    }
    await _pushSettingsToService();
  }

  @override
  Widget build(BuildContext context) {
    final speedText = _currentSpeed.toStringAsFixed(0);
    final limitInUserUnit =
        _limitKmh == null ? null : _unit.fromKmh(_limitKmh!);
    final overLimit =
        limitInUserUnit != null && _currentSpeed.round() > limitInUserUnit;

    final String limitLabel;
    if (_autoMode) {
      switch (_autoStatus) {
        case AutoStatus.searching:
          limitLabel = 'Auto · searching…';
          break;
        case AutoStatus.offline:
          limitLabel = limitInUserUnit == null
              ? 'Auto · offline'
              : 'Auto · offline · $limitInUserUnit ${_unit.label}';
          break;
        case AutoStatus.noData:
          limitLabel = limitInUserUnit == null
              ? 'Auto · no data here'
              : 'Auto · no data · $limitInUserUnit ${_unit.label}';
          break;
        case AutoStatus.found:
          final road = _autoRoadName == null ? '' : ' · $_autoRoadName';
          limitLabel = 'Auto · $limitInUserUnit ${_unit.label}$road';
          break;
        case AutoStatus.idle:
          limitLabel = limitInUserUnit == null
              ? 'Auto · waiting for GPS'
              : 'Auto · $limitInUserUnit ${_unit.label}';
          break;
      }
    } else {
      limitLabel = limitInUserUnit == null
          ? 'Not set'
          : '$limitInUserUnit ${_unit.label}';
    }

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.asset('assets/logo.png', width: 32, height: 32),
            const SizedBox(width: 10),
            const Text('Tracker Voice'),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Set speed limit',
            onPressed: _editLimit,
            icon: const Icon(Icons.speed),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_isIOS && !_iosNoticeDismissed) ...[
              const SizedBox(height: 8),
              _IosNoticeCard(onDismiss: _dismissIosNotice),
            ],
            if (_isAndroidWeb && !_apkBannerDismissed) ...[
              const SizedBox(height: 8),
              _ApkDownloadBanner(
                onDownload: () => _openUrl(_apkDownloadUrl),
                onDismiss: _dismissApkBanner,
              ),
            ],
            const SizedBox(height: 20),
            Center(
              child: Column(
                children: [
                  Text(
                    speedText,
                    style: TextStyle(
                      fontSize: 160,
                      fontWeight: FontWeight.w700,
                      height: 1,
                      color: overLimit ? Colors.redAccent : null,
                    ),
                  ),
                  Text(
                    _unit.label,
                    style: const TextStyle(fontSize: 28, color: Colors.white70),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Speed limit',
                            style: TextStyle(fontSize: 16)),
                        Flexible(
                          child: TextButton(
                            onPressed: _editLimit,
                            child: Text(
                              limitLabel,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Auto-detect from OSM',
                            style: TextStyle(fontSize: 16)),
                        Switch(
                          value: _autoMode,
                          onChanged: _setAutoMode,
                        ),
                      ],
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Flexible(
                          child: Text('Auto-start while driving',
                              style: TextStyle(fontSize: 16)),
                        ),
                        Switch(
                          value: _wakeOnDrive,
                          onChanged: _setWakeOnDrive,
                        ),
                      ],
                    ),
                    if (_canRunBackground)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Flexible(
                            child: Text(
                              'Background mode (overlay on Maps)',
                              style: TextStyle(fontSize: 16),
                            ),
                          ),
                          Switch(
                            value: _bgMode,
                            onChanged: _setBgMode,
                          ),
                        ],
                      ),
                    if (_canRunBackground && _bgMode)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Flexible(
                            child: Text(
                              'Only track when driving (saves battery)',
                              style: TextStyle(fontSize: 16),
                            ),
                          ),
                          Switch(
                            value: _driveDetect,
                            onChanged: _setDriveDetect,
                          ),
                        ],
                      ),
                    if (_canRunBackground && _bgMode)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Overlay size',
                              style: TextStyle(fontSize: 16)),
                          SegmentedButton<OverlaySize>(
                            segments: const [
                              ButtonSegment(
                                  value: OverlaySize.small, label: Text('S')),
                              ButtonSegment(
                                  value: OverlaySize.medium, label: Text('M')),
                              ButtonSegment(
                                  value: OverlaySize.large, label: Text('L')),
                            ],
                            selected: {_overlaySize},
                            onSelectionChanged: (s) => _setOverlaySize(s.first),
                          ),
                        ],
                      ),
                    const Divider(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Unit', style: TextStyle(fontSize: 16)),
                        SegmentedButton<SpeedUnit>(
                          segments: const [
                            ButtonSegment(
                                value: SpeedUnit.kmh, label: Text('km/h')),
                            ButtonSegment(
                                value: SpeedUnit.mph, label: Text('mph')),
                          ],
                          selected: {_unit},
                          onSelectionChanged: (s) => _setUnit(s.first),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const Spacer(),
            Text(_status, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _bgMode ? null : _toggleTracking,
              icon: Icon(_tracking ? Icons.stop : Icons.play_arrow),
              label: Text(_bgMode
                  ? 'Background service running'
                  : (_tracking ? 'Stop' : 'Start')),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                TextButton.icon(
                  onPressed: () => _openUrl('https://buymeacoffee.com/kidgrowth'),
                  icon: const Text('☕', style: TextStyle(fontSize: 14)),
                  label: const Text('Buy me a coffee'),
                  style: TextButton.styleFrom(foregroundColor: Colors.white70),
                ),
                TextButton(
                  onPressed: _openContactDialog,
                  style: TextButton.styleFrom(foregroundColor: Colors.white70),
                  child: const Text('Developed by Jakpar'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// Shared numbered-step row used by both install cards.
class _Step extends StatelessWidget {
  final int number;
  final String text;
  const _Step(this.number, this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 20,
            height: 20,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Colors.white12,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '$number',
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: const TextStyle(fontSize: 12, height: 1.35)),
          ),
        ],
      ),
    );
  }
}

class _ApkDownloadBanner extends StatelessWidget {
  final VoidCallback onDownload;
  final VoidCallback onDismiss;
  const _ApkDownloadBanner(
      {required this.onDownload, required this.onDismiss});

  @override
  Widget build(BuildContext context) {
    return Card(
      color: const Color(0xFF1B2A1B),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Header ──────────────────────────────────────────────────────
            Row(
              children: [
                const Icon(Icons.android, size: 20, color: Color(0xFF76FF03)),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Android — get the full experience',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  onPressed: onDismiss,
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: 'Dismiss',
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              'The Android app runs in the background while Google Maps is '
              'open — voice alerts and the speed overlay work even when this '
              'screen is closed.',
              style: TextStyle(fontSize: 13, height: 1.35),
            ),
            const SizedBox(height: 10),

            // ── Option A: APK ────────────────────────────────────────────────
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: onDownload,
                icon: const Icon(Icons.download_rounded, size: 18),
                label: const Text('Download Android App (APK)'),
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF2E7D32),
                ),
              ),
            ),
            const SizedBox(height: 5),
            const _Step(1, 'Tap Download above.'),
            const _Step(2, 'Open the downloaded file from your notifications or Downloads folder.'),
            const _Step(3, 'Tap Install — if prompted, allow "Install unknown apps" for your browser.'),

            // ── Divider ──────────────────────────────────────────────────────
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  Expanded(child: Divider(color: Colors.white24)),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 10),
                    child: Text('or use the web app',
                        style: TextStyle(fontSize: 11, color: Colors.white38)),
                  ),
                  Expanded(child: Divider(color: Colors.white24)),
                ],
              ),
            ),

            // ── Option B: PWA ────────────────────────────────────────────────
            Row(
              children: [
                const Icon(Icons.add_to_home_screen,
                    size: 16, color: Colors.white54),
                const SizedBox(width: 6),
                const Text(
                  'Add to Home Screen',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Colors.white70),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const _Step(1, 'Tap the ⋮ menu (three dots) at the top-right of Chrome.'),
            const _Step(2, 'Tap "Add to Home screen" or "Install app".'),
            const _Step(3, 'Tap Add / Install — the app icon appears on your home screen.'),
            const SizedBox(height: 2),
            const Text(
              'Note: the web app works while it is open on screen. For '
              'background tracking, the Android app above is recommended.',
              style: TextStyle(fontSize: 11, color: Colors.white38, height: 1.3),
            ),
          ],
        ),
      ),
    );
  }
}

class _IosNoticeCard extends StatelessWidget {
  final VoidCallback onDismiss;
  const _IosNoticeCard({required this.onDismiss});

  @override
  Widget build(BuildContext context) {
    return Card(
      color: const Color(0xFF263238),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Header ──────────────────────────────────────────────────────
            Row(
              children: [
                const Icon(Icons.phone_iphone,
                    size: 20, color: Colors.lightBlueAccent),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'iPhone / iPad',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  onPressed: onDismiss,
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: 'Dismiss',
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),

            // ── Add to Home Screen steps ─────────────────────────────────────
            const Text(
              'Add to Home Screen for the best experience:',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 8),
            const _Step(1, 'Open this page in your browser.'),
            const _Step(2, 'Tap the Share button  at the bottom of the screen.'),
            const _Step(3, 'Scroll down and tap "Add to Home Screen".'),
            const _Step(4, 'Tap Add — the Tracker Voice icon appears on your home screen.'),

            // ── Limitation notice ────────────────────────────────────────────
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Divider(color: Colors.white24),
            ),
            const Text(
              '⚠️  Keep this in mind',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.white70),
            ),
            const SizedBox(height: 4),
            const Text(
              'iOS pauses web apps the moment you switch to another app '
              '(Maps, messages, etc.), so voice alerts will stop until you '
              'return to Tracker Voice. Keep it in the foreground while '
              'driving for alerts to work.',
              style: TextStyle(fontSize: 12, color: Colors.white70, height: 1.35),
            ),
            const SizedBox(height: 4),
            const Text(
              'A native iOS app with full background voice alerts is coming soon.',
              style: TextStyle(fontSize: 11, color: Colors.white38, height: 1.3),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Session Summary Dialog ────────────────────────────────────────────────────

class _SessionSummaryDialog extends StatelessWidget {
  final Duration duration;
  final int overspeedCount;
  final double maxSpeed;
  final double maxOverspeed;
  final Duration totalOverLimitTime;
  final List<String> overspeedRoads;
  final SpeedUnit unit;

  const _SessionSummaryDialog({
    required this.duration,
    required this.overspeedCount,
    required this.maxSpeed,
    required this.maxOverspeed,
    required this.totalOverLimitTime,
    required this.overspeedRoads,
    required this.unit,
  });

  String _formatDuration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    if (h > 0) return '${h}h ${m}m ${s}s';
    if (m > 0) return '${m}m ${s}s';
    return '${s}s';
  }

  @override
  Widget build(BuildContext context) {
    final clean = overspeedCount == 0;
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            clean ? Icons.check_circle_rounded : Icons.bar_chart_rounded,
            color: clean ? Colors.greenAccent : Colors.orangeAccent,
            size: 26,
          ),
          const SizedBox(width: 10),
          const Text('Session Summary'),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SummaryRow(
              icon: Icons.timer_outlined,
              label: 'Duration',
              value: _formatDuration(duration),
            ),
            _SummaryRow(
              icon: Icons.speed_rounded,
              label: 'Top speed',
              value: '${maxSpeed.round()} ${unit.label}',
            ),
            const Divider(height: 20),
            if (clean) ...[
              const SizedBox(height: 4),
              Row(
                children: const [
                  Icon(Icons.verified_rounded, color: Colors.greenAccent, size: 20),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Great drive! No speed limit violations detected.',
                      style: TextStyle(fontSize: 14, height: 1.4),
                    ),
                  ),
                ],
              ),
            ] else ...[
              _SummaryRow(
                icon: Icons.warning_amber_rounded,
                iconColor: Colors.orangeAccent,
                label: 'Overspeed events',
                value: '$overspeedCount',
              ),
              _SummaryRow(
                icon: Icons.arrow_upward_rounded,
                iconColor: Colors.redAccent,
                label: 'Most over limit',
                value: '+${maxOverspeed.round()} ${unit.label}',
              ),
              _SummaryRow(
                icon: Icons.hourglass_bottom_rounded,
                iconColor: Colors.orangeAccent,
                label: 'Time over limit',
                value: _formatDuration(totalOverLimitTime),
              ),
              if (overspeedRoads.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Text(
                  'Roads with violations:',
                  style: TextStyle(fontSize: 12, color: Colors.white54),
                ),
                const SizedBox(height: 4),
                ...overspeedRoads.map(
                  (r) => Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Row(
                      children: [
                        const Icon(Icons.place_outlined, size: 14, color: Colors.white38),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(r,
                              style: const TextStyle(fontSize: 13, color: Colors.white70)),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

class _SummaryRow extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final String label;
  final String value;

  const _SummaryRow({
    required this.icon,
    this.iconColor,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Icon(icon, size: 18, color: iconColor ?? Colors.white54),
          const SizedBox(width: 10),
          Expanded(
            child: Text(label,
                style: const TextStyle(fontSize: 13, color: Colors.white70)),
          ),
          Text(value,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

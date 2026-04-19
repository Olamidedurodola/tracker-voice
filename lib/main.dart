import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

void main() {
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

extension SpeedUnitX on SpeedUnit {
  String get label => this == SpeedUnit.kmh ? 'km/h' : 'mph';
  String get spoken =>
      this == SpeedUnit.kmh ? 'kilometers per hour' : 'miles per hour';
  double fromMps(double mps) =>
      this == SpeedUnit.kmh ? mps * 3.6 : mps * 2.2369362920544;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const _prefUnit = 'unit';
  static const _prefLimit = 'limit';
  static const _announceDelta = 5;
  static const _overspeedRepeat = Duration(seconds: 10);

  final FlutterTts _tts = FlutterTts();
  StreamSubscription<Position>? _posSub;
  SharedPreferences? _prefs;

  SpeedUnit _unit = SpeedUnit.kmh;
  int? _limit;
  double _currentSpeed = 0;
  double _lastAnnouncedSpeed = 0;
  DateTime? _lastOverspeedAnnouncement;
  bool _tracking = false;
  String _status = 'Tap Start to begin';

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _prefs = await SharedPreferences.getInstance();
    final unitIdx = _prefs!.getInt(_prefUnit) ?? 0;
    final savedLimit = _prefs!.getInt(_prefLimit);
    await _tts.setSpeechRate(0.5);
    await _tts.setVolume(1.0);
    setState(() {
      _unit = SpeedUnit.values[unitIdx];
      _limit = savedLimit;
    });
  }

  @override
  void dispose() {
    _posSub?.cancel();
    WakelockPlus.disable();
    super.dispose();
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
    await WakelockPlus.enable();
    _posSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 0,
      ),
    ).listen(_onPosition, onError: (e) {
      setState(() => _status = 'Location error: $e');
    });
    setState(() {
      _tracking = true;
      _status = 'Tracking…';
      _lastAnnouncedSpeed = 0;
      _lastOverspeedAnnouncement = null;
    });
  }

  Future<void> _stop() async {
    await _posSub?.cancel();
    _posSub = null;
    await _tts.stop();
    await WakelockPlus.disable();
    setState(() {
      _tracking = false;
      _currentSpeed = 0;
      _status = 'Stopped';
    });
  }

  Future<bool> _ensurePermission() async {
    final enabled = await Geolocator.isLocationServiceEnabled();
    if (!enabled) {
      setState(() => _status = 'Location services are disabled');
      return false;
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      setState(() => _status = 'Location permission denied');
      return false;
    }
    return true;
  }

  void _onPosition(Position pos) {
    final mps = pos.speed.isFinite && pos.speed > 0 ? pos.speed : 0.0;
    final displaySpeed = _unit.fromMps(mps);
    setState(() {
      _currentSpeed = displaySpeed;
    });

    final rounded = displaySpeed.round();
    final delta = (rounded - _lastAnnouncedSpeed.round()).abs();

    final limit = _limit;
    final overspeeding = limit != null && rounded > limit;

    if (overspeeding) {
      final now = DateTime.now();
      if (_lastOverspeedAnnouncement == null ||
          now.difference(_lastOverspeedAnnouncement!) >= _overspeedRepeat) {
        _speak('Slow down. $rounded ${_unit.spoken}.');
        _lastOverspeedAnnouncement = now;
        _lastAnnouncedSpeed = displaySpeed;
      }
      return;
    }

    _lastOverspeedAnnouncement = null;

    if (delta >= _announceDelta) {
      _speak('$rounded');
      _lastAnnouncedSpeed = displaySpeed;
    }
  }

  Future<void> _speak(String text) async {
    await _tts.stop();
    await _tts.speak(text);
  }

  Future<void> _setUnit(SpeedUnit u) async {
    setState(() => _unit = u);
    await _prefs?.setInt(_prefUnit, u.index);
  }

  Future<void> _editLimit() async {
    final controller = TextEditingController(text: _limit?.toString() ?? '');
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
      setState(() => _limit = null);
      await _prefs?.remove(_prefLimit);
    } else if (result > 0) {
      setState(() => _limit = result);
      await _prefs?.setInt(_prefLimit, result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final speedText = _currentSpeed.toStringAsFixed(0);
    final limitText = _limit == null ? 'Not set' : '$_limit ${_unit.label}';
    final overLimit = _limit != null && _currentSpeed.round() > _limit!;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: const Color(0xFF1A237E),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.speed, color: Colors.white, size: 22),
            ),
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
                        TextButton(
                          onPressed: _editLimit,
                          child: Text(limitText),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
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
              onPressed: _toggleTracking,
              icon: Icon(_tracking ? Icons.stop : Icons.play_arrow),
              label: Text(_tracking ? 'Stop' : 'Start'),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

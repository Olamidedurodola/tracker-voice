import 'package:flutter/material.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';

@pragma('vm:entry-point')
void overlayMain() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _OverlayApp());
}

class _OverlayApp extends StatelessWidget {
  const _OverlayApp();

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: _SpeedPill(),
    );
  }
}

class _SpeedPill extends StatefulWidget {
  const _SpeedPill();

  @override
  State<_SpeedPill> createState() => _SpeedPillState();
}

class _SpeedPillState extends State<_SpeedPill> {
  int _speed = 0;
  int? _limit;
  String _unit = 'km/h';
  bool _over = false;

  @override
  void initState() {
    super.initState();
    FlutterOverlayWindow.overlayListener.listen((data) {
      if (data is Map) {
        setState(() {
          _speed = (data['speed'] as int?) ?? _speed;
          _limit = data['limit'] as int?;
          _unit = (data['unit'] as String?) ?? _unit;
          _over = (data['over'] as bool?) ?? false;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final bg = _over ? const Color(0xFFD32F2F) : const Color(0xFF1A237E);
    return Material(
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(24),
          boxShadow: const [
            BoxShadow(
              color: Colors.black54,
              blurRadius: 8,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$_speed',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(width: 4),
            Text(
              _unit,
              style: const TextStyle(color: Colors.white70, fontSize: 11),
            ),
            if (_limit != null) ...[
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'LIM $_limit',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

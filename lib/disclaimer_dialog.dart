import 'package:flutter/material.dart';

class DisclaimerDialog extends StatefulWidget {
  const DisclaimerDialog({super.key});

  @override
  State<DisclaimerDialog> createState() => _DisclaimerDialogState();
}

class _DisclaimerDialogState extends State<DisclaimerDialog> {
  bool _accepted = false;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('Before you drive'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Tracker Voice is a supplementary tool — it does not replace your own vigilance, attention, or judgment behind the wheel.',
                style: TextStyle(fontSize: 14),
              ),
              const SizedBox(height: 14),
              _Bullet(
                'Speed limits are detected from OpenStreetMap and refresh roughly every 60 seconds. Data may be missing, outdated, or inaccurate for some roads. Always obey posted road signs.',
              ),
              _Bullet(
                'GPS speed can be briefly inaccurate in tunnels, tall buildings, or poor signal areas.',
              ),
              _Bullet(
                'Always follow local traffic laws and use your own judgment. You are responsible for safe driving.',
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _accepted,
                onChanged: (v) => setState(() => _accepted = v ?? false),
                title: const Text('I understand and accept'),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: _accepted ? () => Navigator.of(context).pop(true) : null,
            child: const Text('Continue'),
          ),
        ],
      ),
    );
  }
}

class _Bullet extends StatelessWidget {
  final String text;
  const _Bullet(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('• ', style: TextStyle(fontSize: 14)),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
        ],
      ),
    );
  }
}

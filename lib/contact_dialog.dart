import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

// Sign up at https://web3forms.com with ola@jakpar.com, copy the access key,
// and paste it below. Until a real key is set, submissions will show an error.
const _web3FormsAccessKey = 'YOUR_WEB3FORMS_KEY';
const _seeOurWorkUrl = 'https://jakpar.com/jakpar-work';

class ContactDialog extends StatefulWidget {
  const ContactDialog({super.key});

  @override
  State<ContactDialog> createState() => _ContactDialogState();
}

class _ContactDialogState extends State<ContactDialog> {
  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _msgCtrl = TextEditingController();
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _msgCtrl.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final name = _nameCtrl.text.trim();
    final email = _emailCtrl.text.trim();
    final msg = _msgCtrl.text.trim();
    if (name.isEmpty || email.isEmpty || msg.isEmpty) {
      setState(() => _error = 'Please fill all fields');
      return;
    }
    if (_web3FormsAccessKey == 'YOUR_WEB3FORMS_KEY') {
      setState(() => _error =
          'Contact form not yet configured. Please email ola@jakpar.com directly.');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final resp = await http.post(
        Uri.parse('https://api.web3forms.com/submit'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'access_key': _web3FormsAccessKey,
          'subject': 'New Tracker Voice enquiry from $name',
          'from_name': name,
          'replyto': email,
          'name': name,
          'email': email,
          'message': msg,
        }),
      );
      if (!mounted) return;
      if (resp.statusCode == 200) {
        Navigator.of(context).pop(true);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Message sent. Ola will be in touch.')),
        );
      } else {
        setState(() => _error = 'Failed to send. Try again later.');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'Network error. Try again.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _openSeeOurWork() async {
    await launchUrl(Uri.parse(_seeOurWorkUrl), mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Work with Jakpar'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Need a website, app, or digital product? Send a message and Ola will be in touch.',
              style: TextStyle(fontSize: 13, color: Colors.white70),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: 'Your name',
                hintText: 'Jane Smith',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _emailCtrl,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(
                labelText: 'Your email',
                hintText: 'jane@company.com',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _msgCtrl,
              minLines: 3,
              maxLines: 6,
              decoration: const InputDecoration(
                labelText: 'Tell us about your project',
                hintText: 'I need a website for my nonprofit / startup / personal brand…',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton.icon(
          onPressed: _openSeeOurWork,
          icon: const Icon(Icons.open_in_new, size: 16),
          label: const Text('See our work'),
        ),
        TextButton(
          onPressed: _sending ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _sending ? null : _send,
          child: _sending
              ? const SizedBox(
                  width: 16, height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Send message'),
        ),
      ],
    );
  }
}

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

// Ported from src/components/JakparContactModal.tsx — same Web3Forms key
// works across unlimited domains on the free plan. Submissions go to
// ola@jakpar.com via https://api.web3forms.com/submit.
const _web3FormsAccessKey = '6b408c0a-c86d-4ea9-bfab-52aca6d54205';
const _recipientEmail = 'ola@jakpar.com';
const _jakparWebsite = 'https://jakpar.com/jakpar-work';
const _subjectLine = 'Website Enquiry via Tracker Voice';

enum _Status { idle, sending, success, error }

class ContactDialog extends StatefulWidget {
  const ContactDialog({super.key});

  @override
  State<ContactDialog> createState() => _ContactDialogState();
}

class _ContactDialogState extends State<ContactDialog> {
  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _msgCtrl = TextEditingController();
  _Status _status = _Status.idle;
  String _errorMsg = '';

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
    final message = _msgCtrl.text.trim();
    if (name.isEmpty || email.isEmpty || message.isEmpty) {
      setState(() {
        _status = _Status.error;
        _errorMsg = 'Please fill all fields.';
      });
      return;
    }
    setState(() {
      _status = _Status.sending;
      _errorMsg = '';
    });
    try {
      final resp = await http.post(
        Uri.parse('https://api.web3forms.com/submit'),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
        body: jsonEncode({
          'access_key': _web3FormsAccessKey,
          'subject': _subjectLine,
          'from_name': name,
          'email': _recipientEmail,
          'replyto': email,
          'message': 'Name: $name\nEmail: $email\n\n$message',
        }),
      );
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      if (!mounted) return;
      if (json['success'] == true) {
        setState(() => _status = _Status.success);
      } else {
        setState(() {
          _status = _Status.error;
          _errorMsg = (json['message'] as String?) ?? 'Submission failed';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _status = _Status.error;
        _errorMsg = 'Something went wrong. Please try again.';
      });
    }
  }

  Future<void> _openWebsite() async {
    await launchUrl(Uri.parse(_jakparWebsite),
        mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    if (_status == _Status.success) {
      return AlertDialog(
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.check_circle, color: Colors.greenAccent, size: 56),
            const SizedBox(height: 12),
            const Text('Message sent!',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(
              'Thanks! Ola will get back to you shortly at ${_emailCtrl.text.trim()}.',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: Colors.white70),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(true),
                  child: const Text('Close'),
                ),
                const SizedBox(width: 10),
                FilledButton.icon(
                  onPressed: _openWebsite,
                  icon: const Icon(Icons.open_in_new, size: 14),
                  label: const Text('Visit Jakpar'),
                ),
              ],
            ),
          ],
        ),
      );
    }

    final sending = _status == _Status.sending;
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
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _nameCtrl,
                    enabled: !sending,
                    decoration: const InputDecoration(
                      labelText: 'Your name',
                      hintText: 'Jane Smith',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _emailCtrl,
                    enabled: !sending,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'Your email',
                      hintText: 'jane@company.com',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _msgCtrl,
              enabled: !sending,
              minLines: 3,
              maxLines: 6,
              decoration: const InputDecoration(
                labelText: 'Tell us about your project',
                hintText:
                    'I need a website for my nonprofit / startup / personal brand…',
              ),
            ),
            if (_status == _Status.error && _errorMsg.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(_errorMsg,
                  style: const TextStyle(
                      color: Colors.redAccent, fontSize: 12)),
            ],
          ],
        ),
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: [
        TextButton.icon(
          onPressed: _openWebsite,
          icon: const Icon(Icons.open_in_new, size: 14),
          label: const Text('See our work',
              style: TextStyle(fontSize: 12)),
          style: TextButton.styleFrom(foregroundColor: Colors.white60),
        ),
        FilledButton(
          onPressed: sending ? null : _send,
          child: sending
              ? const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    SizedBox(width: 8),
                    Text('Sending…'),
                  ],
                )
              : const Text('Send message'),
        ),
      ],
    );
  }
}

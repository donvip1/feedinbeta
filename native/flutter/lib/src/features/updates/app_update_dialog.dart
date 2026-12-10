import 'package:flutter/material.dart';

import 'app_update_manifest.dart';
import 'app_update_service.dart';

/// "New update available" pop-up: version, short what's-new list, an
/// Update button (downloads the APK with progress, then opens the Android
/// install prompt) and a Later button (dismisses and stays quiet for a
/// day — see [AppUpdateService.shouldCheck]).
///
/// If Android blocks the install, the one-time "install unknown apps"
/// permission is the cause: the dialog explains it and offers Retry, which
/// re-opens the already-downloaded APK instead of downloading again.
class AppUpdateDialog extends StatefulWidget {
  const AppUpdateDialog({
    super.key,
    required this.manifest,
    required this.service,
  });

  final AppUpdateManifest manifest;
  final AppUpdateService service;

  /// Shows the dialog; returns true when the user tapped Update and the
  /// install prompt launched, false when they tapped Later.
  static Future<bool> show(
    BuildContext context,
    AppUpdateManifest manifest,
    AppUpdateService service,
  ) async {
    final launched = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AppUpdateDialog(
        manifest: manifest,
        service: service,
      ),
    );
    return launched ?? false;
  }

  @override
  State<AppUpdateDialog> createState() => _AppUpdateDialogState();
}

enum _UpdatePhase { ready, downloading, blocked, failed }

class _AppUpdateDialogState extends State<AppUpdateDialog> {
  _UpdatePhase _phase = _UpdatePhase.ready;
  double _progress = 0;
  String? _error;

  Future<void> _startUpdate() async {
    setState(() {
      _phase = _UpdatePhase.downloading;
      _progress = 0;
      _error = null;
    });
    try {
      final apk = await widget.service.downloadApk(
        widget.manifest,
        onProgress: (value) {
          if (mounted) setState(() => _progress = value);
        },
      );
      final launched = await widget.service.installApk(apk);
      if (!mounted) return;
      if (launched) {
        await widget.service.clearPendingApk();
        if (mounted) Navigator.of(context).pop(true);
      } else {
        setState(() => _phase = _UpdatePhase.blocked);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdatePhase.failed;
        _error = error.toString();
      });
    }
  }

  Future<void> _dismiss() async {
    await widget.service.recordDismissed();
    if (mounted) Navigator.of(context).pop(false);
  }

  @override
  Widget build(BuildContext context) {
    final manifest = widget.manifest;
    return AlertDialog(
      backgroundColor: const Color(0xFF101521),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFF202A3D)),
      ),
      title: Row(
        children: [
          const Icon(Icons.system_update, color: Color(0xFFFF3D9A)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'New update available',
              style: const TextStyle(color: Colors.white, fontSize: 18),
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'feedIn ${manifest.latestVersionName} is ready.',
            style: const TextStyle(color: Color(0xFFE2E8F0)),
          ),
          if (manifest.changelog.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text(
              "What's new",
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            for (final line in manifest.changelog)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('•  ', style: TextStyle(color: Color(0xFF94A3B8))),
                    Expanded(
                      child: Text(
                        line,
                        style: const TextStyle(color: Color(0xFFCBD5E1)),
                      ),
                    ),
                  ],
                ),
              ),
          ],
          if (_phase == _UpdatePhase.downloading) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(
              value: _progress > 0 ? _progress : null,
              backgroundColor: const Color(0xFF1B2233),
              color: const Color(0xFFFF3D9A),
            ),
            const SizedBox(height: 8),
            Text(
              'Downloading… ${(_progress * 100).round()}%',
              style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
            ),
          ],
          if (_phase == _UpdatePhase.blocked) ...[
            const SizedBox(height: 16),
            const Text(
              'Android blocked the install. Allow it once: go to Settings → '
              'Apps → feedIn → Install unknown apps, turn it on, then tap '
              'Retry — the update is already downloaded.',
              style: TextStyle(color: Color(0xFFFBBF24), fontSize: 13),
            ),
          ],
          if (_phase == _UpdatePhase.failed) ...[
            const SizedBox(height: 16),
            Text(
              'Download failed. Check your connection and try again.'
              '${_error == null ? '' : '\n$_error'}',
              style: const TextStyle(color: Color(0xFFF87171), fontSize: 13),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _phase == _UpdatePhase.downloading ? null : _dismiss,
          child: const Text(
            'Later',
            style: TextStyle(color: Color(0xFF94A3B8)),
          ),
        ),
        FilledButton(
          onPressed: _phase == _UpdatePhase.downloading
              ? null
              : _startUpdate,
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFFFF3D9A),
            foregroundColor: Colors.white,
          ),
          child: Text(
            _phase == _UpdatePhase.blocked
                ? 'Retry install'
                : _phase == _UpdatePhase.failed
                    ? 'Try again'
                    : 'Update',
          ),
        ),
      ],
    );
  }
}

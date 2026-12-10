import 'package:flutter/material.dart';

import 'app_update_dialog.dart';
import 'app_update_service.dart';

/// Runs the launch update check once, after the first frame, and shows the
/// update pop-up when a newer release exists. Wrap the app's home in it;
/// it renders [child] unchanged and never blocks startup — a failed check
/// just means no pop-up this launch.
class AppUpdateChecker extends StatefulWidget {
  const AppUpdateChecker({
    super.key,
    required this.child,
    this.service,
  });

  final Widget child;

  /// Injectable for tests / overrides; defaults to [AppUpdateService].
  final AppUpdateService? service;

  @override
  State<AppUpdateChecker> createState() => _AppUpdateCheckerState();
}

class _AppUpdateCheckerState extends State<AppUpdateChecker> {
  bool _checked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkOnce());
  }

  Future<void> _checkOnce() async {
    if (_checked || !mounted) return;
    _checked = true;
    try {
      final service = widget.service ?? AppUpdateService();
      final result = await service.checkForUpdate();
      if (!mounted) return;
      if (result is AppUpdateAvailable) {
        await AppUpdateDialog.show(context, result.manifest, service);
      }
    } catch (_) {
      // Never let the launch update check crash the app: a failed check
      // just means no pop-up this launch; the next launch retries.
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

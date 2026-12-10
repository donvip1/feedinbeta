import 'package:flutter/material.dart';

import 'feed_post.dart';
import 'feed_video_download_service.dart';

/// Runs a feed video download with progress feedback and returns the
/// one-line message the host should show the user.
///
/// The progress dialog is modal while the download runs (reels are short;
/// there is no cancel — dismissing mid-download would orphan the gallery
/// write). On success the message is `Video saved to your gallery.`
/// — it deliberately does NOT claim a watermark: until an FFmpeg engine
/// is plugged into [FeedVideoDownloadService], the saved file is the
/// original video bytes (see that service's honesty contract).
Future<String> runFeedVideoDownload(
  BuildContext context, {
  required FeedPost post,
  required bool isOnline,
  FeedVideoDownloadService? service,
}) async {
  final downloadService = service ?? FeedVideoDownloadService();
  final progress = ValueNotifier<double>(0);
  // The share sheet is already closed by the caller, so this dialog opens
  // over the feed itself. The route is pushed synchronously, so the
  // matching pop in `finally` always has a dialog to close — even for an
  // instant cached download.
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('Downloading video'),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (context, value, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LinearProgressIndicator(value: value <= 0 ? null : value),
              const SizedBox(height: 12),
              Text('${(value.clamp(0, 1) * 100).round()}%'),
            ],
          ),
        ),
      ),
    ),
  );

  try {
    final result = await downloadService.downloadVideo(
      post,
      isOnline: isOnline,
      onProgress: (value) => progress.value = value,
    );
    // Honest in both directions: the saved file carries the feedIn
    // watermark only when the burn-in actually ran (see
    // FeedVideoDownloadResult.watermarked). Until an engine is plugged
    // in, the plain message never claims a watermark.
    return result.watermarked
        ? 'Video saved to your gallery with the feedIn watermark.'
        : 'Video saved to your gallery.';
  } on FeedVideoDownloadFailure catch (failure) {
    return failure.message;
  } catch (_) {
    return 'Could not download this video. Try again.';
  } finally {
    if (context.mounted) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    // Dispose after the dialog's frame is gone, so its listener is
    // removed before the notifier goes away.
    WidgetsBinding.instance.addPostFrameCallback((_) => progress.dispose());
  }
}

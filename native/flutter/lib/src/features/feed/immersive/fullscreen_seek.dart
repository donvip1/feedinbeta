import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import 'feed_immersive_theme.dart';

/// Fullscreen-only video seek for the immersive feed (part 5).
///
/// "Fullscreen" here is the immersive feed itself: the immersive video
/// player is the full-bleed TikTok-style player in the feed pager, as
/// opposed to the inline `FeedVideoPlayer` used by the post-detail
/// preview. There is no separate fullscreen toggle or route for feed
/// videos, so seek lives only in the immersive player — it keys off that
/// existing player, not a new fullscreen concept. Nothing in the
/// normal/list (non-immersive) view changes.
///
/// Two pieces:
///
/// 1. Double-tap zones — left third rewinds 10s, right third fast-forwards
///    10s, middle third likes (heart burst) exactly as before. See
///    [fullscreenSeekZoneFor].
/// 2. Draggable timeline — a slim YouTube-style scrub strip with a
///    playhead, built on the `video_player` package's own [VideoScrubber]
///    (tap-to-seek + horizontal drag, pauses while scrubbing, resumes
///    after). See [FullscreenSeekTimeline].
///
/// The timeline is shown only while the fullscreen chrome is in its
/// `full` stage — the same lifecycle as the caption, the top bar and the
/// bottom navigation, all gated on `FeedChromeVisibility.full`. A single
/// tap that advances the staged reveal (hidden -> socialOnly -> full)
/// therefore reveals the timeline as part of reaching `full`, and the
/// auto-hide timer dropping chrome back to hidden/socialOnly hides it
/// again. No separate timer is invented for the timeline.
const Duration kFullscreenSeekStep = Duration(seconds: 10);

/// Which action a double-tap in the immersive (fullscreen) player means.
enum FullscreenSeekZone { rewind, like, forward }

/// Resolve a double-tap to a seek zone by thirds of the video width.
///
/// * `dx < width / 3` — left third: rewind 10s.
/// * `dx > width * 2 / 3` — right third: forward 10s.
/// * Anything in the middle third (including the exact third boundaries)
///   — like, exactly as before.
///
/// A zero/negative width cannot be split into thirds, so it resolves to
/// [FullscreenSeekZone.like] (the previous unconditional behaviour).
FullscreenSeekZone fullscreenSeekZoneFor({
  required double dx,
  required double width,
}) {
  if (width <= 0) return FullscreenSeekZone.like;
  final third = width / 3;
  if (dx < third) return FullscreenSeekZone.rewind;
  if (dx > width - third) return FullscreenSeekZone.forward;
  return FullscreenSeekZone.like;
}

/// Clamp a seek target to the video bounds: never before 0, never past
/// [duration]. With an unknown/zero duration there is nothing safe to
/// seek to, so the position is returned unchanged.
Duration clampSeekPosition(
  Duration position,
  Duration delta,
  Duration duration,
) {
  if (duration <= Duration.zero) return position;
  final target = position + delta;
  if (target <= Duration.zero) return Duration.zero;
  if (target >= duration) return duration;
  return target;
}

/// Slim draggable timeline/playhead for the fullscreen video.
///
/// Sits in a [FeedImmersiveTheme.fullscreenSeekTimelineHeight] strip at
/// the very bottom of the immersive player (directly above the bottom
/// navigation bar). Its top edge clears the caption and the action rail,
/// whose bottom edges both sit `overlayBottomPadding` (30) above the
/// safe-area inset, by 6 logical pixels; it never overlaps the rail, the
/// mute button, the caption, the bottom bar, or the feed top bar.
///
/// Dragging works for long/full videos and short videos alike — the
/// position is always a fraction of the video's own duration, so a short
/// clip simply scrubs across its few seconds.
///
/// The playhead thumb is [IgnorePointer]: all gestures go to the
/// [VideoScrubber] underneath, so a tap on the strip seeks and a
/// horizontal drag scrubs, with no competing tap recogniser.
class FullscreenSeekTimeline extends StatelessWidget {
  const FullscreenSeekTimeline({super.key, required this.controller});

  final VideoPlayerController controller;

  @override
  Widget build(BuildContext context) {
    final trackPadding =
        (FeedImmersiveTheme.fullscreenSeekTimelineHeight -
                FeedImmersiveTheme.fullscreenSeekTrackHeight) /
            2;
    return Semantics(
      label: 'Video timeline, drag to seek',
      child: SizedBox(
        key: const Key('fullscreen-seek-timeline'),
        height: FeedImmersiveTheme.fullscreenSeekTimelineHeight,
        child: Stack(
          fit: StackFit.expand,
          children: [
            VideoProgressIndicator(
              controller,
              allowScrubbing: true,
              padding: EdgeInsets.symmetric(vertical: trackPadding),
              colors: const VideoProgressColors(
                playedColor: FeedImmersiveTheme.brandPink,
                bufferedColor: FeedImmersiveTheme.progressBuffered,
                backgroundColor: FeedImmersiveTheme.progressTrack,
              ),
            ),
            // Playhead dot, driven by the controller's position. Ignore
            // pointer so taps/drags fall through to the scrubber below.
            IgnorePointer(
              child: ValueListenableBuilder<VideoPlayerValue>(
                valueListenable: controller,
                builder: (context, value, _) {
                  final duration = value.duration;
                  final fraction = duration > Duration.zero
                      ? (value.position.inMilliseconds /
                              duration.inMilliseconds)
                          .clamp(0.0, 1.0)
                      : 0.0;
                  return LayoutBuilder(
                    builder: (context, constraints) {
                      final width = constraints.maxWidth;
                      final playhead =
                          FeedImmersiveTheme.fullscreenSeekPlayheadSize;
                      final left = (fraction * width - playhead / 2)
                          .clamp(0.0, width - playhead)
                          .toDouble();
                      return Stack(
                        children: [
                          Positioned(
                            key: const Key('fullscreen-seek-playhead'),
                            left: left,
                            top:
                                (FeedImmersiveTheme
                                            .fullscreenSeekTimelineHeight -
                                        playhead) /
                                    2,
                            child: Container(
                              width: playhead,
                              height: playhead,
                              decoration: BoxDecoration(
                                color: FeedImmersiveTheme.brandPink,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: FeedImmersiveTheme.onMedia,
                                  width: 2,
                                ),
                                boxShadow:
                                    FeedImmersiveTheme.controlShadow,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

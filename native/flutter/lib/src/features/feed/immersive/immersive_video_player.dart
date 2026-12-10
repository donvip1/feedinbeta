import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../../../core/media/reel_preloader.dart';
import '../state/feed_chrome_state_machine.dart';
import 'feed_immersive_theme.dart';
import 'fullscreen_seek.dart';
import 'immersive_audio.dart';

/// Full-screen, TikTok-style autoplay video player.
///
/// Built on the `video_player` package (same dependency as the simpler
/// [FeedVideoPlayer] at `../feed_video_player.dart`). Plays only while
/// [isActive] is true and loops forever.
///
/// Audio behaviour (web parity with `src/components/feed/ImmersivePostCard.tsx`):
/// the active reel autoplays **with sound**. Mute is a shared, session-wide flag
/// ([immersiveFeedMuted]) so toggling it on one reel carries to every reel you
/// swipe to. Off-screen reels are always paused *and* have their volume zeroed,
/// so only the single active page ever produces audio — no bleed between pages.
///
/// Gesture behaviour while the host chrome is `hidden`/`socialOnly`:
/// single taps on the video surface are forwarded to the host as a
/// reveal gesture ([onSurfaceTap]) and do NOT toggle play/pause. When
/// the chrome reaches `full`, single taps toggle play/pause as before.
/// Double-tap Like is always forwarded via [onDoubleTapLike].
///
/// Fullscreen seek (this player IS the fullscreen view — the full-bleed
/// immersive feed, as opposed to the inline `FeedVideoPlayer` preview;
/// there is no separate fullscreen toggle): a double-tap on the left
/// third rewinds 10s and on the right third forwards 10s, the middle
/// third still likes, and a slim draggable timeline appears at the
/// bottom while the chrome is `full` (see `fullscreen_seek.dart`).
/// No fast-forward/rewind buttons — only the timeline plus the
/// double-tap zones.
class ImmersiveVideoPlayer extends StatefulWidget {
  const ImmersiveVideoPlayer({
    super.key,
    required this.url,
    required this.localPath,
    required this.isActive,
    this.onDoubleTapLike,
    this.onSurfaceTap,
    this.chromeState = FeedChromeVisibility.full,
    this.onPlaybackChange,
  });

  /// Remote media URL. Used when [localPath] is null or missing on disk.
  final String? url;

  /// Path to a locally cached file. Preferred over [url] when it exists.
  final String? localPath;

  /// Autoplay gate: the video only plays while this is true (the visible page
  /// in the immersive pager).
  final bool isActive;

  /// Invoked when the user double-taps the video (e.g. to "like").
  final VoidCallback? onDoubleTapLike;

  /// Invoked for single-taps that should advance the chrome reveal. The
  /// host decides whether the tap reveals chrome or toggles playback
  /// based on its current chrome state.
  final void Function(FeedSurfaceTapIntent intent)? onSurfaceTap;

  /// Current chrome visibility. Tells the player whether single-tap
  /// should be treated as a reveal gesture (hidden / socialOnly) or as
  /// a normal play/pause toggle (full).
  final FeedChromeVisibility chromeState;

  /// Notified when playback state changes (e.g. so the host can arm the
  /// auto-hide timer once the video actually starts playing).
  final void Function(bool isPlaying)? onPlaybackChange;

  @override
  State<ImmersiveVideoPlayer> createState() => _ImmersiveVideoPlayerState();
}

class _ImmersiveVideoPlayerState extends State<ImmersiveVideoPlayer> {
  VideoPlayerController? _controller;

  /// Whether the controller finished initializing successfully.
  bool _isInitialized = false;

  /// Icon shown briefly in the center after a single tap (play/pause feedback).
  IconData? _tapIcon;
  Timer? _tapIconTimer;

  /// Position of the second tap of a double-tap, used to resolve the
  /// seek zone (left / middle / right third). Set by
  /// [onDoubleTapDown], read by [_handleDoubleTap].
  TapDownDetails? _lastDoubleTapDown;

  /// Seek direction currently flashing its transient "+10s" / "-10s"
  /// indicator after a double-tap seek; null when no flash is showing.
  FullscreenSeekZone? _seekFlashZone;
  Timer? _seekFlashTimer;

  bool _lastReportedPlaying = false;

  /// Last build-relevant values seen from the controller. `video_player`
  /// notifies its listeners on every position tick while playing; the old
  /// code called `setState` on every tick, rebuilding the whole player
  /// stack several times a second. Rebuild only when something the build
  /// actually reads changed (playing / buffering / video size).
  bool _lastIsPlaying = false;
  bool _lastIsBuffering = false;
  Size _lastVideoSize = Size.zero;

  /// Last observed playback position. Used to derive active playback when
  /// Android's controller flag momentarily lags behind rendered frames.
  Duration _lastObservedPosition = Duration.zero;

  /// Defers a "stopped" report long enough for the next position update to
  /// prove playback is still advancing. This avoids cancelling the Feed's
  /// auto-hide timer on same-position metadata/buffering notifications.
  Timer? _playbackStopDebounce;

  @override
  void initState() {
    super.initState();
    // Re-apply the correct volume whenever the shared mute flag flips while this
    // reel is on screen (e.g. the user mutes from a different reel).
    immersiveFeedMuted.addListener(_onMuteChanged);
    _initialize();
  }

  @override
  void didUpdateWidget(covariant ImmersiveVideoPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);

    // Re-initialize when the media source changes.
    if (oldWidget.url != widget.url ||
        oldWidget.localPath != widget.localPath) {
      _disposeController();
      _initialize();
      return;
    }

    // React to autoplay activation changes.
    if (oldWidget.isActive != widget.isActive) {
      _syncPlayback();
    }
  }

  @override
  void dispose() {
    immersiveFeedMuted.removeListener(_onMuteChanged);
    _tapIconTimer?.cancel();
    _seekFlashTimer?.cancel();
    _playbackStopDebounce?.cancel();
    _disposeController();
    _reportPlayback(false);
    super.dispose();
  }

  void _disposeController() {
    _playbackStopDebounce?.cancel();
    _playbackStopDebounce = null;
    final controller = _controller;
    if (controller != null) {
      controller.removeListener(_onControllerUpdate);
      controller.dispose();
    }
    _controller = null;
    _isInitialized = false;
  }

  Future<void> _initialize() async {
    final localPath = widget.localPath;
    final url = widget.url;

    // Prefer an explicit local file; otherwise use a preloaded cache file when
    // one is ready so a swiped-to reel starts instantly instead of cold-
    // streaming. Falls back to the network URL when nothing is cached yet.
    String? filePath = (localPath != null && File(localPath).existsSync())
        ? localPath
        : null;
    filePath ??= await ReelPreloader.instance.cachedFileFor(url);
    if (!mounted) return; // widget disposed during the cache lookup

    final controller = filePath != null
        ? VideoPlayerController.file(
            File(filePath),
            videoPlayerOptions: _audioPlaybackOptions(),
          )
        : url == null
        ? null
        : VideoPlayerController.networkUrl(
            Uri.parse(url),
            videoPlayerOptions: _audioPlaybackOptions(),
          );

    // No source -> show the gradient placeholder via build().
    if (controller == null) {
      if (mounted) setState(() {});
      return;
    }

    _controller = controller;
    controller.addListener(_onControllerUpdate);

    try {
      await controller.setLooping(true);
      await controller.initialize();
      // Apply the current audio state up front so the active reel comes up with
      // sound (or muted, if the user muted a previous reel this session).
      await controller.setVolume(_effectiveVolume);
    } catch (_) {
      // Initialization failed (bad URL/codec). Leave the placeholder visible.
      if (!mounted) {
        controller.removeListener(_onControllerUpdate);
        await controller.dispose();
      }
      return;
    }

    // Guard against the widget being disposed (or re-init'd) mid-await.
    if (!mounted || !identical(_controller, controller)) {
      controller.removeListener(_onControllerUpdate);
      await controller.dispose();
      return;
    }

    _isInitialized = true;
    setState(() {});
    _syncPlayback();
  }

  /// Options that let media audio play through the device speaker.
  ///
  /// `mixWithOthers: false` claims exclusive audio focus for the active reel, so
  /// starting one reel ducks/stops other app audio and — combined with the
  /// per-page volume gating below — guarantees only one reel is ever audible.
  VideoPlayerOptions _audioPlaybackOptions() =>
      VideoPlayerOptions(mixWithOthers: false);

  /// The volume this reel should currently play at: full volume only when it is
  /// the active page and the shared mute flag is off; silent otherwise. This is
  /// what prevents audio bleed between the active reel and its neighbours.
  double get _effectiveVolume =>
      (widget.isActive && !immersiveFeedMuted.value) ? 1.0 : 0.0;

  void _onMuteChanged() {
    final controller = _controller;
    if (controller != null && _isInitialized) {
      controller.setVolume(_effectiveVolume);
    }
    if (mounted) setState(() {});
  }

  void _onControllerUpdate() {
    // Drive the progress bar, buffering spinner, and play/pause state.
    // The progress bar listens to the controller itself, so this listener
    // only needs a rebuild when a build-visible value actually changed —
    // not on every position tick (see _lastIsPlaying et al).
    final controller = _controller;
    if (controller == null || !_isInitialized) return;
    _syncReportedPlayback(controller);

    final value = controller.value;
    final buffering = _isBuffering(controller);
    if (value.isPlaying != _lastIsPlaying ||
        buffering != _lastIsBuffering ||
        value.size != _lastVideoSize) {
      _lastIsPlaying = value.isPlaying;
      _lastIsBuffering = buffering;
      _lastVideoSize = value.size;
      if (mounted) setState(() {});
    }
  }

  /// Keeps the host's playback gate stable even when Android briefly reports
  /// `isPlaying=false` while frames are still advancing. Positive evidence is
  /// reported immediately; negative evidence is debounced and cancelled by
  /// the next advancing frame.
  void _syncReportedPlayback(VideoPlayerController controller) {
    final value = controller.value;
    final position = value.position;
    final positionAdvanced = position > _lastObservedPosition;
    _lastObservedPosition = position;
    final activelyPlaying =
        widget.isActive && (value.isPlaying || positionAdvanced);

    if (activelyPlaying) {
      _playbackStopDebounce?.cancel();
      _playbackStopDebounce = null;
      if (!_lastReportedPlaying) _reportPlayback(true);
      return;
    }

    if (!_lastReportedPlaying || _playbackStopDebounce != null) return;
    _playbackStopDebounce = Timer(const Duration(milliseconds: 350), () {
      _playbackStopDebounce = null;
      if (!mounted || !_lastReportedPlaying) return;
      final current = _controller;
      if (current == null || !widget.isActive || !current.value.isPlaying) {
        _reportPlayback(false);
      }
    });
  }

  /// Aligns playback and volume with [widget.isActive].
  void _syncPlayback() {
    final controller = _controller;
    if (controller == null || !_isInitialized) return;

    // Always re-assert volume: an off-screen reel must be silent even if it was
    // left playing for a frame during a fast swipe.
    controller.setVolume(_effectiveVolume);

    if (widget.isActive) {
      controller.play();
      _syncReportedPlayback(controller);
    } else {
      _playbackStopDebounce?.cancel();
      _playbackStopDebounce = null;
      controller.pause();
      controller.seekTo(Duration.zero);
      _lastObservedPosition = Duration.zero;
      _reportPlayback(false);
    }
  }

  /// Push the current playback state to the host so it can arm/disarm
  /// the auto-hide timer. Debounced to "fire only on a real change" via
  /// [_lastReportedPlaying].
  void _reportPlayback(bool isPlaying) {
    _lastReportedPlaying = isPlaying;
    final callback = widget.onPlaybackChange;
    if (callback != null) callback(isPlaying);
  }

  /// Decide what a single tap on the video means.
  ///
  /// The chrome state machine is owned by the host pager; this widget
  /// just forwards a strongly-typed intent. When chrome is hidden or
  /// socialOnly, taps are reveal gestures (do not toggle play/pause).
  /// When chrome is full, taps toggle play/pause as before.
  void _handleTap() {
    final controller = _controller;
    final host = widget.onSurfaceTap;
    final canToggle = controller != null && _isInitialized;

    final intent = widget.chromeState == FeedChromeVisibility.full
        ? FeedSurfaceTapIntent.videoPlayback
        : FeedSurfaceTapIntent.chromeReveal;

    if (host != null) {
      host(intent);
    }

    // Only toggle playback when the chrome is already full AND the
    // controller is ready. Hidden / socialOnly taps are pure reveal
    // gestures.
    if (intent == FeedSurfaceTapIntent.videoPlayback && canToggle) {
      final wasPlaying = controller.value.isPlaying;
      if (wasPlaying) {
        controller.pause();
      } else {
        controller.play();
      }
      HapticFeedback.selectionClick();
      _flashTapIcon(wasPlaying ? Icons.pause : Icons.play_arrow);
    } else if (intent == FeedSurfaceTapIntent.chromeReveal) {
      HapticFeedback.selectionClick();
    }
  }

  void _flashTapIcon(IconData icon) {
    _tapIconTimer?.cancel();
    setState(() => _tapIcon = icon);
    _tapIconTimer = Timer(FeedImmersiveTheme.motionPlaybackVisible, () {
      if (mounted) setState(() => _tapIcon = null);
    });
  }

  /// Remember where the double-tap landed; [_handleDoubleTap] resolves
  /// it to a seek zone once the gesture is confirmed.
  void _handleDoubleTapDown(TapDownDetails details) {
    _lastDoubleTapDown = details;
  }

  /// Double-tap in the fullscreen (immersive) player, resolved by
  /// thirds of the video width: left third rewinds 10s, right third
  /// forwards 10s, middle third likes exactly as before.
  ///
  /// Seeks clamp to [0, duration] and flash a transient "+10s" / "-10s"
  /// indicator on the side that was tapped. An edge tap with no usable
  /// duration seeks nowhere (and does not like — the middle third owns
  /// the like). The staged single-tap reveal is untouched: this only
  /// replaces the old unconditional double-tap-like.
  void _handleDoubleTap() {
    final controller = _controller;
    final down = _lastDoubleTapDown;
    var zone = FullscreenSeekZone.like;
    if (down != null) {
      final box = context.findRenderObject() as RenderBox?;
      final size = context.size;
      if (box != null && size != null) {
        final local = box.globalToLocal(down.globalPosition);
        zone = fullscreenSeekZoneFor(dx: local.dx, width: size.width);
      }
    }

    if (zone == FullscreenSeekZone.like ||
        controller == null ||
        !_isInitialized) {
      widget.onDoubleTapLike?.call();
      return;
    }

    final duration = controller.value.duration;
    if (duration <= Duration.zero) return;
    final delta = zone == FullscreenSeekZone.forward
        ? kFullscreenSeekStep
        : -kFullscreenSeekStep;
    controller.seekTo(
      clampSeekPosition(controller.value.position, delta, duration),
    );
    HapticFeedback.selectionClick();
    _flashSeekIndicator(zone);
  }

  void _flashSeekIndicator(FullscreenSeekZone zone) {
    _seekFlashTimer?.cancel();
    setState(() => _seekFlashZone = zone);
    _seekFlashTimer = Timer(FeedImmersiveTheme.motionSeekFlashVisible, () {
      if (mounted) setState(() => _seekFlashZone = null);
    });
  }

  /// True once the controller reports it is actively buffering (network stalls).
  bool _isBuffering(VideoPlayerController controller) {
    final value = controller.value;
    if (!value.isInitialized) return false;
    if (!value.isBuffering) return false;
    // Only surface the spinner when we actually intend to be playing, otherwise
    // a paused off-screen reel would show a spinner.
    return widget.isActive;
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final ready = controller != null && _isInitialized;

    return ColoredBox(
      color: FeedImmersiveTheme.mediaBackdrop,
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            onTap: _handleTap,
            onDoubleTapDown: _handleDoubleTapDown,
            onDoubleTap: _handleDoubleTap,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (ready)
                  _buildVideo(controller)
                else
                  _buildPlaceholder(loading: _hasSource),
                if (ready && _isBuffering(controller))
                  _buildBufferingSpinner(),
                if (ready &&
                    widget.chromeState == FeedChromeVisibility.full)
                  _buildTapFeedback(),
                // Mute lives at the top of the action rail now (see
                // FeedActionRail), not as a floating button over the video.
              ],
            ),
          ),
          // Fullscreen seek timeline. A SIBLING of the surface gesture
          // layer, not a child of it, so a tap/drag on the strip reaches
          // only the scrubber and never also toggles play/pause via the
          // surface tap recogniser. Shown only while the chrome is
          // `full` — the same lifecycle as the caption, top bar and
          // bottom navigation: the tap that reveals `full` reveals the
          // timeline with it, and the auto-hide dropping chrome back to
          // hidden/socialOnly hides it again. No separate timer.
          if (ready && widget.chromeState == FeedChromeVisibility.full)
            _buildSeekTimeline(controller),
          if (_seekFlashZone != null) _buildSeekFlash(),
        ],
      ),
    );
  }

  bool get _hasSource {
    final localPath = widget.localPath;
    if (localPath != null && File(localPath).existsSync()) return true;
    return widget.url != null;
  }

  Widget _buildVideo(VideoPlayerController controller) {
    return FittedBox(
      fit: BoxFit.contain,
      child: SizedBox(
        width: controller.value.size.width,
        height: controller.value.size.height,
        child: VideoPlayer(controller),
      ),
    );
  }

  /// Neutral gradient background shown when there is no source, while the
  /// video loads, or on init failure. Never a white screen.
  Widget _buildPlaceholder({required bool loading}) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: FeedImmersiveTheme.fallbackMediaGradient,
      ),
      child: loading
          ? const Center(
              child: SizedBox(
                width: FeedImmersiveTheme.loadingIndicatorSm,
                height: FeedImmersiveTheme.loadingIndicatorSm,
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    FeedImmersiveTheme.onMedia,
                  ),
                ),
              ),
            )
          : const SizedBox.expand(),
    );
  }

  /// Spinner shown over the (already visible) first frame while the network
  /// stream re-buffers mid-playback.
  Widget _buildBufferingSpinner() {
    return const Center(
      child: SizedBox(
        width: FeedImmersiveTheme.loadingIndicatorMd,
        height: FeedImmersiveTheme.loadingIndicatorMd,
        child: CircularProgressIndicator(
          strokeWidth: 2.6,
          valueColor: AlwaysStoppedAnimation<Color>(FeedImmersiveTheme.onMedia),
        ),
      ),
    );
  }

  Widget _buildTapFeedback() {
    final icon = _tapIcon;
    return Center(
      child: AnimatedScale(
        scale: icon == null ? 0.84 : FeedImmersiveTheme.opacityVisible,
        duration: FeedImmersiveTheme.motionPlaybackFeedback,
        curve: FeedImmersiveTheme.premiumSettleCurve,
        child: AnimatedOpacity(
          opacity: icon == null
              ? FeedImmersiveTheme.opacityHidden
              : FeedImmersiveTheme.opacityVisible,
          duration: FeedImmersiveTheme.motionPlaybackFade,
          curve: FeedImmersiveTheme.premiumSettleCurve,
          child: Container(
            padding: const EdgeInsets.all(
              FeedImmersiveTheme.playbackFeedbackPadding,
            ),
            decoration: const BoxDecoration(
              color: FeedImmersiveTheme.overlayControl,
              shape: BoxShape.circle,
            ),
            child: Icon(
              icon ?? Icons.play_arrow,
              color: FeedImmersiveTheme.onMedia,
              size: FeedImmersiveTheme.playbackFeedbackIcon,
              shadows: FeedImmersiveTheme.textShadow,
            ),
          ),
        ),
      ),
    );
  }

  /// Slim draggable seek timeline at the very bottom of the fullscreen
  /// player, directly above the bottom navigation bar. Its bottom edge
  /// sits on the safe-area inset and its 24px height clears the caption
  /// and the action rail (both bottom out 30px above that inset) by 6px,
  /// so it overlaps no existing control. Replaces the old
  /// non-scrubbable 3px progress bar: the timeline still shows
  /// played/buffered progress, and now also seeks (tap or drag) for
  /// long and short videos alike.
  Widget _buildSeekTimeline(VideoPlayerController controller) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: MediaQuery.of(context).padding.bottom,
      child: FullscreenSeekTimeline(controller: controller),
    );
  }

  /// Transient "+10s" / "-10s" pill shown on the side that was
  /// double-tapped, mid-height so it never covers the rail, the caption
  /// or the bottom bar. Cleared by [_seekFlashTimer]; never intercepts
  /// gestures.
  Widget _buildSeekFlash() {
    final zone = _seekFlashZone!;
    final forward = zone == FullscreenSeekZone.forward;
    return Positioned.fill(
      child: IgnorePointer(
        child: Align(
          alignment: forward ? Alignment.centerRight : Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 40),
            child: Container(
              key: const Key('fullscreen-seek-flash'),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: FeedImmersiveTheme.overlayControl,
                borderRadius: BorderRadius.circular(
                  FeedImmersiveTheme.radiusPill,
                ),
              ),
              child: Text(
                forward ? '+10s' : '-10s',
                style: const TextStyle(
                  color: FeedImmersiveTheme.onMedia,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  shadows: FeedImmersiveTheme.textShadow,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
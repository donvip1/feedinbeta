import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../data/remote/social_graph_remote_data_source.dart';
import '../feed_post.dart';
import '../state/feed_chrome_state_machine.dart';
import 'caption_layer.dart';
import 'creator_header.dart';
import 'feed_action_rail.dart';
import 'feed_immersive_theme.dart';
import 'gesture_layer.dart';
import 'gradient_overlay.dart';
import 'media_layer.dart';

/// A single full-screen TikTok-style social post.
///
/// This is the thin orchestrator that composes the immersive layers as a
/// full-bleed [Stack]: [MediaLayer] background, [ReadabilityScrims]
/// legibility treatment, the top [TopCreatorHeader], the bottom-left
/// [CaptionLayer], the right-hand [FeedActionRail], and the double-tap
/// [HeartBurst]. All state and behavior live in the layers; this widget
/// only wires callbacks and the active-page transitions.
///
/// The two visibility groups [socialChromeVisible] and [fullChromeVisible]
/// are owned by the host pager; the card renders caption/rail in the
/// appropriate stage and adds `IgnorePointer` so hidden chrome cannot
/// intercept taps. The single-tap on the immersive surface is forwarded
/// to the host as a staged reveal gesture; double-tap still Likes.
class ImmersivePostCard extends StatefulWidget {
  const ImmersivePostCard({
    super.key,
    required this.post,
    required this.isActive,
    required this.isLiked,
    required this.isRefeeded,
    required this.currentUserId,
    required this.socialGraphDataSource,
    required this.onLike,
    required this.onComment,
    required this.onRefeed,
    required this.onShare,
    required this.onGift,
    this.onAvatar,
    this.onCreatorName,
    this.chromeState = FeedChromeVisibility.full,
    this.onSurfaceTap,
    this.onPlaybackChange,
  });

  final FeedPost post;

  /// Whether this card is the on-screen page; drives video autoplay.
  final bool isActive;

  final bool isLiked;
  final bool isRefeeded;

  /// Id of the signed-in viewer; decides whether the top creator header
  /// shows "Follow" (other creators only, never the viewer's own post).
  final String currentUserId;

  /// Live follow-graph access for the top creator header's Follow toggle.
  final SocialGraphRemoteDataSource socialGraphDataSource;

  final VoidCallback onLike;
  final VoidCallback onComment;
  final VoidCallback onRefeed;
  final VoidCallback onShare;
  final VoidCallback onGift;

  /// Tapping the avatar opens the creator preview; tapping the name can
  /// route directly to the creator's full profile.
  final VoidCallback? onAvatar;
  final VoidCallback? onCreatorName;

  /// Visibility stage for the chrome around this post. The card decides
  /// which groups (caption, action rail) are interactive based on this
  /// value; the immersive surface tap is forwarded through [MediaLayer].
  final FeedChromeVisibility chromeState;

  /// Forwarded to [MediaLayer] so the host pager can drive the chrome
  /// state machine from a single tap on the immersive surface, and so
  /// the video player knows the real chrome stage (its seek timeline
  /// shows only in `full` and its taps are reveal gestures otherwise).
  /// Previously these were accepted by the pager-facing cards but never
  /// forwarded here, so the player always saw the default `full`.
  final void Function(FeedSurfaceTapIntent intent)? onSurfaceTap;

  /// Forwarded to [MediaLayer] so the host knows when the video
  /// actually starts/stops playing (arms the chrome auto-hide timer).
  final void Function(bool isPlaying)? onPlaybackChange;

  @override
  State<ImmersivePostCard> createState() => _ImmersivePostCardState();
}

class _ImmersivePostCardState extends State<ImmersivePostCard> {
  static const double _railWidth = FeedImmersiveTheme.postRailInset;
  static const double _contentInset =
      FeedImmersiveTheme.contentHorizontalPadding;

  /// Reserved height of the feed top bar below the status bar (logo row +
  /// Videos/Photos/Live tabs), matching the overlay height the shell
  /// reserves above the pager.
  static const double _topChromeHeight = 104;

  /// Gap between the bottom of the feed top bar and the creator header.
  static const double _topHeaderGap = 10;

  final HeartBurstController _burst = HeartBurstController();

  FeedPost get _contentPost => widget.post.displayedPost;

  /// The author shown in the chrome. Mirrors [CaptionLayer]: a quote
  /// refeed is attributed to the quoter, any other post to its original
  /// author.
  FeedPost get _visibleAuthor =>
      widget.post.isQuoteRefeed ? widget.post : _contentPost;

  /// Handle for the top header: the `@username` from the profiles join
  /// when available, else the post meta only when it already looks like a
  /// handle. Anything else (e.g. "Featured", "Synced from server") is not
  /// a handle and is dropped so the subline never shows junk.
  String get _visibleHandle {
    final handle = (_visibleAuthor.authorHandle ?? '').trim();
    if (handle.isNotEmpty) return handle;
    final meta = _visibleAuthor.meta.trim();
    return meta.startsWith('@') ? meta : '';
  }

  bool _isVerified(FeedPost content) =>
      content.postType?.toLowerCase().contains('verified') ?? false;

  /// Whether the right-side social action rail should be visible AND
  /// interactive for this post. In `hidden` it must not eat taps; in
  /// `socialOnly` and `full` it is interactive.
  bool get _socialChromeVisible =>
      widget.chromeState == FeedChromeVisibility.socialOnly ||
      widget.chromeState == FeedChromeVisibility.full;

  /// Caption only appears in the full chrome stage. Tap-to-reveal and
  /// hidden chrome never expose it.
  bool get _fullChromeVisible =>
      widget.chromeState == FeedChromeVisibility.full;

  void _handleDoubleTapLike() {
    HapticFeedback.mediumImpact();
    _burst.fire();
    if (!widget.isLiked) widget.onLike();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).padding.bottom;
    final overlayBottom = FeedImmersiveTheme.overlayBottomPadding + bottomInset;

    return ColoredBox(
      color: FeedImmersiveTheme.mediaBackdrop,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Background media layer. Always visible — even when the
          //    chrome is hidden the user is still watching the video.
          Positioned.fill(
            child: RepaintBoundary(
              child: MediaLayer(
                post: _contentPost,
                isActive: widget.isActive,
                onDoubleTapLike: _handleDoubleTapLike,
                onSurfaceTap: widget.onSurfaceTap,
                onPlaybackChange: widget.onPlaybackChange,
                chromeState: widget.chromeState,
              ),
            ),
          ),

          // 2. The shared top scrim is drawn once by FeedScreen's overlay
          //    (above the pager), so the card omits its own to avoid the
          //    over-darkened "double scrim" at the top of the media.

          // 3. Layered edge treatment protecting the caption/rail.
          const Positioned.fill(child: ReadabilityScrims()),

          // 4. Top creator header: avatar, bold name + Follow, "@handle ·
          //    time". Sits below the feed top bar (logo + Videos/Photos/
          //    Live tabs), whose reserved height is the status-bar inset +
          //    104. Hides/shows with the same social chrome stages as the
          //    action rail (socialOnly and full).
          Positioned(
            left: _contentInset,
            right: _contentInset,
            top:
                MediaQuery.of(context).padding.top +
                _topChromeHeight +
                _topHeaderGap,
            child: _ChromeStageOverlay(
              visible: _socialChromeVisible,
              active: widget.isActive,
              offset: const Offset(0, -0.025),
              child: TopCreatorHeader(
                authorId: _visibleAuthor.userId,
                authorName: _visibleAuthor.authorName,
                handle: _visibleHandle,
                createdAtMillis: _visibleAuthor.createdAtMillis,
                avatarUrl: _visibleAuthor.avatarUrl,
                avatarHeroTag: 'creator-avatar-${widget.post.id}',
                isVerified: _isVerified(_visibleAuthor),
                isOwnPost: _visibleAuthor.userId == widget.currentUserId,
                socialGraphDataSource: widget.socialGraphDataSource,
                onAvatar: widget.onAvatar,
                onCreatorName: widget.onCreatorName,
              ),
            ),
          ),

          // 5. Bottom-left text overlay. Only visible in the full chrome
          //    stage; hidden chrome never reveals it.
          Positioned(
            left: _contentInset,
            right: _railWidth,
            bottom: overlayBottom,
            child: _ChromeStageOverlay(
              visible: _fullChromeVisible,
              active: widget.isActive,
              child: CaptionLayer(post: widget.post),
            ),
          ),

          // 6. Right action rail. Visible + interactive in socialOnly
          //    and full; fully ignored (no opacity hit-test) in hidden.
          Positioned(
            right: FeedImmersiveTheme.railRightInset,
            bottom: overlayBottom,
            child: _ChromeStageOverlay(
              visible: _socialChromeVisible,
              active: widget.isActive,
              offset: const Offset(0.04, 0),
              child: RepaintBoundary(
                child: FeedActionRail(
                  likesCount: widget.post.likesCount,
                  commentsCount: widget.post.commentsCount,
                  refeedsCount: widget.post.refeedsCount,
                  isLiked: widget.isLiked,
                  isRefeeded: widget.isRefeeded,
                  onLike: widget.onLike,
                  onComment: widget.onComment,
                  onRefeed: widget.onRefeed,
                  onGift: widget.onGift,
                  onShare: widget.onShare,
                ),
              ),
            ),
          ),

          // 7. Double-tap heart burst.
          Positioned.fill(child: HeartBurst(controller: _burst)),
        ],
      ),
    );
  }
}

/// Animates a chrome group in/out as both the page becomes active AND
/// the chrome visibility stage wants it visible.
///
/// We combine [AnimatedSlide] + [AnimatedOpacity] with `IgnorePointer`
/// (not opacity alone) so a hidden widget cannot intercept taps. This
/// is the core defensive technique for the staged reveal: even when an
/// animation is mid-fade or the visibility flag is briefly wrong, taps
/// fall through to the immersive surface and trigger the next reveal
/// stage.
class _ChromeStageOverlay extends StatelessWidget {
  const _ChromeStageOverlay({
    required this.visible,
    required this.active,
    required this.child,
    this.offset = const Offset(0, 0.025),
  });

  final bool visible;
  final bool active;
  final Widget child;
  final Offset offset;

  @override
  Widget build(BuildContext context) {
    // Hide chrome when this post is not the active page (existing
    // behaviour) OR when the staged reveal hasn't reached this group.
    final show = visible && active;

    return IgnorePointer(
      ignoring: !show,
      child: AnimatedSlide(
        offset: show ? Offset.zero : offset,
        duration: FeedImmersiveTheme.motionMedium,
        curve: FeedImmersiveTheme.premiumSettleCurve,
        child: AnimatedOpacity(
          opacity: show
              ? FeedImmersiveTheme.opacityVisible
              : FeedImmersiveTheme.opacityHidden,
          duration: FeedImmersiveTheme.motionMedium,
          curve: FeedImmersiveTheme.premiumSettleCurve,
          child: child,
        ),
      ),
    );
  }
}
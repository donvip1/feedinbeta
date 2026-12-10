import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/media/cached_image.dart';
import '../../../data/remote/social_graph_remote_data_source.dart';
import 'feed_immersive_theme.dart';
import 'format_compact_time.dart';
import 'hero_transition_layer.dart';

/// Creator identity row pinned to the top of an immersive post, below the
/// feed top bar — the layout from the reference screenshots: a round avatar
/// at the top-left, the bold display name with an optional verified badge
/// and a teal "Follow" link beside it, and "@handle · 1w" underneath.
///
/// Tapping the avatar opens the creator preview ([onAvatar]); tapping the
/// name routes to the creator's full profile ([onCreatorName]). "Follow"
/// is only shown for other creators' posts — never on the viewer's own
/// post — and reflects the live follow state from [socialGraphDataSource],
/// toggling it in place when tapped.
class TopCreatorHeader extends StatefulWidget {
  const TopCreatorHeader({
    super.key,
    required this.authorId,
    required this.authorName,
    required this.handle,
    required this.createdAtMillis,
    this.avatarUrl,
    this.avatarHeroTag,
    this.isVerified = false,
    required this.isOwnPost,
    required this.socialGraphDataSource,
    this.onAvatar,
    this.onCreatorName,
  });

  final String authorId;
  final String authorName;
  final String handle;
  final int createdAtMillis;
  final String? avatarUrl;
  final Object? avatarHeroTag;
  final bool isVerified;
  final bool isOwnPost;
  final SocialGraphRemoteDataSource socialGraphDataSource;
  final VoidCallback? onAvatar;
  final VoidCallback? onCreatorName;

  @override
  State<TopCreatorHeader> createState() => _TopCreatorHeaderState();
}

class _TopCreatorHeaderState extends State<TopCreatorHeader> {
  bool _following = false;
  bool _followBusy = false;

  @override
  void initState() {
    super.initState();
    _loadFollowState();
  }

  @override
  void didUpdateWidget(covariant TopCreatorHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.authorId != widget.authorId) {
      _following = false;
      _loadFollowState();
    }
  }

  Future<void> _loadFollowState() async {
    if (widget.isOwnPost || widget.authorId.isEmpty) return;
    try {
      final following = await widget.socialGraphDataSource
          .isCurrentUserFollowing(widget.authorId);
      if (mounted) setState(() => _following = following);
    } catch (_) {
      // Follow stays "not following" — the toggle reports its own failure.
    }
  }

  Future<void> _toggleFollow() async {
    if (_followBusy || widget.authorId.isEmpty) return;
    HapticFeedback.selectionClick();
    final before = _following;
    setState(() {
      _followBusy = true;
      _following = !before;
    });
    try {
      final following = await widget.socialGraphDataSource.toggleFollow(
        widget.authorId,
      );
      if (mounted) setState(() => _following = following);
    } catch (_) {
      if (mounted) setState(() => _following = before);
    } finally {
      if (mounted) setState(() => _followBusy = false);
    }
  }

  void _activateAvatar() {
    if (widget.onAvatar == null) return;
    HapticFeedback.selectionClick();
    widget.onAvatar!();
  }

  void _activateName() {
    if (widget.onCreatorName == null) return;
    HapticFeedback.selectionClick();
    widget.onCreatorName!();
  }

  String get _displayHandle {
    final handle = widget.handle.trim();
    if (handle.isEmpty) return '';
    return handle.startsWith('@') ? handle : '@$handle';
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.authorName.trim();
    final initial = name.isEmpty ? '?' : name.characters.first.toUpperCase();
    final hasImage = widget.avatarUrl?.trim().isNotEmpty == true;
    final displayHandle = _displayHandle;
    final timeLabel = formatCompactTime(widget.createdAtMillis);
    final subline = displayHandle.isEmpty
        ? timeLabel
        : '$displayHandle · $timeLabel';

    Widget avatarSurface = Container(
      width: FeedImmersiveTheme.avatarSize,
      height: FeedImmersiveTheme.avatarSize,
      padding: const EdgeInsets.all(2),
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: FeedImmersiveTheme.brandGradient,
      ),
      child: ClipOval(
        child: hasImage
            ? CachedCircleAvatar(
                url: widget.avatarUrl,
                radius: FeedImmersiveTheme.avatarSize / 2,
                fallback: _AvatarFallback(initial),
              )
            : _AvatarFallback(initial),
      ),
    );
    if (widget.avatarHeroTag != null) {
      avatarSurface = CreatorAvatarHero(
        tag: widget.avatarHeroTag!,
        child: avatarSurface,
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Semantics(
          button: widget.onAvatar != null,
          label: 'Open ${name.isEmpty ? 'creator' : name} preview',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onAvatar == null ? null : _activateAvatar,
            child: avatarSurface,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Semantics(
                      button: widget.onCreatorName != null,
                      label: 'Open $name profile',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onCreatorName == null
                            ? null
                            : _activateName,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                widget.authorName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: FeedImmersiveTheme.authorName,
                              ),
                            ),
                            if (widget.isVerified) ...[
                              const SizedBox(width: 5),
                              const Icon(
                                Icons.verified_rounded,
                                color: FeedImmersiveTheme.brandPink,
                                size: 16,
                                shadows: FeedImmersiveTheme.textShadow,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (!widget.isOwnPost && widget.authorId.isNotEmpty) ...[
                    const SizedBox(width: 10),
                    Semantics(
                      button: true,
                      label: _following
                          ? 'Unfollow $name'
                          : 'Follow $name',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _followBusy ? null : _toggleFollow,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 2,
                            vertical: 4,
                          ),
                          child: Text(
                            _following ? 'Following' : 'Follow',
                            style: TextStyle(
                              color: _following
                                  ? FeedImmersiveTheme.inkMuted
                                  : FeedImmersiveTheme.mentionCyan,
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              shadows: FeedImmersiveTheme.textShadow,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 2),
              Text(
                subline,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: FeedImmersiveTheme.handle,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AvatarFallback extends StatelessWidget {
  const _AvatarFallback(this.initial);

  final String initial;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      shape: BoxShape.circle,
      gradient: FeedImmersiveTheme.brandGradient,
    ),
    child: Center(
      child: Text(
        initial,
        style: const TextStyle(
          color: FeedImmersiveTheme.onMedia,
          fontSize: 16,
          fontWeight: FontWeight.w900,
        ),
      ),
    ),
  );
}

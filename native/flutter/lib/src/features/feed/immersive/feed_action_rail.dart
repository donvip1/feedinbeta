import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'feed_immersive_theme.dart';
import 'immersive_audio.dart';

/// Right-hand actions for one immersive post, always fully visible in the
/// reference layout — top to bottom: Mute, Like, Comment, Repost, Gift,
/// Share. No avatar, no views metric, no "more" expansion.
///
/// Business state is supplied by the post-scoped Riverpod controller. This
/// widget owns only presentation, semantics, and touch feedback. Mute reads
/// and flips the shared session-wide [immersiveFeedMuted] flag, so toggling
/// it on one reel carries to every reel (web parity: `toggleMute`).
class FeedActionRail extends StatelessWidget {
  const FeedActionRail({
    super.key,
    required this.likesCount,
    required this.commentsCount,
    required this.refeedsCount,
    required this.isLiked,
    required this.isRefeeded,
    required this.onLike,
    required this.onComment,
    required this.onRefeed,
    required this.onGift,
    required this.onShare,
  });

  final int likesCount;
  final int commentsCount;
  final int refeedsCount;
  final bool isLiked;
  final bool isRefeeded;
  final VoidCallback onLike;
  final VoidCallback onComment;
  final VoidCallback onRefeed;
  final VoidCallback onGift;
  final VoidCallback onShare;

  static const double _gap = FeedImmersiveTheme.railGap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: 'Post actions',
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: FeedImmersiveTheme.railWidth,
          maxWidth: FeedImmersiveTheme.railMaxWidth,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ValueListenableBuilder<bool>(
              valueListenable: immersiveFeedMuted,
              builder: (context, muted, _) => _RailAction(
                key: const Key('feed-action-mute'),
                icon: muted ? Icons.volume_off : Icons.volume_up,
                label: muted ? 'Unmute' : 'Mute',
                active: muted,
                onTap: () {
                  immersiveFeedMuted.value = !immersiveFeedMuted.value;
                },
              ),
            ),
            const SizedBox(height: _gap),
            _RailAction(
              key: const Key('feed-action-like'),
              icon: isLiked ? Icons.favorite_rounded : Icons.favorite_border,
              iconColor: isLiked
                  ? FeedImmersiveTheme.likeActive
                  : FeedImmersiveTheme.onMedia,
              activeColor: isLiked ? FeedImmersiveTheme.likeChip : null,
              active: isLiked,
              label: 'Like',
              value: _compactCount(likesCount),
              onTap: onLike,
            ),
            const SizedBox(height: _gap),
            _RailAction(
              key: const Key('feed-action-comment'),
              icon: Icons.mode_comment_outlined,
              label: 'Comment',
              value: _compactCount(commentsCount),
              onTap: onComment,
            ),
            const SizedBox(height: _gap),
            _RailAction(
              key: const Key('feed-action-refeed'),
              icon: Icons.repeat_rounded,
              iconColor: isRefeeded
                  ? FeedImmersiveTheme.refeedActive
                  : FeedImmersiveTheme.onMedia,
              activeColor: isRefeeded ? FeedImmersiveTheme.refeedChip : null,
              active: isRefeeded,
              label: 'Refeed',
              value: _compactCount(refeedsCount),
              onTap: onRefeed,
            ),
            const SizedBox(height: _gap),
            _RailAction(
              key: const Key('feed-action-gift'),
              icon: Icons.card_giftcard_rounded,
              label: 'Gift',
              onTap: onGift,
            ),
            const SizedBox(height: _gap),
            _RailAction(
              key: const Key('feed-action-share'),
              icon: Icons.ios_share_rounded,
              label: 'Share',
              onTap: onShare,
            ),
          ],
        ),
      ),
    );
  }
}

class _RailAction extends StatefulWidget {
  const _RailAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.value,
    this.iconColor = FeedImmersiveTheme.onMedia,
    this.activeColor,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final String? value;
  final VoidCallback onTap;
  final Color iconColor;
  final Color? activeColor;
  final bool active;

  @override
  State<_RailAction> createState() => _RailActionState();
}

class _RailActionState extends State<_RailAction> {
  bool _pressed = false;

  void _activate() {
    HapticFeedback.selectionClick();
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: widget.label,
      value: widget.value,
      toggled: widget.active,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _activate,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        child: SizedBox(
          width: FeedImmersiveTheme.touchTargetMin,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: FeedImmersiveTheme.touchTargetMin,
                height: FeedImmersiveTheme.touchTargetMin,
                child: Center(
                  child: AnimatedScale(
                    scale: _pressed ? FeedImmersiveTheme.pressScale : 1,
                    duration: FeedImmersiveTheme.motionPress,
                    child: _GlassActionSurface(
                      background: widget.active && widget.activeColor != null
                          ? widget.activeColor!
                          : FeedImmersiveTheme.railChip,
                      icon: widget.icon,
                      iconColor: widget.iconColor,
                    ),
                  ),
                ),
              ),
              if (widget.value != null) ...[
                const SizedBox(height: 1),
                Text(
                  widget.value!,
                  maxLines: 1,
                  style: FeedImmersiveTheme.countLabel,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _GlassActionSurface extends StatelessWidget {
  const _GlassActionSurface({
    required this.background,
    required this.icon,
    required this.iconColor,
  });

  final Color background;
  final IconData icon;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    return ClipOval(
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(
          sigmaX: FeedImmersiveTheme.blurControl,
          sigmaY: FeedImmersiveTheme.blurControl,
        ),
        child: AnimatedContainer(
          duration: FeedImmersiveTheme.motionFast,
          width: FeedImmersiveTheme.railChipSize,
          height: FeedImmersiveTheme.railChipSize,
          decoration: BoxDecoration(
            color: background,
            shape: BoxShape.circle,
            border: Border.all(color: FeedImmersiveTheme.glassBorder),
            boxShadow: FeedImmersiveTheme.controlShadow,
          ),
          child: AnimatedSwitcher(
            duration: FeedImmersiveTheme.motionPress,
            child: Icon(
              icon,
              key: ValueKey<IconData>(icon),
              size: FeedImmersiveTheme.railIconSize,
              color: iconColor,
              shadows: FeedImmersiveTheme.textShadow,
            ),
          ),
        ),
      ),
    );
  }
}

String _compactCount(int value) {
  if (value <= 0) return '0';
  if (value >= 1000000) return '${_trim(value / 1000000)}M';
  if (value >= 1000) return '${_trim(value / 1000)}K';
  return value.toString();
}

String _trim(double value) {
  final fixed = value.toStringAsFixed(1);
  return fixed.endsWith('.0') ? fixed.substring(0, fixed.length - 2) : fixed;
}

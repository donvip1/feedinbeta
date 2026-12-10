import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../feed_post.dart';
import 'feed_immersive_theme.dart';

typedef CommentSubmitCallback =
    Future<FeedComment> Function(String body, String? parentCommentId);
typedef CommentLikeCallback =
    Future<bool> Function(FeedComment comment, bool liked);
typedef CommentDeleteCallback = Future<void> Function(FeedComment comment);

/// A user that can be @mentioned in a comment, from the app's user directory
/// (feed search over `profiles`, by username / display name).
class MentionSuggestion {
  const MentionSuggestion({
    required this.userId,
    required this.displayName,
    required this.username,
    this.avatarUrl,
  });

  final String userId;
  final String displayName;

  /// Username without the leading `@`.
  final String username;
  final String? avatarUrl;
}

/// Looks up mention suggestions for the text typed after `@` in the
/// composer. Returns an empty list when nothing matches; errors are swallowed
/// by the sheet so a failed lookup never blocks commenting.
typedef MentionLookupCallback =
    Future<List<MentionSuggestion>> Function(String query);

/// Detects links in comment text for the anti-spam rule: comments may not
/// contain links yet. Matches an explicit scheme (`http://`, `https://`),
/// a `www.` host, or a bare domain ending in a common TLD (which also
/// catches `mail@example.com` — an email address is a contact vector for
/// spam, same as a link). Plain words, version numbers (`v2.5`), `@mentions`
/// and emoji are not links. Rendering already keeps any URL plain and
/// untappable; this is the submit-time enforcement so links cannot be
/// posted in the first place.
bool commentTextContainsLink(String text) {
  const tlds =
      'com|net|org|io|co|me|app|dev|ai|ng|uk|us|de|fr|ly|tv|gg|fm|cc|info|'
      'biz|online|site|xyz|link|click|top|shop|store|blog|live|video|watch|tube';
  final pattern = RegExp(
    r'(https?://\S+|www\.[^\s]+|\b[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.(?:'
    '$tlds'
    r')\b)',
    caseSensitive: false,
  );
  return pattern.hasMatch(text);
}

class FeedCommentSheetRoute<T> extends ModalBottomSheetRoute<T> {
  FeedCommentSheetRoute({
    required super.builder,
    required super.isScrollControlled,
    required super.backgroundColor,
    required super.barrierLabel,
    required super.capturedThemes,
    required super.useSafeArea,
    super.modalBarrierColor,
    super.sheetAnimationStyle,
  });
}

Future<void> showCommentSheet(
  BuildContext context, {
  required FeedPost post,
  required List<FeedComment> comments,
  required CommentSubmitCallback onSubmit,
  required CommentLikeCallback onToggleLike,
  required CommentDeleteCallback onDelete,
  required ValueChanged<String> onOpenUserProfile,
  required String currentUserId,
  MentionLookupCallback? onSearchMentions,
}) {
  final navigator = Navigator.of(context);
  final materialLocalizations = MaterialLocalizations.of(context);
  return navigator.push<void>(
    FeedCommentSheetRoute<void>(
      builder: (context) => CommentSheet(
        post: post,
        comments: comments,
        onSubmit: onSubmit,
        onToggleLike: onToggleLike,
        onDelete: onDelete,
        onOpenUserProfile: onOpenUserProfile,
        currentUserId: currentUserId,
        onSearchMentions: onSearchMentions,
      ),
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      modalBarrierColor: FeedImmersiveTheme.sheetBarrier,
      barrierLabel: materialLocalizations.modalBarrierDismissLabel,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      sheetAnimationStyle: const AnimationStyle(
        duration: FeedImmersiveTheme.motionSheet,
        reverseDuration: FeedImmersiveTheme.motionSheetReverse,
        curve: FeedImmersiveTheme.sheetCurve,
        reverseCurve: FeedImmersiveTheme.sheetReverseCurve,
      ),
    ),
  );
}

class CommentSheet extends StatefulWidget {
  const CommentSheet({
    super.key,
    required this.post,
    required this.comments,
    required this.onSubmit,
    required this.onToggleLike,
    required this.onDelete,
    required this.onOpenUserProfile,
    required this.currentUserId,
    this.onSearchMentions,
  });

  final FeedPost post;
  final List<FeedComment> comments;
  final CommentSubmitCallback onSubmit;
  final CommentLikeCallback onToggleLike;
  final CommentDeleteCallback onDelete;
  final ValueChanged<String> onOpenUserProfile;
  final String currentUserId;

  /// Optional @mention lookup; when null the composer offers no suggestions
  /// and mentions still render, resolving on tap only if a user id is known.
  final MentionLookupCallback? onSearchMentions;

  @override
  State<CommentSheet> createState() => _CommentSheetState();
}

class _CommentSheetState extends State<CommentSheet> {
  /// Threads with more than this many direct replies start collapsed so long
  /// threads do not dominate the sheet; the toggle reveals them.
  static const int _collapseReplyThreshold = 3;

  /// Active `@query` at the cursor: `@` must start the text or follow
  /// whitespace, so `mail@example.com` never opens the mention picker.
  static final _mentionQueryPattern = RegExp(
    r'(^|\s)@([A-Za-z0-9_]{0,30})$',
  );

  final _controller = TextEditingController();
  final _composerFocusNode = FocusNode();
  late final List<FeedComment> _comments = [...widget.comments];
  final Set<String> _processingLikes = <String>{};

  /// Ids of threads whose replies are currently hidden.
  final Set<String> _collapsedThreadIds = <String>{};

  /// username (lowercase, no `@`) -> user id, for resolving tapped mentions.
  /// Seeded from the loaded comments' author handles and from every mention
  /// inserted through the picker.
  final Map<String, String> _mentionUserIds = <String, String>{};
  List<MentionSuggestion> _mentionSuggestions = const [];
  bool _mentionLoading = false;
  Timer? _mentionDebounce;
  int _mentionRequestId = 0;

  bool _sending = false;
  bool _emojiPickerVisible = false;
  FeedComment? _replyingTo;

  @override
  void initState() {
    super.initState();
    for (final comment in widget.comments) {
      final handle = (comment.authorHandle ?? '')
          .replaceFirst(RegExp(r'^@'), '')
          .trim();
      if (handle.isNotEmpty) {
        _mentionUserIds[handle.toLowerCase()] = comment.userId;
      }
      final replyCount = widget.comments
          .where((item) => item.parentCommentId == comment.id)
          .length;
      if (replyCount > _collapseReplyThreshold) {
        _collapsedThreadIds.add(comment.id);
      }
    }
  }

  @override
  void dispose() {
    _mentionDebounce?.cancel();
    _controller.dispose();
    _composerFocusNode.dispose();
    super.dispose();
  }

  List<FeedComment> get _rootComments =>
      _comments
          .where((comment) => comment.parentCommentId == null)
          .toList(growable: false)
        ..sort((a, b) => a.createdAtMillis.compareTo(b.createdAtMillis));

  Map<String, List<FeedComment>> get _repliesByParent {
    final result = <String, List<FeedComment>>{};
    for (final comment in _comments) {
      final parentId = comment.parentCommentId;
      if (parentId == null) continue;
      result.putIfAbsent(parentId, () => <FeedComment>[]).add(comment);
    }
    for (final replies in result.values) {
      replies.sort((a, b) => a.createdAtMillis.compareTo(b.createdAtMillis));
    }
    return result;
  }

  String get _countLabel {
    final n = _rootComments.isEmpty
        ? widget.post.commentsCount
        : _rootComments.length;
    return n == 1 ? '1 Comment' : '$n Comments';
  }

  void _beginReply(FeedComment comment) {
    setState(() {
      _replyingTo = comment;
      _emojiPickerVisible = false;
    });
    _composerFocusNode.requestFocus();
  }

  void _insertEmoji(String emoji) {
    final value = _controller.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final nextText = value.text.replaceRange(
      selection.start,
      selection.end,
      emoji,
    );
    final nextOffset = selection.start + emoji.length;
    _controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
    _composerFocusNode.requestFocus();
  }

  void _clearMentionSuggestions() {
    _mentionDebounce?.cancel();
    if (_mentionSuggestions.isNotEmpty || _mentionLoading) {
      setState(() {
        _mentionSuggestions = const [];
        _mentionLoading = false;
      });
    }
  }

  void _onComposerChanged(String _) {
    final selection = _controller.selection;
    if (!selection.isValid) {
      _clearMentionSuggestions();
      return;
    }
    final cursor = selection.baseOffset.clamp(0, _controller.text.length);
    final prefix = _controller.text.substring(0, cursor);
    final query = _mentionQueryPattern.firstMatch(prefix)?.group(2) ?? '';
    if (widget.onSearchMentions == null || query.isEmpty) {
      _clearMentionSuggestions();
      return;
    }
    _mentionDebounce?.cancel();
    _mentionDebounce = Timer(const Duration(milliseconds: 250), () {
      _lookupMentions(query);
    });
  }

  Future<void> _lookupMentions(String query) async {
    final lookup = widget.onSearchMentions;
    if (lookup == null || !mounted) return;
    final requestId = ++_mentionRequestId;
    setState(() => _mentionLoading = true);
    try {
      final suggestions = await lookup(query);
      if (!mounted || requestId != _mentionRequestId) return;
      setState(() {
        _mentionSuggestions = suggestions;
        _mentionLoading = false;
      });
    } catch (_) {
      // A failed lookup must never block commenting.
      if (!mounted || requestId != _mentionRequestId) return;
      setState(() {
        _mentionSuggestions = const [];
        _mentionLoading = false;
      });
    }
  }

  void _insertMention(MentionSuggestion suggestion) {
    final selection = _controller.selection;
    final cursor = selection.isValid
        ? selection.baseOffset.clamp(0, _controller.text.length)
        : _controller.text.length;
    final prefix = _controller.text.substring(0, cursor);
    final match = _mentionQueryPattern.firstMatch(prefix);
    if (match == null) return;
    final atIndex = match.start + match.group(1)!.length;
    final replacement = '@${suggestion.username} ';
    final nextText = _controller.text.replaceRange(
      atIndex,
      cursor,
      replacement,
    );
    final nextOffset = atIndex + replacement.length;
    _mentionUserIds[suggestion.username.toLowerCase()] = suggestion.userId;
    setState(() {
      _mentionSuggestions = const [];
      _mentionLoading = false;
    });
    _controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
    _composerFocusNode.requestFocus();
  }

  /// Opens the profile for a tapped `@username`. Resolves through the
  /// directory seeded from comments / picker insertions, falling back to a
  /// lookup for an exact username match. Unknown mentions stay highlighted
  /// but navigate nowhere.
  Future<void> _openMention(String username) async {
    final key = username.toLowerCase();
    var userId = _mentionUserIds[key];
    final lookup = widget.onSearchMentions;
    if (userId == null && lookup != null) {
      try {
        final results = await lookup(username);
        for (final suggestion in results) {
          _mentionUserIds[suggestion.username.toLowerCase()] =
              suggestion.userId;
          if (suggestion.username.toLowerCase() == key) {
            userId = suggestion.userId;
          }
        }
      } catch (_) {
        // Unknown mention: leave it highlighted but do not navigate.
      }
    }
    if (userId != null && mounted) widget.onOpenUserProfile(userId);
  }

  void _toggleThreadCollapsed(String commentId) {
    setState(() {
      if (!_collapsedThreadIds.remove(commentId)) {
        _collapsedThreadIds.add(commentId);
      }
    });
  }

  /// Unhides the whole ancestor chain of a newly posted reply so the reply
  /// the user just sent is visible instead of landing in a collapsed thread.
  void _expandAncestorsOf(String commentId) {
    final byId = {for (final comment in _comments) comment.id: comment};
    var current = byId[commentId];
    while (current?.parentCommentId != null) {
      final parentId = current!.parentCommentId!;
      _collapsedThreadIds.remove(parentId);
      current = byId[parentId];
    }
  }

  Set<String> _descendantIds(String commentId) {
    final descendants = <String>{commentId};
    var changed = true;
    while (changed) {
      changed = false;
      for (final comment in _comments) {
        final parentId = comment.parentCommentId;
        if (parentId != null && descendants.contains(parentId)) {
          changed = descendants.add(comment.id) || changed;
        }
      }
    }
    return descendants;
  }

  String _safeCommentError(Object error) {
    final message = error.toString().toLowerCase();
    if (message.contains('sign in') || message.contains('jwt')) {
      return 'Sign in again to post a comment.';
    }
    if (message.contains('reply parent')) {
      return 'That reply target is no longer available.';
    }
    if (message.contains('permission') || message.contains('row-level')) {
      return 'You do not have permission to post this comment.';
    }
    if (message.contains('network') || message.contains('socket')) {
      return 'Check your connection and try again.';
    }
    return 'Could not post comment. Please try again.';
  }

  Future<void> _submit() async {
    final body = _controller.text.trim();
    if (body.isEmpty || _sending) return;
    // Anti-spam rule: no links in comments yet. Rendering already keeps
    // URLs plain and untappable; reject here so a link cannot be posted
    // at all. The composer keeps its text so the user can edit and resend.
    if (commentTextContainsLink(body)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("Links aren't allowed in comments yet."),
        ),
      );
      return;
    }
    setState(() => _sending = true);
    try {
      final comment = await widget.onSubmit(body, _replyingTo?.id);
      if (!mounted) return;
      setState(() {
        _comments.add(comment);
        if (comment.parentCommentId != null) {
          _expandAncestorsOf(comment.id);
        }
        _mentionSuggestions = const [];
        _mentionLoading = false;
        _controller.clear();
        _replyingTo = null;
      });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_safeCommentError(error))));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _toggleLike(FeedComment comment) async {
    if (_processingLikes.contains(comment.id)) return;
    final index = _comments.indexWhere((item) => item.id == comment.id);
    if (index < 0) return;
    final wasLiked = comment.viewerHasLiked;
    final optimistic = comment.copyWith(
      viewerHasLiked: !wasLiked,
      likesCount: (comment.likesCount + (wasLiked ? -1 : 1)).clamp(0, 1 << 30),
    );
    setState(() {
      _processingLikes.add(comment.id);
      _comments[index] = optimistic;
    });
    try {
      final nowLiked = await widget.onToggleLike(comment, wasLiked);
      if (!mounted) return;
      final latestIndex = _comments.indexWhere((item) => item.id == comment.id);
      if (latestIndex < 0) return;
      setState(() {
        _comments[latestIndex] = _comments[latestIndex].copyWith(
          viewerHasLiked: nowLiked,
        );
      });
    } catch (_) {
      if (!mounted) return;
      final latestIndex = _comments.indexWhere((item) => item.id == comment.id);
      if (latestIndex >= 0) setState(() => _comments[latestIndex] = comment);
    } finally {
      if (mounted) setState(() => _processingLikes.remove(comment.id));
    }
  }

  Future<void> _delete(FeedComment comment) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete comment?'),
        content: const Text('This comment and its replies will be removed.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.onDelete(comment);
      if (!mounted) return;
      final removedIds = _descendantIds(comment.id);
      setState(() {
        _comments.removeWhere((item) => removedIds.contains(item.id));
        if (_replyingTo case final reply?) {
          if (removedIds.contains(reply.id)) _replyingTo = null;
        }
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not delete comment.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboardInset),
      child: DraggableScrollableSheet(
        initialChildSize: 0.42,
        minChildSize: 0.25,
        maxChildSize: keyboardInset > 0 ? 0.8 : 0.72,
        expand: false,
        snap: true,
        snapSizes: const [0.42, 0.72],
        builder: (context, scrollController) => ClipRRect(
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(FeedImmersiveTheme.sheetRadius),
          ),
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(
              sigmaX: FeedImmersiveTheme.blurStrong,
              sigmaY: FeedImmersiveTheme.blurStrong,
            ),
            child: DecoratedBox(
              decoration: const BoxDecoration(
                color: FeedImmersiveTheme.glassSurfaceStrong,
                border: Border(
                  top: BorderSide(color: FeedImmersiveTheme.glassBorder),
                ),
              ),
              child: Column(
                children: [
                  const _Grabber(),
                  _Header(label: _countLabel),
                  Expanded(
                    child: _rootComments.isEmpty
                        ? const _EmptyComments()
                        : ListView.builder(
                            controller: scrollController,
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                            itemCount: _rootComments.length,
                            itemBuilder: (context, index) {
                              final comment = _rootComments[index];
                              return _CommentThread(
                                comment: comment,
                                repliesByParent: _repliesByParent,
                                collapsedThreadIds: _collapsedThreadIds,
                                currentUserId: widget.currentUserId,
                                processingLikes: _processingLikes,
                                onOpenUser: widget.onOpenUserProfile,
                                onOpenMention: _openMention,
                                onReply: _beginReply,
                                onLike: _toggleLike,
                                onDelete: _delete,
                                onToggleCollapse: _toggleThreadCollapsed,
                              );
                            },
                          ),
                  ),
                  if (_replyingTo case final reply?)
                    _ReplyBanner(
                      comment: reply,
                      onCancel: () => setState(() => _replyingTo = null),
                    ),
                  if (_emojiPickerVisible)
                    _EmojiPicker(
                      onSelected: _insertEmoji,
                      onClose: () =>
                          setState(() => _emojiPickerVisible = false),
                    ),
                  if (_mentionSuggestions.isNotEmpty || _mentionLoading)
                    _MentionSuggestions(
                      suggestions: _mentionSuggestions,
                      loading: _mentionLoading,
                      onSelected: _insertMention,
                    ),
                  _Composer(
                    controller: _controller,
                    focusNode: _composerFocusNode,
                    sending: _sending,
                    emojiPickerVisible: _emojiPickerVisible,
                    hintText: _replyingTo == null
                        ? 'Add a comment…'
                        : 'Reply to ${_replyingTo!.authorName}…',
                    onToggleEmoji: () => setState(() {
                      _emojiPickerVisible = !_emojiPickerVisible;
                      _mentionSuggestions = const [];
                      _mentionLoading = false;
                    }),
                    onChanged: _onComposerChanged,
                    onSend: _submit,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Grabber extends StatelessWidget {
  const _Grabber();

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(top: 10, bottom: 6),
    width: 40,
    height: 4,
    decoration: BoxDecoration(
      color: FeedImmersiveTheme.inkSubtle,
      borderRadius: BorderRadius.circular(FeedImmersiveTheme.radiusPill),
    ),
  );
}

class _Header extends StatelessWidget {
  const _Header({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 6, 8, 10),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(
              color: FeedImmersiveTheme.ink,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          iconSize: FeedImmersiveTheme.iconSm,
          color: FeedImmersiveTheme.inkMuted,
          icon: const Icon(Icons.close_rounded),
          tooltip: 'Close',
        ),
      ],
    ),
  );
}

class _EmptyComments extends StatelessWidget {
  const _EmptyComments();

  @override
  Widget build(BuildContext context) => const Center(
    child: Padding(
      padding: EdgeInsets.symmetric(vertical: 32),
      child: Text(
        'No comments yet. Start the conversation.',
        style: TextStyle(color: FeedImmersiveTheme.inkMuted, fontSize: 13),
      ),
    ),
  );
}

class _CommentThread extends StatelessWidget {
  const _CommentThread({
    required this.comment,
    required this.repliesByParent,
    required this.collapsedThreadIds,
    required this.currentUserId,
    required this.processingLikes,
    required this.onOpenUser,
    required this.onOpenMention,
    required this.onReply,
    required this.onLike,
    required this.onDelete,
    required this.onToggleCollapse,
    this.depth = 0,
  });

  final FeedComment comment;
  final Map<String, List<FeedComment>> repliesByParent;

  /// Ids of threads whose replies are hidden; owned by the sheet state.
  final Set<String> collapsedThreadIds;
  final String currentUserId;
  final Set<String> processingLikes;
  final ValueChanged<String> onOpenUser;

  /// Opens the profile for a tapped `@username` in a comment body.
  final ValueChanged<String> onOpenMention;
  final ValueChanged<FeedComment> onReply;
  final ValueChanged<FeedComment> onLike;
  final ValueChanged<FeedComment> onDelete;
  final ValueChanged<String> onToggleCollapse;
  final int depth;

  @override
  Widget build(BuildContext context) {
    final replies = repliesByParent[comment.id] ?? const <FeedComment>[];
    final collapsed = collapsedThreadIds.contains(comment.id);
    // Indent caps at 3 levels (78px) so deep nesting stays readable.
    final indentation = (depth * 26.0).clamp(0.0, 78.0);
    return Padding(
      key: Key('comment-thread-${comment.id}'),
      padding: EdgeInsets.only(left: indentation),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _CommentRow(
            comment: comment,
            currentUserId: currentUserId,
            processingLike: processingLikes.contains(comment.id),
            onOpenUser: onOpenUser,
            onOpenMention: onOpenMention,
            onReply: onReply,
            onLike: onLike,
            onDelete: onDelete,
          ),
          if (replies.isNotEmpty)
            GestureDetector(
              key: Key('comment-toggle-replies-${comment.id}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => onToggleCollapse(comment.id),
              child: Padding(
                padding: const EdgeInsets.only(
                  left: 44,
                  top: 2,
                  bottom: 4,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      collapsed
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.keyboard_arrow_up_rounded,
                      size: 16,
                      color: FeedImmersiveTheme.mentionCyan,
                    ),
                    const SizedBox(width: 2),
                    Text(
                      collapsed
                          ? 'Show ${replies.length} ${replies.length == 1 ? 'reply' : 'replies'}'
                          : 'Hide replies',
                      style: const TextStyle(
                        color: FeedImmersiveTheme.mentionCyan,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (!collapsed)
            for (final reply in replies)
              _CommentThread(
                comment: reply,
                repliesByParent: repliesByParent,
                collapsedThreadIds: collapsedThreadIds,
                currentUserId: currentUserId,
                processingLikes: processingLikes,
                onOpenUser: onOpenUser,
                onOpenMention: onOpenMention,
                onReply: onReply,
                onLike: onLike,
                onDelete: onDelete,
                onToggleCollapse: onToggleCollapse,
                depth: depth + 1,
              ),
        ],
      ),
    );
  }
}

class _CommentRow extends StatelessWidget {
  const _CommentRow({
    required this.comment,
    required this.currentUserId,
    required this.processingLike,
    required this.onOpenUser,
    required this.onOpenMention,
    required this.onReply,
    required this.onLike,
    required this.onDelete,
  });

  final FeedComment comment;
  final String currentUserId;
  final bool processingLike;
  final ValueChanged<String> onOpenUser;
  final ValueChanged<String> onOpenMention;
  final ValueChanged<FeedComment> onReply;
  final ValueChanged<FeedComment> onLike;
  final ValueChanged<FeedComment> onDelete;

  @override
  Widget build(BuildContext context) {
    final name = comment.authorName.trim();
    final initial = name.isEmpty ? '?' : name.characters.first.toUpperCase();
    final hasImage = comment.avatarUrl?.trim().isNotEmpty == true;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: () => onOpenUser(comment.userId),
            child: Container(
              width: 34,
              height: 34,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                gradient: FeedImmersiveTheme.brandGradient,
              ),
              clipBehavior: Clip.antiAlias,
              child: hasImage
                  ? Image.network(
                      comment.avatarUrl!,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => _Initial(initial),
                    )
                  : _Initial(initial),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GestureDetector(
                  onTap: () => onOpenUser(comment.userId),
                  child: Text(
                    name.isEmpty ? 'Someone' : name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: FeedImmersiveTheme.ink,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                _CommentContent(
                  content: comment.content,
                  onOpenMention: onOpenMention,
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    Text(
                      _relativeCommentTime(comment.createdAtMillis),
                      style: const TextStyle(
                        color: FeedImmersiveTheme.inkSubtle,
                        fontSize: 11,
                      ),
                    ),
                    const SizedBox(width: 14),
                    GestureDetector(
                      key: Key('comment-reply-${comment.id}'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => onReply(comment),
                      child: const Text(
                        'Reply',
                        style: TextStyle(
                          color: FeedImmersiveTheme.inkMuted,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (comment.userId == currentUserId) ...[
                      const SizedBox(width: 14),
                      GestureDetector(
                        onTap: () => onDelete(comment),
                        child: const Text(
                          'Delete',
                          style: TextStyle(
                            color: FeedImmersiveTheme.error,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            key: Key('comment-like-${comment.id}'),
            onTap: processingLike ? null : () => onLike(comment),
            borderRadius: BorderRadius.circular(20),
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: Column(
                children: [
                  Icon(
                    comment.viewerHasLiked
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    size: 17,
                    color: comment.viewerHasLiked
                        ? FeedImmersiveTheme.likeActive
                        : FeedImmersiveTheme.inkSubtle,
                  ),
                  if (comment.likesCount > 0)
                    Text(
                      '${comment.likesCount}',
                      style: const TextStyle(
                        color: FeedImmersiveTheme.inkSubtle,
                        fontSize: 10,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Comment body where `@username` tokens render highlighted in the cyan
/// mention accent and tappable (opens that user's profile), while everything
/// else — including URLs — stays plain, non-tappable text. No link handling:
/// URLs are never linkified or previewed (anti-spam rule).
class _CommentContent extends StatefulWidget {
  const _CommentContent({
    required this.content,
    required this.onOpenMention,
  });

  final String content;

  /// Called with the username (no `@`) when a mention span is tapped.
  final ValueChanged<String> onOpenMention;

  @override
  State<_CommentContent> createState() => _CommentContentState();
}

class _CommentContentState extends State<_CommentContent> {
  // A mention starts the text or follows whitespace, so `mail@example.com`
  // and `https://example.com/@user` stay plain text.
  static final _mentionPattern = RegExp(r'(^|\s)@([A-Za-z0-9_]{1,30})');

  static const _baseStyle = TextStyle(
    color: FeedImmersiveTheme.inkMuted,
    fontSize: 13,
    height: 1.35,
  );

  List<InlineSpan> _spans = const [];
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void initState() {
    super.initState();
    _rebuildSpans();
  }

  @override
  void didUpdateWidget(covariant _CommentContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.content != widget.content) _rebuildSpans();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  void _rebuildSpans() {
    _disposeRecognizers();
    final spans = <InlineSpan>[];
    final text = widget.content;
    var start = 0;
    for (final match in _mentionPattern.allMatches(text)) {
      // The match includes the leading whitespace/start anchor; the mention
      // itself starts after it.
      final mentionStart = match.start + match.group(1)!.length;
      if (mentionStart > start) {
        spans.add(TextSpan(text: text.substring(start, mentionStart)));
      }
      final username = match.group(2)!;
      final recognizer = TapGestureRecognizer()
        ..onTap = () => widget.onOpenMention(username);
      _recognizers.add(recognizer);
      spans.add(
        TextSpan(
          text: '@$username',
          style: _baseStyle.copyWith(
            color: FeedImmersiveTheme.mentionCyan,
            fontWeight: FontWeight.w700,
          ),
          recognizer: recognizer,
        ),
      );
      start = match.end;
    }
    if (start < text.length) {
      spans.add(TextSpan(text: text.substring(start)));
    }
    _spans = spans;
  }

  @override
  Widget build(BuildContext context) {
    return Text.rich(TextSpan(style: _baseStyle, children: _spans));
  }
}

/// @mention picker above the composer, fed by the app's user directory.
/// Tapping a row inserts `@username ` at the cursor.
class _MentionSuggestions extends StatelessWidget {
  const _MentionSuggestions({
    required this.suggestions,
    required this.loading,
    required this.onSelected,
  });

  final List<MentionSuggestion> suggestions;
  final bool loading;
  final ValueChanged<MentionSuggestion> onSelected;

  @override
  Widget build(BuildContext context) => Container(
    key: const Key('comment-mention-suggestions'),
    constraints: const BoxConstraints(maxHeight: 196),
    color: FeedImmersiveTheme.surfaceElevated,
    child: loading && suggestions.isEmpty
        ? const Padding(
            padding: EdgeInsets.all(12),
            child: Row(
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 10),
                Text(
                  'Searching people…',
                  style: TextStyle(
                    color: FeedImmersiveTheme.inkMuted,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          )
        : ListView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 4),
            itemCount: suggestions.length,
            itemBuilder: (context, index) {
              final suggestion = suggestions[index];
              final name = suggestion.displayName.trim();
              final initial = name.isEmpty
                  ? '?'
                  : name.characters.first.toUpperCase();
              return ListTile(
                key: Key('mention-suggestion-${suggestion.username}'),
                dense: true,
                leading: Container(
                  width: 32,
                  height: 32,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: FeedImmersiveTheme.brandGradient,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    initial,
                    style: const TextStyle(
                      color: FeedImmersiveTheme.onMedia,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                title: Text(
                  name.isEmpty ? suggestion.username : name,
                  style: const TextStyle(
                    color: FeedImmersiveTheme.ink,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                subtitle: Text(
                  '@${suggestion.username}',
                  style: const TextStyle(
                    color: FeedImmersiveTheme.inkMuted,
                    fontSize: 12,
                  ),
                ),
                onTap: () => onSelected(suggestion),
              );
            },
          ),
  );
}

class _ReplyBanner extends StatelessWidget {
  const _ReplyBanner({required this.comment, required this.onCancel});
  final FeedComment comment;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => Container(
    color: FeedImmersiveTheme.surfaceElevated,
    padding: const EdgeInsets.fromLTRB(16, 7, 8, 7),
    child: Row(
      children: [
        Expanded(
          child: Text(
            'Replying to ${comment.authorName}',
            style: const TextStyle(
              color: FeedImmersiveTheme.inkMuted,
              fontSize: 12,
            ),
          ),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          onPressed: onCancel,
          icon: const Icon(
            Icons.close_rounded,
            size: 17,
            color: FeedImmersiveTheme.inkMuted,
          ),
        ),
      ],
    ),
  );
}

class _Initial extends StatelessWidget {
  const _Initial(this.initial);
  final String initial;

  @override
  Widget build(BuildContext context) => Center(
    child: Text(
      initial,
      style: const TextStyle(
        color: FeedImmersiveTheme.onMedia,
        fontSize: 15,
        fontWeight: FontWeight.w800,
      ),
    ),
  );
}

class _EmojiPicker extends StatelessWidget {
  const _EmojiPicker({required this.onSelected, required this.onClose});

  static const emojis = <String>[
    '😀',
    '😂',
    '😍',
    '🥰',
    '😎',
    '😭',
    '😡',
    '🤔',
    '👍',
    '👏',
    '🙏',
    '🔥',
    '❤️',
    '🎉',
    '💯',
    '✨',
  ];

  final ValueChanged<String> onSelected;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Container(
    key: const Key('comment-emoji-picker'),
    padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
    color: FeedImmersiveTheme.surfaceElevated,
    child: Row(
      children: [
        Expanded(
          child: Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final emoji in emojis)
                InkWell(
                  key: Key('comment-emoji-$emoji'),
                  onTap: () => onSelected(emoji),
                  borderRadius: BorderRadius.circular(18),
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Text(emoji, style: const TextStyle(fontSize: 21)),
                  ),
                ),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Close emoji picker',
          onPressed: onClose,
          icon: const Icon(
            Icons.close_rounded,
            color: FeedImmersiveTheme.inkMuted,
          ),
        ),
      ],
    ),
  );
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.focusNode,
    required this.sending,
    required this.emojiPickerVisible,
    required this.hintText,
    required this.onToggleEmoji,
    required this.onChanged,
    required this.onSend,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool sending;
  final bool emojiPickerVisible;
  final String hintText;
  final VoidCallback onToggleEmoji;

  /// Fires on every keystroke so the sheet can offer @mention suggestions.
  final ValueChanged<String> onChanged;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
    child: Row(
      children: [
        // STICKER EXTENSION POINT: stickers ship later. Add a sticker button
        // beside this emoji button and a picker row like _EmojiPicker above
        // the composer. Do not reuse the emoji picker for stickers.
        IconButton(
          key: const Key('comment-emoji-button'),
          tooltip: 'Add emoji',
          onPressed: onToggleEmoji,
          color: emojiPickerVisible
              ? FeedImmersiveTheme.brandPink
              : FeedImmersiveTheme.inkMuted,
          icon: const Icon(Icons.emoji_emotions_outlined),
        ),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: FeedImmersiveTheme.sheetInputSurface,
              borderRadius: BorderRadius.circular(
                FeedImmersiveTheme.radiusPill,
              ),
              border: Border.all(color: FeedImmersiveTheme.glassBorder),
            ),
            child: TextField(
              key: const Key('comment-composer'),
              controller: controller,
              focusNode: focusNode,
              minLines: 1,
              maxLines: 3,
              textInputAction: TextInputAction.send,
              onChanged: onChanged,
              onSubmitted: (_) => onSend(),
              style: const TextStyle(
                color: FeedImmersiveTheme.ink,
                fontSize: 13,
              ),
              cursorColor: FeedImmersiveTheme.brandPink,
              decoration: InputDecoration(
                isDense: true,
                hintText: hintText,
                hintStyle: const TextStyle(color: FeedImmersiveTheme.inkSubtle),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Semantics(
          button: true,
          label: 'Send comment',
          child: GestureDetector(
            onTap: sending
                ? null
                : () {
                    HapticFeedback.selectionClick();
                    onSend();
                  },
            child: Container(
              width: 42,
              height: 42,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                gradient: FeedImmersiveTheme.brandGradient,
                boxShadow: FeedImmersiveTheme.brandGlow,
              ),
              child: Center(
                child: sending
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: FeedImmersiveTheme.onMedia,
                        ),
                      )
                    : const Icon(
                        Icons.send_rounded,
                        size: 18,
                        color: FeedImmersiveTheme.onMedia,
                      ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

String _relativeCommentTime(int createdAtMillis) {
  final created = DateTime.fromMillisecondsSinceEpoch(createdAtMillis);
  final elapsed = DateTime.now().difference(created);
  if (elapsed.inMinutes < 1) return 'now';
  if (elapsed.inHours < 1) return '${elapsed.inMinutes}m';
  if (elapsed.inDays < 1) return '${elapsed.inHours}h';
  if (elapsed.inDays < 7) return '${elapsed.inDays}d';
  return '${created.day}/${created.month}';
}

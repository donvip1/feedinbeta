import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:feedin/src/features/feed/feed_post.dart';
import 'package:feedin/src/features/feed/immersive/comment_sheet.dart';

void main() {
  const post = FeedPost(
    id: 'post-1',
    userId: 'author',
    authorName: 'Author',
    body: 'Post body',
    meta: '@author',
    createdAtMillis: 1,
    commentsCount: 1,
  );
  const root = FeedComment(
    id: 'comment-1',
    userId: 'owner-1',
    authorName: 'Grace',
    authorHandle: '@grace',
    content: 'First comment',
    createdAtMillis: 1,
  );

  testWidgets('comment sheet is draggable and exposes threaded actions', (
    tester,
  ) async {
    String? parentId;
    var openedUser = '';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentSheet(
            post: post,
            comments: const [root],
            currentUserId: 'owner-1',
            onSubmit: (body, parentCommentId) async {
              parentId = parentCommentId;
              return FeedComment(
                id: 'reply-1',
                userId: 'viewer',
                authorName: 'Viewer',
                authorHandle: '@viewer',
                content: body,
                createdAtMillis: 2,
                parentCommentId: parentCommentId,
              );
            },
            onToggleLike: (comment, liked) async => !liked,
            onDelete: (_) async {},
            onOpenUserProfile: (userId) => openedUser = userId,
          ),
        ),
      ),
    );

    expect(find.byType(DraggableScrollableSheet), findsOneWidget);
    expect(find.text('Reply'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);

    await tester.tap(find.text('Grace'));
    expect(openedUser, 'owner-1');

    await tester.tap(find.text('Reply'));
    await tester.pump();
    expect(find.text('Replying to Grace'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('comment-composer')),
      'A threaded reply',
    );
    await tester.tap(find.bySemanticsLabel('Send comment'));
    await tester.pumpAndSettle();

    expect(parentId, 'comment-1');
    expect(find.text('A threaded reply'), findsOneWidget);
  });

  testWidgets('reply-to-reply preserves exact parent and emoji inserts', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const child = FeedComment(
      id: 'reply-1',
      userId: 'owner-2',
      authorName: 'Lin',
      authorHandle: '@lin',
      content: 'Nested once',
      createdAtMillis: 2,
      parentCommentId: 'comment-1',
    );
    String? parentId;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentSheet(
            post: post,
            comments: const [root, child],
            currentUserId: 'viewer',
            onSubmit: (body, selectedParentId) async {
              parentId = selectedParentId;
              return FeedComment(
                id: 'reply-2',
                userId: 'viewer',
                authorName: 'Viewer',
                authorHandle: '@viewer',
                content: body,
                createdAtMillis: 3,
                parentCommentId: selectedParentId,
              );
            },
            onToggleLike: (comment, liked) async => !liked,
            onDelete: (_) async {},
            onOpenUserProfile: (_) {},
          ),
        ),
      ),
    );

    await tester.ensureVisible(find.byKey(const Key('comment-reply-reply-1')));
    await tester.tap(find.byKey(const Key('comment-reply-reply-1')));
    await tester.tap(find.byKey(const Key('comment-emoji-button')));
    await tester.pump();
    expect(find.byKey(const Key('comment-emoji-picker')), findsOneWidget);
    await tester.tap(find.byKey(const Key('comment-emoji-🔥')));
    await tester.enterText(
      find.byKey(const Key('comment-composer')),
      'Deep reply 🔥',
    );
    await tester.tap(find.bySemanticsLabel('Send comment'));
    await tester.pumpAndSettle();

    expect(parentId, 'reply-1');
    expect(find.text('Deep reply 🔥'), findsOneWidget);
    expect(find.byKey(const Key('comment-thread-reply-2')), findsOneWidget);
  });

  testWidgets('deleting a root removes its full descendant subtree', (
    tester,
  ) async {
    const child = FeedComment(
      id: 'reply-1',
      userId: 'owner-1',
      authorName: 'Grace',
      authorHandle: '@grace',
      content: 'Child',
      createdAtMillis: 2,
      parentCommentId: 'comment-1',
    );
    const grandchild = FeedComment(
      id: 'reply-2',
      userId: 'owner-1',
      authorName: 'Grace',
      authorHandle: '@grace',
      content: 'Grandchild',
      createdAtMillis: 3,
      parentCommentId: 'reply-1',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentSheet(
            post: post,
            comments: const [root, child, grandchild],
            currentUserId: 'owner-1',
            onSubmit: (_, _) => throw UnimplementedError(),
            onToggleLike: (comment, liked) async => !liked,
            onDelete: (_) async {},
            onOpenUserProfile: (_) {},
          ),
        ),
      ),
    );

    await tester.tap(find.text('Delete').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();

    expect(find.text('First comment'), findsNothing);
    expect(find.text('Child'), findsNothing);
    expect(find.text('Grandchild'), findsNothing);
  });

  testWidgets('comment likes update optimistically', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentSheet(
            post: post,
            comments: const [root],
            currentUserId: 'viewer',
            onSubmit: (_, _) => throw UnimplementedError(),
            onToggleLike: (comment, liked) async => !liked,
            onDelete: (_) async {},
            onOpenUserProfile: (_) {},
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('comment-like-comment-1')));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
  });

  testWidgets('mention picker inserts @username and the mention opens the profile', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? openedUser;
    String? submittedBody;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentSheet(
            post: post,
            comments: const [root],
            currentUserId: 'viewer',
            onSubmit: (body, parentCommentId) async {
              submittedBody = body;
              return FeedComment(
                id: 'comment-2',
                userId: 'viewer',
                authorName: 'Viewer',
                authorHandle: '@viewer',
                content: body,
                createdAtMillis: 2,
                parentCommentId: parentCommentId,
              );
            },
            onToggleLike: (comment, liked) async => !liked,
            onDelete: (_) async {},
            onOpenUserProfile: (userId) => openedUser = userId,
            onSearchMentions: (_) async => const [
              MentionSuggestion(
                userId: 'user-grace',
                displayName: 'Grace',
                username: 'grace',
              ),
            ],
          ),
        ),
      ),
    );

    await tester.enterText(
      find.byKey(const Key('comment-composer')),
      '@gr',
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mention-suggestion-grace')), findsOneWidget);

    await tester.tap(find.byKey(const Key('mention-suggestion-grace')));
    await tester.pump();
    final composer = tester.widget<TextField>(
      find.byKey(const Key('comment-composer')),
    );
    expect(composer.controller!.text, '@grace ');

    await tester.tap(find.bySemanticsLabel('Send comment'));
    await tester.pumpAndSettle();
    expect(submittedBody, '@grace');
    expect(find.text('@grace'), findsOneWidget);

    // Tap on the mention glyphs themselves (the RichText box is full-width,
    // so its centre is empty space, not the span).
    await tester.tapAt(
      tester.getTopLeft(find.text('@grace')) + const Offset(10, 7),
    );
    await tester.pump();
    expect(openedUser, 'user-grace');
  });

  testWidgets('threads with more than three replies start collapsed', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final replies = List<FeedComment>.generate(
      4,
      (index) => FeedComment(
        id: 'reply-${index + 1}',
        userId: 'owner-2',
        authorName: 'Lin',
        authorHandle: '@lin',
        content: 'Reply ${index + 1}',
        createdAtMillis: 2 + index,
        parentCommentId: 'comment-1',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentSheet(
            post: post,
            comments: [root, ...replies],
            currentUserId: 'viewer',
            onSubmit: (_, _) => throw UnimplementedError(),
            onToggleLike: (comment, liked) async => !liked,
            onDelete: (_) async {},
            onOpenUserProfile: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('Show 4 replies'), findsOneWidget);
    expect(find.text('Reply 1'), findsNothing);

    await tester.tap(find.text('Show 4 replies'));
    await tester.pump();
    expect(find.text('Hide replies'), findsOneWidget);
    expect(find.text('Reply 1'), findsOneWidget);

    // Liking works at a nested level too.
    await tester.tap(find.byKey(const Key('comment-like-reply-1')));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);

    await tester.tap(find.text('Hide replies'));
    await tester.pump();
    expect(find.text('Reply 1'), findsNothing);
    expect(find.text('Show 4 replies'), findsOneWidget);
  });

  testWidgets('replying to a collapsed thread reveals the new reply', (
    tester,
  ) async {
    final replies = List<FeedComment>.generate(
      4,
      (index) => FeedComment(
        id: 'reply-${index + 1}',
        userId: 'owner-2',
        authorName: 'Lin',
        authorHandle: '@lin',
        content: 'Reply ${index + 1}',
        createdAtMillis: 2 + index,
        parentCommentId: 'comment-1',
      ),
    );
    String? parentId;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentSheet(
            post: post,
            comments: [root, ...replies],
            currentUserId: 'viewer',
            onSubmit: (body, selectedParentId) async {
              parentId = selectedParentId;
              return FeedComment(
                id: 'reply-5',
                userId: 'viewer',
                authorName: 'Viewer',
                authorHandle: '@viewer',
                content: body,
                createdAtMillis: 9,
                parentCommentId: selectedParentId,
              );
            },
            onToggleLike: (comment, liked) async => !liked,
            onDelete: (_) async {},
            onOpenUserProfile: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('Show 4 replies'), findsOneWidget);
    await tester.tap(find.text('Reply'));
    await tester.pump();
    expect(find.text('Replying to Grace'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('comment-composer')),
      'New reply',
    );
    await tester.tap(find.bySemanticsLabel('Send comment'));
    await tester.pumpAndSettle();

    expect(parentId, 'comment-1');
    expect(find.text('Hide replies'), findsOneWidget);
    expect(find.text('New reply'), findsOneWidget);
  });

  testWidgets('URLs and email-like text in comments stay plain and untappable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const linkComment = FeedComment(
      id: 'comment-9',
      userId: 'owner-1',
      authorName: 'Grace',
      authorHandle: '@grace',
      content: 'https://example.com/deal',
      createdAtMillis: 9,
    );
    const emailComment = FeedComment(
      id: 'comment-10',
      userId: 'owner-1',
      authorName: 'Grace',
      authorHandle: '@grace',
      content: 'mail@example.com',
      createdAtMillis: 10,
    );
    String? openedUser;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentSheet(
            post: post,
            comments: const [root, linkComment, emailComment],
            currentUserId: 'viewer',
            onSubmit: (_, _) => throw UnimplementedError(),
            onToggleLike: (comment, liked) async => !liked,
            onDelete: (_) async {},
            onOpenUserProfile: (userId) => openedUser = userId,
          ),
        ),
      ),
    );

    expect(
      find.textContaining('https://example.com/deal'),
      findsOneWidget,
    );
    // Tap on the URL glyphs themselves (the RichText box is full-width,
    // so its centre is empty space, not the span).
    await tester.tapAt(
      tester.getTopLeft(find.textContaining('https://example.com/deal')) +
          const Offset(10, 7),
    );
    await tester.pump();
    expect(openedUser, isNull);

    expect(find.textContaining('mail@example.com'), findsOneWidget);
    await tester.tapAt(
      tester.getTopLeft(find.textContaining('mail@example.com')) +
          const Offset(10, 7),
    );
    await tester.pump();
    expect(openedUser, isNull);
  });

  test('commentTextContainsLink flags links, not plain text', () {
    // Links in every form the anti-spam rule covers.
    expect(commentTextContainsLink('see https://example.com/deal'), isTrue);
    expect(commentTextContainsLink('http://example.com'), isTrue);
    expect(commentTextContainsLink('check www.example.com out'), isTrue);
    expect(commentTextContainsLink('visit example.com now'), isTrue);
    expect(commentTextContainsLink('mail@example.com'), isTrue);
    expect(commentTextContainsLink('HTTPS://EXAMPLE.COM/X'), isTrue);
    // Plain text, mentions, versions and emoji are not links.
    expect(commentTextContainsLink('Great story, loved it!'), isFalse);
    expect(commentTextContainsLink('@grace you were right'), isFalse);
    expect(commentTextContainsLink('version 2.5 is out'), isFalse);
    expect(commentTextContainsLink('so good 🔥❤️'), isFalse);
    expect(commentTextContainsLink('e.g. this one'), isFalse);
  });

  testWidgets('submitting a link is rejected and never calls onSubmit', (
    tester,
  ) async {
    var submitted = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentSheet(
            post: post,
            comments: const [root],
            currentUserId: 'viewer',
            onSubmit: (_, _) async {
              submitted = true;
              return root;
            },
            onToggleLike: (comment, liked) async => !liked,
            onDelete: (_) async {},
            onOpenUserProfile: (_) {},
          ),
        ),
      ),
    );

    await tester.enterText(
      find.byKey(const Key('comment-composer')),
      'deal here https://example.com/deal',
    );
    await tester.tap(find.bySemanticsLabel('Send comment'));
    await tester.pump();

    expect(submitted, isFalse);
    expect(find.text("Links aren't allowed in comments yet."), findsOneWidget);
    // The composer keeps the text so the user can edit and resend.
    expect(
      find.text('deal here https://example.com/deal'),
      findsOneWidget,
    );
    expect(find.text('https://example.com/deal'), findsNothing);
  });
}

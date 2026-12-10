import 'package:feedin/src/features/feed/immersive/feed_action_rail.dart';
import 'package:feedin/src/features/feed/immersive/immersive_audio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() {
    immersiveFeedMuted.value = false;
  });

  Widget host() {
    return MaterialApp(
      home: Scaffold(
        backgroundColor: Colors.black,
        body: Align(
          alignment: Alignment.centerRight,
          child: FeedActionRail(
            likesCount: 10,
            commentsCount: 4,
            refeedsCount: 2,
            isLiked: false,
            isRefeeded: false,
            onLike: () {},
            onComment: () {},
            onRefeed: () {},
            onGift: () {},
            onShare: () {},
          ),
        ),
      ),
    );
  }

  testWidgets('Rail shows Mute, Like, Comment, Repost, Gift, Share in order',
      (tester) async {
    await tester.pumpWidget(host());

    final keys = [
      const Key('feed-action-mute'),
      const Key('feed-action-like'),
      const Key('feed-action-comment'),
      const Key('feed-action-refeed'),
      const Key('feed-action-gift'),
      const Key('feed-action-share'),
    ];
    for (final key in keys) {
      expect(find.byKey(key), findsOneWidget);
    }
    // Mute is the first (top) item in the rail, above Like.
    var previousTop = -1.0;
    for (final key in keys) {
      final top = tester.getTopLeft(find.byKey(key)).dy;
      expect(top, greaterThan(previousTop));
      previousTop = top;
    }
    // No avatar, views metric, save button, or "more" expansion.
    expect(find.byIcon(Icons.visibility_outlined), findsNothing);
    expect(find.byKey(const Key('feed-action-more')), findsNothing);
    expect(find.byKey(const Key('feed-action-save')), findsNothing);
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('Mute toggles the shared mute flag', (tester) async {
    await tester.pumpWidget(host());
    expect(find.byIcon(Icons.volume_up), findsOneWidget);

    await tester.tap(find.byKey(const Key('feed-action-mute')));
    await tester.pump();

    expect(immersiveFeedMuted.value, isTrue);
    expect(find.byIcon(Icons.volume_off), findsOneWidget);
  });

  testWidgets('Visible controls retain accessible tap targets', (tester) async {
    await tester.pumpWidget(host());

    for (final key in const [
      Key('feed-action-mute'),
      Key('feed-action-like'),
      Key('feed-action-comment'),
      Key('feed-action-refeed'),
      Key('feed-action-gift'),
      Key('feed-action-share'),
    ]) {
      final size = tester.getSize(find.byKey(key));
      expect(size.width, greaterThanOrEqualTo(44));
      expect(size.height, greaterThanOrEqualTo(44));
    }
  });
}

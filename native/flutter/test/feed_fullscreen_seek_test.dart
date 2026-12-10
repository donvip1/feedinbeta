import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player/video_player.dart';

import 'package:feedin/src/features/feed/immersive/fullscreen_seek.dart';

void main() {
  group('fullscreenSeekZoneFor — thirds rule', () {
    test('left third rewinds', () {
      expect(
        fullscreenSeekZoneFor(dx: 0, width: 300),
        FullscreenSeekZone.rewind,
      );
      expect(
        fullscreenSeekZoneFor(dx: 99, width: 300),
        FullscreenSeekZone.rewind,
      );
    });

    test('middle third likes (including the exact third boundaries)', () {
      expect(
        fullscreenSeekZoneFor(dx: 100, width: 300),
        FullscreenSeekZone.like,
      );
      expect(
        fullscreenSeekZoneFor(dx: 150, width: 300),
        FullscreenSeekZone.like,
      );
      expect(
        fullscreenSeekZoneFor(dx: 200, width: 300),
        FullscreenSeekZone.like,
      );
    });

    test('right third forwards', () {
      expect(
        fullscreenSeekZoneFor(dx: 201, width: 300),
        FullscreenSeekZone.forward,
      );
      expect(
        fullscreenSeekZoneFor(dx: 299, width: 300),
        FullscreenSeekZone.forward,
      );
    });

    test('zero width falls back to like', () {
      expect(
        fullscreenSeekZoneFor(dx: 0, width: 0),
        FullscreenSeekZone.like,
      );
    });
  });

  group('clampSeekPosition — never before 0, never past duration', () {
    const duration = Duration(seconds: 60);

    test('forward 10s from mid-video lands exactly 10s ahead', () {
      expect(
        clampSeekPosition(
          const Duration(seconds: 30),
          kFullscreenSeekStep,
          duration,
        ),
        const Duration(seconds: 40),
      );
    });

    test('back 10s from mid-video lands exactly 10s behind', () {
      expect(
        clampSeekPosition(
          const Duration(seconds: 30),
          -kFullscreenSeekStep,
          duration,
        ),
        const Duration(seconds: 20),
      );
    });

    test('back 10s from 5s clamps to zero, never negative', () {
      expect(
        clampSeekPosition(
          const Duration(seconds: 5),
          -kFullscreenSeekStep,
          duration,
        ),
        Duration.zero,
      );
    });

    test('forward 10s from 55s clamps to duration, never past it', () {
      expect(
        clampSeekPosition(
          const Duration(seconds: 55),
          kFullscreenSeekStep,
          duration,
        ),
        duration,
      );
    });

    test('short video: a 5s clip clamps both ways inside its own duration',
        () {
      const short = Duration(seconds: 5);
      expect(
        clampSeekPosition(
          const Duration(seconds: 2),
          kFullscreenSeekStep,
          short,
        ),
        short,
      );
      expect(
        clampSeekPosition(
          const Duration(seconds: 2),
          -kFullscreenSeekStep,
          short,
        ),
        Duration.zero,
      );
    });

    test('unknown duration leaves the position unchanged', () {
      expect(
        clampSeekPosition(
          const Duration(seconds: 10),
          kFullscreenSeekStep,
          Duration.zero,
        ),
        const Duration(seconds: 10),
      );
    });
  });

  testWidgets('FullscreenSeekTimeline mounts with playhead and seek label',
      (tester) async {
    // Uninitialised controller: the timeline still renders (progress
    // indicator handles the uninitialised state); no platform channel
    // is touched until initialise() is called.
    final controller = VideoPlayerController.networkUrl(
      Uri.parse('https://cdn.example.com/videos/reel.mp4'),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FullscreenSeekTimeline(controller: controller),
        ),
      ),
    );

    expect(find.byKey(const Key('fullscreen-seek-timeline')), findsOneWidget);
    expect(find.byKey(const Key('fullscreen-seek-playhead')), findsOneWidget);
    expect(
      find.bySemanticsLabel('Video timeline, drag to seek'),
      findsOneWidget,
    );
  });
}

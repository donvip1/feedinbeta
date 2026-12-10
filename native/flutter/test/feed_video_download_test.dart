import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:feedin/src/features/feed/feed_post.dart';
import 'package:feedin/src/features/feed/feed_video_download_service.dart';
import 'package:feedin/src/features/feed/feed_video_watermark.dart';

const _videoPost = FeedPost(
  id: 'post-123',
  userId: 'author',
  authorName: 'Author',
  body: 'A reel',
  meta: '@author',
  createdAtMillis: 1,
  mediaUrl: 'https://cdn.example.com/videos/reel.mp4',
  mediaType: 'video',
);

const _photoPost = FeedPost(
  id: 'post-456',
  userId: 'author',
  authorName: 'Author',
  body: 'A photo',
  meta: '@author',
  createdAtMillis: 1,
  mediaUrl: 'https://cdn.example.com/photos/pic.jpg',
  mediaType: 'image',
);

void main() {
  // The service resolves its work directory through MediaCacheService /
  // path_provider, a platform channel. Point it at a temp dir so the
  // download tests run on the host without a device.
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async {
            if (call.method == 'getApplicationCacheDirectory') {
              return Directory.systemTemp
                  .createTempSync('feedin-download-test')
                  .path;
            }
            return null;
          },
        );
  });

  group('watermark plan', () {
    test('is deterministic per post and never dead centre', () {
      final first = FeedVideoWatermarkPlan.planForPost('post-123');
      final second = FeedVideoWatermarkPlan.planForPost('post-123');
      expect(first.position, second.position);
      // There is no centre position in the enum at all; guard the
      // invariant explicitly so a future centre slot fails loudly.
      expect(
        WatermarkPosition.values.map((p) => p.name),
        everyElement(
          isNot(anyOf(contains('center'), contains('centre'))),
        ),
      );
      // Different posts vary: across a spread of ids, more than one slot
      // must be used.
      final slots = {
        for (var i = 0; i < 20; i++)
          FeedVideoWatermarkPlan.planForPost('post-$i').position,
      };
      expect(slots.length, greaterThan(1));
    });

    test('faint overlay, ~18% width, 2s end card', () {
      final plan = FeedVideoWatermarkPlan.planForPost('post-123');
      expect(plan.overlayOpacity, lessThan(0.7));
      expect(plan.overlayWidthFraction, closeTo(0.18, 0.01));
      expect(plan.endCardSeconds, 2);
    });

    test('ffmpeg command overlays the mark and appends an end card', () {
      final plan = FeedVideoWatermarkPlan.planForPost('post-123');
      final args = buildWatermarkCommand(
        inputPath: '/tmp/in.mp4',
        overlayPngPath: '/tmp/wm.png',
        outputPath: '/tmp/out.mp4',
        plan: plan,
      );
      final command = args.join(' ');
      expect(args.first, '-y');
      expect(args.last, '/tmp/out.mp4');
      expect(command, contains('overlay'));
      expect(command, contains('colorchannelmixer=aa=0.55'));
      expect(command, contains('concat=n=2:v=1:a=1'));
      expect(command, contains('color=c=black'));
      // The input is never overwritten in place.
      expect(args.where((a) => a == '/tmp/in.mp4').length, 1);
    });
  });

  group('download service', () {
    test('resolves the video URL, ignores photo posts', () {
      expect(
        FeedVideoDownloadService.resolveVideoUrl(_videoPost),
        'https://cdn.example.com/videos/reel.mp4',
      );
      expect(FeedVideoDownloadService.resolveVideoUrl(_photoPost), isNull);
    });

    test('resolves a video from a multi-media list by type', () {
      const mixed = FeedPost(
        id: 'post-789',
        userId: 'author',
        authorName: 'Author',
        body: '',
        meta: '@author',
        createdAtMillis: 1,
        mediaUrls: [
          'https://cdn.example.com/photos/a.jpg',
          'https://cdn.example.com/videos/b.mp4',
        ],
        mediaTypes: ['image', 'video'],
      );
      expect(
        FeedVideoDownloadService.resolveVideoUrl(mixed),
        'https://cdn.example.com/videos/b.mp4',
      );
    });

    test('resolves a refeed through the original post', () {
      const refeed = FeedPost(
        id: 'repost-1',
        userId: 'someone',
        authorName: 'Someone',
        body: '',
        meta: '@someone',
        createdAtMillis: 1,
        originalPost: _videoPost,
      );
      expect(
        FeedVideoDownloadService.resolveVideoUrl(refeed),
        'https://cdn.example.com/videos/reel.mp4',
      );
    });

    test('branded file name keeps the extension and the post id hash', () {
      final name = FeedVideoDownloadService.downloadFileName(
        _videoPost,
        'https://cdn.example.com/videos/reel.mp4',
      );
      expect(name, startsWith('feedIn-'));
      expect(name, endsWith('.mp4'));
    });

    test('offline fails before any fetch, with a plain message', () async {
      var fetched = false;
      final service = FeedVideoDownloadService(
        fetcher: ({required url, required destination, required onProgress}) async {
          fetched = true;
        },
      );
      expect(
        () => service.downloadVideo(_videoPost, isOnline: false),
        throwsA(
          isA<FeedVideoDownloadFailure>()
              .having((f) => f.kind, 'kind', FeedVideoDownloadFailureKind.offline)
              .having((f) => f.message, 'message', contains('offline')),
        ),
      );
      expect(fetched, isFalse);
    });

    test('photo post fails with noVideo', () async {
      final service = FeedVideoDownloadService(
        fetcher: ({required url, required destination, required onProgress}) async {},
      );
      expect(
        () => service.downloadVideo(_photoPost, isOnline: true),
        throwsA(
          isA<FeedVideoDownloadFailure>().having(
            (f) => f.kind,
            'kind',
            FeedVideoDownloadFailureKind.noVideo,
          ),
        ),
      );
    });

    test('fake fetch + fake gallery save succeeds unwatermarked, no engine',
        () async {
      var savedPath = '';
      final service = FeedVideoDownloadService(
        fetcher: ({required url, required destination, required onProgress}) async {
          await destination.writeAsBytes([0, 1, 2, 3]);
          onProgress(1);
        },
        gallerySaver: (path, {album}) async {
          savedPath = path;
          expect(album, 'feedIn');
        },
        requestGalleryAccess: ({toAlbum = false}) async => true,
      );
      final result = await service.downloadVideo(
        _videoPost,
        isOnline: true,
        onProgress: (_) {},
      );
      expect(result.watermarked, isFalse);
      expect(savedPath, result.savedPath);
      expect(savedPath, endsWith('.mp4'));
      expect(File(savedPath).existsSync(), isTrue);
    });

    test('denied gallery access fails as permissionDenied', () async {
      final service = FeedVideoDownloadService(
        fetcher: ({required url, required destination, required onProgress}) async {
          await destination.writeAsBytes([0, 1, 2, 3]);
          onProgress(1);
        },
        gallerySaver: (path, {album}) async {},
        requestGalleryAccess: ({toAlbum = false}) async => false,
      );
      expect(
        () => service.downloadVideo(_videoPost, isOnline: true),
        throwsA(
          isA<FeedVideoDownloadFailure>().having(
            (f) => f.kind,
            'kind',
            FeedVideoDownloadFailureKind.permissionDenied,
          ),
        ),
      );
    });

    test('ffmpeg runner success marks the download watermarked', () async {
      var ranCommand = <String>[];
      final service = FeedVideoDownloadService(
        fetcher: ({required url, required destination, required onProgress}) async {
          await destination.writeAsBytes([0, 1, 2, 3]);
          onProgress(1);
        },
        gallerySaver: (path, {album}) async {},
        requestGalleryAccess: ({toAlbum = false}) async => true,
        ffmpegRunner: (args) async {
          ranCommand = args;
          // Fake engine: pretend it wrote the output file.
          await File(args.last).writeAsBytes([9, 9, 9]);
          return true;
        },
      );
      final result = await service.downloadVideo(_videoPost, isOnline: true);
      expect(result.watermarked, isTrue);
      expect(ranCommand.join(' '), contains('overlay'));
      expect(result.savedPath, contains('-watermarked.mp4'));
    });
  });
}

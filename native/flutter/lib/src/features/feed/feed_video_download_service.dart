import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:gal/gal.dart';

import '../../core/storage/media_cache_service.dart';
import 'feed_post.dart';
import 'feed_video_watermark.dart';
import 'immersive/feedin_watermark_images.dart';

/// Runs an FFmpeg command and reports whether it succeeded.
///
/// This is the seam where a video engine plugs in later: pass a runner
/// that executes [buildWatermarkCommand] (e.g. via an FFmpeg plugin) and
/// downloads become watermarked. With no runner — the state of this
/// branch — downloads save the original video bytes unchanged; see
/// [FeedVideoDownloadResult.watermarked] and the file header of
/// `feed_video_watermark.dart` for why no engine is bundled.
typedef FFmpegRunner = Future<bool> Function(List<String> args);

/// Fetches [url] into [destination], reporting 0-1 progress. The default
/// implementation streams with [HttpClient]; tests inject a fake.
typedef VideoFetcher =
    Future<void> Function({
      required String url,
      required File destination,
      required void Function(double progress) onProgress,
    });

/// Saves a local video file into the device gallery. Defaults to
/// [Gal.putVideo] into the `feedIn` album; tests inject a fake.
typedef GallerySaver =
    Future<void> Function(String path, {String? album});

/// Asks the OS for gallery access. Defaults to [Gal.requestAccess];
/// tests inject a fake.
typedef GalleryAccessRequester = Future<bool> Function({bool toAlbum});

/// Why a video download failed, in plain terms the UI can show as-is.
enum FeedVideoDownloadFailureKind {
  /// No connection (checked before any work starts).
  offline,

  /// The post has no playable video URL, or the URL is malformed.
  noVideo,

  /// The server answered with an error, or the transfer broke.
  downloadFailed,

  /// The user declined gallery access, or the OS will not prompt again.
  permissionDenied,

  /// The gallery refused the file (unsupported format / out of space).
  saveFailed,
}

/// A failed download: a [kind] for branching and a [message] safe to show
/// to the user verbatim.
class FeedVideoDownloadFailure implements Exception {
  const FeedVideoDownloadFailure(this.kind, this.message);

  final FeedVideoDownloadFailureKind kind;
  final String message;
}

/// The outcome of a video download.
///
/// HONESTY CONTRACT: [watermarked] is false unless an [FFmpegRunner] was
/// supplied and reported success. When false, [savedPath] is the ORIGINAL
/// uploaded video, byte-for-byte — no burned-in watermark, no end card —
/// saved only under a `feedIn-…` filename in the `feedIn` gallery album.
/// Callers must not tell the user the saved file is watermarked when this
/// is false. The original video on the server is never modified.
class FeedVideoDownloadResult {
  const FeedVideoDownloadResult({
    required this.savedPath,
    required this.watermarked,
    required this.watermarkPosition,
    required this.fromCache,
  });

  /// Gallery path of the saved file (as returned by the gallery saver).
  final String savedPath;

  /// True only when the FFmpeg burn-in ran and succeeded.
  final bool watermarked;

  /// The watermark slot this download was planned for (applied only when
  /// [watermarked] is true; otherwise the slot the next burn-in will use).
  final WatermarkPosition watermarkPosition;

  /// True when the video came from the feed media cache, not the network.
  final bool fromCache;
}

/// Downloads one feed video/reel to the device gallery.
///
/// Flow: resolve the post's video URL → reuse the feed media cache when
/// present, otherwise stream-download with progress → if an [FFmpegRunner]
/// is supplied, burn the watermark plan into a NEW file (the cached /
/// downloaded copy is the input; the original is never rewritten) →
/// save the result to the gallery (`feedIn` album) with a progress
/// callback for the UI.
///
/// Photo posts are out of scope: [resolveVideoUrl] returns null for them
/// and the download fails with [FeedVideoDownloadFailureKind.noVideo].
class FeedVideoDownloadService {
  FeedVideoDownloadService({
    this.mediaCacheService = const MediaCacheService(),
    this.ffmpegRunner,
    this.fetcher = defaultVideoFetcher,
    this.gallerySaver = _defaultGallerySaver,
    this.requestGalleryAccess = _defaultRequestGalleryAccess,
    this.galleryAlbum = 'feedIn',
  });

  final MediaCacheService mediaCacheService;

  /// When null, no burn-in runs and downloads save the original bytes.
  final FFmpegRunner? ffmpegRunner;

  final VideoFetcher fetcher;
  final GallerySaver gallerySaver;
  final GalleryAccessRequester requestGalleryAccess;
  final String galleryAlbum;

  /// The post's playable video URL, or null when the post has no video.
  ///
  /// Refeed wrappers resolve through [FeedPost.displayedPost]. A local
  /// (just-recorded, not yet uploaded) video resolves to its local path.
  static String? resolveVideoUrl(FeedPost post) {
    final content = post.displayedPost;
    final types = content.mediaTypes;
    final urls = content.mediaUrls;
    for (var i = 0; i < urls.length; i++) {
      final type = i < types.length ? types[i] : content.mediaType;
      if (type == 'video' && urls[i].trim().isNotEmpty) {
        return urls[i].trim();
      }
    }
    if (content.mediaType == 'video' &&
        content.mediaUrl != null &&
        content.mediaUrl!.trim().isNotEmpty) {
      return content.mediaUrl!.trim();
    }
    final local = content.localMediaPath;
    if (local != null &&
        local.isNotEmpty &&
        (content.mediaType == 'video' || local.endsWith('.mp4'))) {
      return local;
    }
    return null;
  }

  /// Download file name: branded, traceable to the post, never the
  /// server's opaque storage name.
  static String downloadFileName(FeedPost post, String videoUrl) {
    final uri = Uri.tryParse(videoUrl);
    var extension = '.mp4';
    if (uri != null) {
      final last = uri.path.split('/').last;
      final dot = last.lastIndexOf('.');
      if (dot != -1 && dot < last.length - 1) {
        final ext = last.substring(dot).split('?').first.toLowerCase();
        if (ext.length <= 5 && RegExp(r'^\.[a-z0-9]+$').hasMatch(ext)) {
          extension = ext;
        }
      }
    }
    final shortId = sha1.convert(post.displayedPost.id.codeUnits).toString().substring(0, 8);
    return 'feedIn-$shortId$extension';
  }

  Future<FeedVideoDownloadResult> downloadVideo(
    FeedPost post, {
    required bool isOnline,
    void Function(double progress)? onProgress,
  }) async {
    final videoUrl = resolveVideoUrl(post);
    if (videoUrl == null) {
      throw const FeedVideoDownloadFailure(
        FeedVideoDownloadFailureKind.noVideo,
        'This post has no video to download.',
      );
    }
    final isLocalFile = !videoUrl.contains('://');
    if (!isLocalFile && !isOnline) {
      throw const FeedVideoDownloadFailure(
        FeedVideoDownloadFailureKind.offline,
        'You are offline. Reconnect and try the download again.',
      );
    }

    final plan = FeedVideoWatermarkPlan.planForPost(post.displayedPost.id);
    final cacheDir = await mediaCacheService.mediaCacheDirectory();
    final workDir = Directory('${cacheDir.path}/downloads');
    if (!workDir.existsSync()) await workDir.create(recursive: true);
    final fileName = downloadFileName(post, videoUrl);
    final workFile = File('${workDir.path}/$fileName');

    var fromCache = false;
    if (isLocalFile) {
      final local = File(videoUrl);
      if (!local.existsSync()) {
        throw const FeedVideoDownloadFailure(
          FeedVideoDownloadFailureKind.noVideo,
          'This video is not on your device any more.',
        );
      }
      await local.copy(workFile.path);
    } else {
      // Reuse the feed's cached copy when present — the player may already
      // have downloaded this exact video, so do not fetch it twice.
      final cachedPath = await mediaCacheService.cachedFilePath(videoUrl);
      final cached = File(cachedPath);
      if (cached.existsSync() && await cached.length() > 0) {
        await cached.copy(workFile.path);
        fromCache = true;
        onProgress?.call(1);
      } else {
        try {
          await fetcher(
            url: videoUrl,
            destination: workFile,
            onProgress: (value) => onProgress?.call(value.clamp(0, 1)),
          );
        } catch (_) {
          if (workFile.existsSync()) await workFile.delete();
          throw const FeedVideoDownloadFailure(
            FeedVideoDownloadFailureKind.downloadFailed,
            'Could not download this video. Check your connection and try again.',
          );
        }
      }
    }
    onProgress?.call(1);

    // Burn the watermark into a NEW file when an engine is plugged in.
    // Without one, the original bytes are saved as-is (see class docs).
    var fileToSave = workFile;
    var watermarked = false;
    final runner = ffmpegRunner;
    if (runner != null) {
      final overlayFile = File('${workDir.path}/feedin-watermark.png');
      await overlayFile.writeAsBytes(feedinWatermarkBytes);
      final watermarkedFile = File(
        '${workDir.path}/${fileName.replaceFirst(RegExp(r'\.[^.]+$'), '-watermarked.mp4')}',
      );
      try {
        final ok = await runner(
          buildWatermarkCommand(
            inputPath: workFile.path,
            overlayPngPath: overlayFile.path,
            outputPath: watermarkedFile.path,
            plan: plan,
          ),
        );
        if (ok && watermarkedFile.existsSync()) {
          fileToSave = watermarkedFile;
          watermarked = true;
        }
      } catch (_) {
        // A failed burn-in must not lose the download: fall through and
        // save the original, unwatermarked, like the no-engine path.
        watermarked = false;
        fileToSave = workFile;
      } finally {
        if (overlayFile.existsSync()) await overlayFile.delete();
      }
    }

    // Gallery access: Android 10+ inserts via MediaStore with no storage
    // permission; older Android / iOS prompt here. A denial is a plain
    // message, not a crash, and the user can retry from Settings.
    try {
      final granted = await requestGalleryAccess(toAlbum: true);
      if (!granted) {
        throw const FeedVideoDownloadFailure(
          FeedVideoDownloadFailureKind.permissionDenied,
          'Allow feedIn to save videos to your gallery, then try again.',
        );
      }
      await gallerySaver(fileToSave.path, album: galleryAlbum);
    } on FeedVideoDownloadFailure {
      rethrow;
    } on GalException catch (error) {
      throw FeedVideoDownloadFailure(
        error.type == GalExceptionType.accessDenied
            ? FeedVideoDownloadFailureKind.permissionDenied
            : FeedVideoDownloadFailureKind.saveFailed,
        error.type == GalExceptionType.accessDenied
            ? 'Allow feedIn to save videos to your gallery, then try again.'
            : error.type == GalExceptionType.notEnoughSpace
                ? 'Not enough space on your device to save this video.'
                : 'Could not save this video to your gallery. Try again.',
      );
    } catch (_) {
      throw const FeedVideoDownloadFailure(
        FeedVideoDownloadFailureKind.saveFailed,
        'Could not save this video to your gallery. Try again.',
      );
    }

    return FeedVideoDownloadResult(
      savedPath: fileToSave.path,
      watermarked: watermarked,
      watermarkPosition: plan.position,
      fromCache: fromCache,
    );
  }

  static Future<void> defaultVideoFetcher({
    required String url,
    required File destination,
    required void Function(double progress) onProgress,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      throw const FormatException('Invalid video URL');
    }
    final client = HttpClient();
    try {
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 60));
      final response = await request
          .close()
          .timeout(const Duration(seconds: 60));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('HTTP ${response.statusCode} for $url');
      }
      final total = response.contentLength;
      var received = 0;
      final sink = destination.openWrite();
      try {
        await for (final chunk in response) {
          received += chunk.length;
          sink.add(chunk);
          if (total > 0) onProgress(received / total);
        }
      } finally {
        await sink.close();
      }
    } finally {
      client.close();
    }
  }

  static Future<void> _defaultGallerySaver(
    String path, {
    String? album,
  }) => Gal.putVideo(path, album: album);

  static Future<bool> _defaultRequestGalleryAccess({bool toAlbum = false}) =>
      Gal.requestAccess(toAlbum: toAlbum);
}

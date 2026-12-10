import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

class MediaCacheService {
  const MediaCacheService();

  static const cacheDirectoryName = 'feedin_media_cache';

  /// One shared client for all downloads. The old code created a fresh
  /// `HttpClient()` per file and never closed it, leaking sockets on
  /// every feed refresh (up to 30 per refresh).
  static final HttpClient _client = HttpClient();

  static const _downloadTimeout = Duration(seconds: 60);

  Future<Directory> mediaCacheDirectory() async {
    final root = await getApplicationCacheDirectory();
    final directory = Directory('${root.path}/$cacheDirectoryName');
    if (!directory.existsSync()) {
      await directory.create(recursive: true);
    }
    return directory;
  }

  Future<MediaCacheSnapshot> snapshot() async {
    final directory = await mediaCacheDirectory();
    var fileCount = 0;
    var totalBytes = 0;

    await for (final entity in directory.list(recursive: true)) {
      if (entity is! File) continue;
      fileCount++;
      totalBytes += await entity.length();
    }

    return MediaCacheSnapshot(fileCount: fileCount, totalBytes: totalBytes);
  }

  /// Local cache path a remote [url] would occupy, whether or not the
  /// file is there yet. Downloaders use this to reuse an already-cached
  /// copy instead of fetching the same video twice.
  Future<String> cachedFilePath(String url) async {
    final uri = Uri.tryParse(url);
    final extension = uri == null ? '' : _extensionFor(uri.path);
    final fileName = '${sha1.convert(url.codeUnits)}$extension';
    final directory = await mediaCacheDirectory();
    return '${directory.path}/$fileName';
  }

  Future<String?> cacheRemoteMedia(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) return null;

    final extension = _extensionFor(uri.path);
    final fileName = '${sha1.convert(url.codeUnits)}$extension';
    final directory = await mediaCacheDirectory();
    final file = File('${directory.path}/$fileName');

    if (file.existsSync() && await file.length() > 0) {
      return file.path;
    }

    final request = await _client
        .getUrl(uri)
        .timeout(_downloadTimeout);
    final response = await request.close().timeout(_downloadTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      return null;
    }

    // Pipe into the file; on failure delete the partial file so a later
    // call retries instead of treating a truncated download as cached
    // (the old code left partial files behind and `pipe` errors could
    // leave the sink open).
    final sink = file.openWrite();
    try {
      await response.pipe(sink).timeout(_downloadTimeout);
    } catch (_) {
      await sink.close();
      if (file.existsSync()) await file.delete();
      return null;
    }
    return file.path;
  }

  Future<void> clear() async {
    final directory = await mediaCacheDirectory();
    if (directory.existsSync()) {
      await directory.delete(recursive: true);
    }
    await directory.create(recursive: true);
  }

  String _extensionFor(String path) {
    final lastSegment = path.split('/').last;
    final dotIndex = lastSegment.lastIndexOf('.');
    if (dotIndex == -1 || dotIndex == lastSegment.length - 1) {
      return '';
    }
    return lastSegment.substring(dotIndex).split('?').first;
  }
}

class MediaCacheSnapshot {
  const MediaCacheSnapshot({
    required this.fileCount,
    required this.totalBytes,
  });

  final int fileCount;
  final int totalBytes;

  double get totalMegabytes => totalBytes / (1024 * 1024);
}

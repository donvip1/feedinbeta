/// feedIn video watermark plan + FFmpeg command builder.
///
/// What this file is — and what it is not:
///
/// * It IS the complete, deterministic specification of the watermark every
///   downloaded video must carry (TikTok-style): one faint `feedIn` overlay
///   in a varied corner/side position, plus a bold `feedIn` end card.
/// * It IS a ready-to-run FFmpeg argv builder for that specification, so a
///   video engine can be plugged in later without re-deriving anything.
/// * It is NOT a video encoder. Pure Dart cannot re-encode an MP4, and this
///   branch deliberately does NOT bundle FFmpeg: the upstream
///   `ffmpeg_kit_flutter` is discontinued (6.0.3, Sept 2023; archived July
///   2026) and its maintained fork `ffmpeg_kit_flutter_new` needs Flutter
///   3.41+ for current releases while this app pins Flutter 3.35.7, ships
///   its current releases only as the Full-GPL variant (a licence change
///   for a closed app), needs Android API 24 (the app supports API 23),
///   and adds roughly 20-30 MB to the APK — and a native build cannot even
///   be verified in this sandbox (Gradle cannot run here). See
///   `FeedVideoDownloadService` for the honest consequence: until an engine
///   is plugged into its [FFmpegRunner] seam, downloads save the original
///   video bytes unchanged (no burned-in watermark, no end card in the
///   file), and the UI never claims otherwise.
///
/// The watermark must never alter the original uploaded video for other
/// viewers: burn-in, when it runs, always writes a NEW file from a local
/// copy. The server copy is never touched.
library;

/// Where the faint overlay sits on a downloaded video.
///
/// Never dead centre, never covering the main content: the four slots hug
/// the frame edges. The slot is picked per video (see [planForPost]) so
/// downloads do not all look stamped in the same place.
enum WatermarkPosition {
  /// Bottom-right corner (the TikTok default).
  bottomRight,

  /// Bottom-left corner.
  bottomLeft,

  /// Middle of the left edge.
  middleLeft,

  /// Middle of the right edge.
  middleRight,
}

/// The watermark plan for one download: where the overlay goes and how the
/// end card is built. Pure data — no I/O, no platform code — so it is unit
/// testable without a device.
class FeedVideoWatermarkPlan {
  const FeedVideoWatermarkPlan({
    required this.position,
    required this.overlayOpacity,
    required this.overlayWidthFraction,
    required this.endCardSeconds,
  });

  /// Deterministic plan for a post: the same post always gets the same
  /// slot (so a re-download looks identical), different posts vary.
  factory FeedVideoWatermarkPlan.planForPost(String postId) {
    // A tiny FNV-1a hash — stable across runs and platforms, no crypto
    // dependency needed for a cosmetic choice.
    var hash = 0x811c9dc5;
    for (final unit in postId.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    final position = WatermarkPosition.values[hash %
        WatermarkPosition.values.length];
    return FeedVideoWatermarkPlan(
      position: position,
      // Faint: clearly a brand mark, never shouting over the video.
      overlayOpacity: 0.55,
      // ~18% of the video width, like TikTok's mark.
      overlayWidthFraction: 0.18,
      // Short closing card: long enough to read, short enough not to annoy.
      endCardSeconds: 2,
    );
  }

  final WatermarkPosition position;

  /// Overlay opacity, 0-1. Faint by design.
  final double overlayOpacity;

  /// Overlay width as a fraction of the video width.
  final double overlayWidthFraction;

  /// Length of the bold `feedIn` end card, in whole seconds.
  final int endCardSeconds;

  /// FFmpeg `overlay` x/y expressions for this position.
  ///
  /// `W`/`H` are the main video size, `w`/`h` the scaled overlay size,
  /// `m` is the edge margin (4% of the video width). The overlay is
  /// scaled first (see [buildWatermarkCommand]) so `w`/`h` are known.
  ({String x, String y}) get overlayExpressions {
    const margin = '0.04*W';
    return switch (position) {
      WatermarkPosition.bottomRight => (x: 'W-w-$margin', y: 'H-h-$margin'),
      WatermarkPosition.bottomLeft => (x: margin, y: 'H-h-$margin'),
      WatermarkPosition.middleLeft => (x: margin, y: '(H-h)/2'),
      WatermarkPosition.middleRight => (x: 'W-w-$margin', y: '(H-h)/2'),
    };
  }
}

/// Builds the FFmpeg command that burns the watermark plan into a copy of
/// a video and appends the end card.
///
/// Layout of the filter graph (all in one pass, one re-encode):
/// 1. Scale the `feedIn` PNG overlay to 18% of the video width, apply the
///    faint opacity, and overlay it at the planned position for the whole
///    duration of the main video.
/// 2. Build a 2-second end card: a black frame with the same `feedIn`
///    artwork centred at 40% of the frame width — bold, unmissable, and
///    font-free (no font file is guaranteed on device).
/// 3. Concatenate main + end card and re-encode (H.264 + AAC, faststart
///    so the file plays while still downloading/streaming).
///
/// Arguments are returned as an argv list (no shell quoting needed).
/// `[inputPath]`, `[overlayPngPath]` and `[outputPath]` are local files.
/// The caller must delete the temp overlay/output on failure; the input
/// file is never modified in place.
List<String> buildWatermarkCommand({
  required String inputPath,
  required String overlayPngPath,
  required String outputPath,
  required FeedVideoWatermarkPlan plan,
}) {
  final overlay = plan.overlayExpressions;
  final filter = [
    // Scale the overlay to 18% of the MAIN video width (scale2ref reads
    // the main frame size as main_w/main_h) and make it faint.
    "[1:v][0:v]scale2ref=w='main_w*${plan.overlayWidthFraction}':h=-2[wm];",
    '[wm]format=rgba,colorchannelmixer=aa=${plan.overlayOpacity}[wmf];',
    // Main video + watermark for the whole duration.
    '[0:v][wmf]overlay=x=${overlay.x}:y=${overlay.y},'
        'fps=30,format=yuv420p[v0];',
    // End card: a black frame sized to the main video (scale2ref against
    // [0:v]), the same feedIn artwork centred at 40% of the frame width
    // — bold, unmissable, and font-free (no font file is guaranteed on
    // device) — trimmed to exactly [endCardSeconds].
    '[1:v]scale=w=iw*0.4:h=-2[logo];',
    'color=c=black:d=${plan.endCardSeconds},format=yuv420p[cardraw];',
    '[cardraw][0:v]scale2ref[card][vref];',
    '[card][logo]overlay=(W-w)/2:(H-h)/2,fps=30,format=yuv420p,'
        'trim=duration=${plan.endCardSeconds},setpts=PTS-STARTPTS[v1];',
    // Stitch main + end card; audio passes through the main part only
    // (the card is silent) — concat with one audio stream.
    '[v0][0:a][v1][anullsrc=r=48000:cl=stereo:d=${plan.endCardSeconds}]'
        'concat=n=2:v=1:a=1[v][a]',
  ].join('');
  return [
    '-y',
    '-i',
    inputPath,
    '-i',
    overlayPngPath,
    '-filter_complex',
    filter,
    '-map',
    '[v]',
    '-map',
    '[a]',
    '-c:v',
    'libx264',
    '-preset',
    'veryfast',
    '-crf',
    '23',
    '-c:a',
    'aac',
    '-movflags',
    '+faststart',
    outputPath,
  ];
}

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:native_cutout/native_cutout.dart';

import 'cutout_png.dart';

/// A background-removal backend.
///
/// The default implementation is [NativeCutoutEngine]. Tests can supply a
/// fake that writes a PNG and returns a [CutoutPng].
abstract class CutoutEngine {
  /// Whether this engine can work on the current platform at all.
  ///
  /// When `false`, the controller never calls [ensureModel] or [cutout] and
  /// every widget keeps showing its fallback.
  bool get supported;

  /// Makes sure the segmentation model is ready (e.g. downloads it on
  /// Android). Called at most once per controller. Returning `false` disables
  /// cutouts for the rest of the session.
  Future<bool> ensureModel();

  /// Removes the background of the local image at [sourcePath].
  ///
  /// Returns `null` on any failure (no subject found, unsupported OS, ...).
  /// The returned [CutoutPng.signature] is ignored; the controller computes
  /// it from the source file.
  Future<CutoutPng?> cutout(String sourcePath);
}

/// Default largest side (in pixels) an image is downscaled to before cutout.
///
/// Thumbnails rarely exceed ~250 logical px; at 3x that is ~750 physical px,
/// so 720 px keeps visible quality while making segmentation much faster.
const int kDefaultCutoutMaxSide = 720;

/// On-device background removal via the `native_cutout` plugin.
///
/// * iOS 17+: Vision `VNGenerateForegroundInstanceMaskRequest`
///   (real devices only; the simulator cannot run it).
/// * Android: ML Kit Subject Segmentation (minSdk 24; the model is
///   downloaded once by Google Play services).
/// * Everything else (web, desktop, iOS < 17): [supported] is `false`.
class NativeCutoutEngine implements CutoutEngine {
  /// Creates the native engine.
  ///
  /// Images larger than [maxSide] are downscaled before segmentation; pass
  /// `null` to process images at full resolution (slow and memory hungry for
  /// camera photos).
  const NativeCutoutEngine({
    this.maxSide = kDefaultCutoutMaxSide,
    this.cropToSubject = true,
  }) : assert(maxSide == null || maxSide > 0);

  /// Largest side of the image handed to the native segmenter, or `null`.
  final int? maxSide;

  /// Whether the output PNG is trimmed to the subject bounds.
  final bool cropToSubject;

  @override
  bool get supported {
    if (kIsWeb) return false;
    if (Platform.isAndroid) return true;
    if (Platform.isIOS) {
      final major = parseIosMajorVersion(Platform.operatingSystemVersion);
      // Unknown version: let the native side decide (it fails gracefully).
      return major == null || major >= 17;
    }
    return false;
  }

  /// Extracts the major version from `Platform.operatingSystemVersion` on iOS
  /// (e.g. `"Version 17.2 (Build 21C62)"` -> 17).
  @visibleForTesting
  static int? parseIosMajorVersion(String osVersion) {
    final m = RegExp(r'(\d+)(?:\.\d+)*').firstMatch(osVersion);
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  @override
  Future<bool> ensureModel() async {
    if (!Platform.isAndroid) return true; // Vision ships with iOS.
    if (await NativeCutout.isModelAvailable()) return true;
    return NativeCutout.downloadModel();
  }

  @override
  Future<CutoutPng?> cutout(String sourcePath) async {
    final side = maxSide;
    final small = side == null
        ? null
        : await downscaleImageFile(sourcePath, maxSide: side);
    try {
      final r = await NativeCutout.removeBackground(
        small ?? sourcePath,
        options: CutoutOptions(cropToSubject: cropToSubject),
      );
      if (r is! CutoutFileSuccess) return null;
      final b = r.subjectBounds;
      final aspect = (b != null && b.height > 0) ? b.width / b.height : null;
      return CutoutPng(r.path, aspect: aspect);
    } finally {
      if (small != null) {
        try {
          await File(small).delete();
        } catch (_) {}
      }
    }
  }
}

/// Downscales the image at [path] so that its largest side is [maxSide].
///
/// Decoding and encoding run in the engine through `ui.ImageDescriptor`, so
/// the UI thread is not blocked. EXIF orientation is applied by the decoder.
///
/// Returns the path of a temporary PNG (the caller deletes it), or `null`
/// when the image is already small enough or cannot be decoded — in both
/// cases the original file should be used.
Future<String?> downscaleImageFile(
  String path, {
  int maxSide = kDefaultCutoutMaxSide,
  Directory? tempDirectory,
}) async {
  ui.ImmutableBuffer? buf;
  ui.ImageDescriptor? desc;
  ui.Codec? codec;
  ui.Image? img;
  try {
    buf = await ui.ImmutableBuffer.fromFilePath(path);
    desc = await ui.ImageDescriptor.encoded(buf);
    final w = desc.width, h = desc.height;
    final side = math.max(w, h);
    if (side <= maxSide) return null;
    final k = maxSide / side;
    codec = await desc.instantiateCodec(
      targetWidth: math.max(1, (w * k).round()),
      targetHeight: math.max(1, (h * k).round()),
    );
    img = (await codec.getNextFrame()).image;
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    if (png == null) return null;
    final dir = tempDirectory ?? Directory.systemTemp;
    final out = File(
      '${dir.path}/subject_cutout_src_'
      '${DateTime.now().microsecondsSinceEpoch}.png',
    );
    await out.writeAsBytes(png.buffer.asUint8List());
    return out.path;
  } catch (_) {
    return null;
  } finally {
    img?.dispose();
    codec?.dispose();
    desc?.dispose();
    buf?.dispose();
  }
}

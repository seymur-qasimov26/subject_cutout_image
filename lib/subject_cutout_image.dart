/// On-device background removal for network images in Flutter.
///
/// Wraps the `native_cutout` plugin (iOS 17+ Vision, Android ML Kit Subject
/// Segmentation) with caching, a bounded work queue, source revalidation and
/// a drop-in [SubjectCutoutImage] widget that falls back gracefully.
library;

export 'src/controller.dart'
    show CutoutStatEntry, CutoutStats, SubjectCutoutController, fileSignature;
export 'src/cutout_png.dart';
export 'src/engine.dart'
    show
        CutoutEngine,
        NativeCutoutEngine,
        downscaleImageFile,
        kDefaultCutoutMaxSide;
export 'src/source_resolver.dart';
export 'src/store.dart';
export 'src/widget.dart';

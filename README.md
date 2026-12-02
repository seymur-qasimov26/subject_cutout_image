# subject_cutout_image

On-device background removal for **network images** in Flutter, with the
plumbing you need for real lists: caching, a bounded work queue, source
revalidation and a widget that never breaks your layout.

It builds on [`native_cutout`](https://pub.dev/packages/native_cutout):

* **iOS 17+** — Apple Vision `VNGenerateForegroundInstanceMaskRequest`
* **Android** — Google ML Kit Subject Segmentation

Nothing is uploaded: images are processed on the device. (On Android the
segmentation model is downloaded once by Google Play services.)

## Features

* `SubjectCutoutImage` widget: fixed-size box, shows your `fallback` until the
  cutout is ready, cross-fades to it (instant when the OS asks to disable
  animations), draws the subject contain-fit with an optional soft contact
  shadow, and falls back if the PNG cannot be decoded.
* Each URL is processed **once**. Results are cached in memory and in a
  pluggable `CutoutStore` (default: a small JSON index file). An entry is only
  used while its PNG still exists.
* Failed URLs are **not retried** for the rest of the session.
* At most `maxParallel` cutouts run at once (default 2); concurrent requests
  for the same URL share one job.
* Large images are **downscaled** (default max side 720 px) through
  `ui.ImageDescriptor` before segmentation — off the UI thread — and the
  temporary file is deleted afterwards.
* **Revalidation**: if the image behind a URL changes (different file size /
  modification time in the image cache), the old cutout is dropped and a new
  one is made.
* `prefetch(urls)` warms up a list in the background; a newer call cancels the
  rest of the previous one.
* Pluggable `CutoutEngine` and `CutoutSourceResolver` for tests.
* `stats.summary()` with per-job timings for tuning.

## Platform support

| Platform | Result |
| --- | --- |
| iOS 17+ (real device) | Cutout |
| iOS < 17, iOS Simulator | Fallback widget |
| Android API 24+ with Google Play services | Cutout |
| Web, macOS, Windows, Linux | Fallback widget |

The widget is safe to use everywhere: when background removal is not
available it simply keeps showing `fallback`.

## Installation

```yaml
dependencies:
  subject_cutout_image: ^0.1.0
```

### iOS

No extra setup. The plugin compiles for iOS 13+, so your deployment target is
not raised; the Vision request itself needs **iOS 17** at runtime (older
versions and the Simulator get the fallback). Run `pod install` as usual.

### Android

ML Kit Subject Segmentation requires **API level 24**. In
`android/app/build.gradle(.kts)`:

```kotlin
defaultConfig {
    minSdk = 24
}
```

The model is **not** bundled in your APK; Google Play services downloads it
on first use. The controller calls `NativeCutout.downloadModel()` once per
session before the first cutout. Until the model is available (offline first
launch, no Play services), images show the fallback.

## Usage

### Single image

```dart
SubjectCutoutImage(
  url: product.imageUrl,
  width: 160,
  height: 120,
  fallback: ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: CachedNetworkImage(imageUrl: product.imageUrl, fit: BoxFit.cover),
  ),
)
```

`SubjectCutoutImage.square(size: ...)` is a shortcut for square boxes.

### Lists: prefetch

```dart
@override
void initState() {
  super.initState();
  SubjectCutoutController.instance.prefetch(items.map((e) => e.imageUrl));
}
```

Prefetch keeps at most `maxParallel` jobs queued, so an image that becomes
visible waits for at most one "wave" of background work.

### Warm start

Load the persisted index before the first frame so that images processed in
a previous session show their cutout immediately:

```dart
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SubjectCutoutController.instance.init();
  runApp(const MyApp());
}
```

### Configuration

```dart
SubjectCutoutController.instance = SubjectCutoutController(
  engine: const NativeCutoutEngine(maxSide: 1024),
  maxParallel: 1,
  maxPersisted: 500,
  store: JsonFileCutoutStore.applicationSupport(),
  sourceResolver: cacheManagerSourceResolver(myCacheManager),
);
```

Visual knobs on the widget:

| Parameter | Default | Meaning |
| --- | --- | --- |
| `subjectScale` | `0.92` | Fraction of the box the subject may occupy |
| `shadow` | `CutoutShadow()` | Contact shadow (`null` = none; `opacity`, `color`, size factors) |
| `transitionDuration` | `260 ms` | Fallback -> cutout cross-fade |
| `minAspect` / `maxAspect` | `0.4` / `2.5` | Clamp for the subject's aspect ratio |
| `filterQuality` | `medium` | Filter quality of the cutout image |

### Custom store

The default `JsonFileCutoutStore` keeps a tiny JSON index in the application
support directory (no database dependency). Provide your own to use
Hive, SharedPreferences, SQLite, ...:

```dart
class PrefsCutoutStore implements CutoutStore {
  PrefsCutoutStore(this.prefs);
  final SharedPreferences prefs;

  @override
  Future<Map<String, CutoutPng>> load() async {
    final raw = prefs.getString('cutouts');
    if (raw == null) return {};
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return {
      for (final e in map.entries)
        if (CutoutPng.fromJson(e.value) case final png?) e.key: png,
    };
  }

  @override
  Future<void> save(Map<String, CutoutPng> entries) => prefs.setString(
        'cutouts',
        jsonEncode({for (final e in entries.entries) e.key: e.value.toJson()}),
      );
}
```

Use `MemoryCutoutStore()` to persist nothing.

## Testing

Pass a fake engine and resolver; no platform channels are touched:

```dart
class FakeEngine implements CutoutEngine {
  FakeEngine(this.dir);
  final Directory dir;
  int calls = 0;

  @override
  bool get supported => true;

  @override
  Future<bool> ensureModel() async => true;

  @override
  Future<CutoutPng?> cutout(String sourcePath) async {
    final f = File('${dir.path}/cut_${++calls}.png')..writeAsBytesSync(pngBytes);
    return CutoutPng(f.path, aspect: 1.5);
  }
}

final controller = SubjectCutoutController(
  engine: FakeEngine(tempDir),
  sourceResolver: (url) async => sourceFile.path,
  store: MemoryCutoutStore(),
);
```

In widget tests, real file IO only progresses inside `tester.runAsync`, so
alternate `runAsync` and `pump` until the cutout appears. See this package's
`test/` folder for complete examples.

## Limitations

* Works only for images with a clear foreground subject; results depend on
  the platform segmenter.
* iOS needs a real device on iOS 17+; Android needs Google Play services and
  a one-time model download (the first cutout fails while offline).
* Output PNGs are written by `native_cutout` to the app **cache** directory,
  which the OS may purge; purged entries are simply re-processed.
* Revalidation relies on the source resolver returning a refreshed file when
  the remote image changes (the default `flutter_cache_manager` resolver does,
  according to the server's cache headers). It runs at most once per URL per
  session.
* Failed URLs are retried only in a new session (or after `clearMemory()`).

## License

MIT


## Author

Created with ❤️ by [Seymur Qasimov](https://github.com/seymur-qasimov26)

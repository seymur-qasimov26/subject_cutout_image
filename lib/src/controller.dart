import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'cutout_png.dart';
import 'engine.dart';
import 'source_resolver.dart';
import 'store.dart';

/// Timing of a single cutout job, for debugging and tuning.
@immutable
class CutoutStatEntry {
  /// Creates a stat entry.
  const CutoutStatEntry({
    required this.url,
    required this.sourceMs,
    required this.cutoutMs,
    required this.totalMs,
    required this.ok,
  });

  /// The image URL.
  final String url;

  /// Time spent resolving/downloading the source file.
  final int sourceMs;

  /// Time spent in [CutoutEngine.cutout] (includes downscaling).
  final int cutoutMs;

  /// Total job time, excluding time spent waiting for a free slot.
  final int totalMs;

  /// Whether the job produced a cutout.
  final bool ok;
}

/// Rolling statistics of cutout jobs run by a [SubjectCutoutController].
class CutoutStats {
  CutoutStats._(this.capacity);

  /// Maximum number of entries kept (oldest are dropped).
  final int capacity;

  final List<CutoutStatEntry> _entries = [];

  /// Recorded jobs, oldest first.
  List<CutoutStatEntry> get entries => List.unmodifiable(_entries);

  void _add(CutoutStatEntry e) {
    _entries.add(e);
    if (_entries.length > capacity) _entries.removeAt(0);
  }

  /// Clears all recorded entries.
  void clear() => _entries.clear();

  /// One-line human readable summary (count, success, averages, slowest).
  String summary() {
    if (_entries.isEmpty) return 'Cutouts: none processed yet';
    final ok = _entries.where((e) => e.ok).length;
    int avg(Iterable<int> xs) =>
        xs.isEmpty ? 0 : xs.reduce((a, b) => a + b) ~/ xs.length;
    final slowest = _entries.reduce((a, b) => a.totalMs >= b.totalMs ? a : b);
    return 'Cutouts: ${_entries.length} processed, $ok ok · '
        'avg ${avg(_entries.map((e) => e.totalMs))} ms '
        '(source ${avg(_entries.map((e) => e.sourceMs))}, '
        'cutout ${avg(_entries.map((e) => e.cutoutMs))}) · '
        'slowest ${slowest.totalMs} ms · '
        'total ${_entries.fold<int>(0, (a, e) => a + e.totalMs)} ms';
  }
}

/// Computes a cheap signature of a local file (size + modification time)
/// without reading it. Returns `null` if the file cannot be stat'ed.
Future<String?> fileSignature(String path) async {
  try {
    final st = await File(path).stat();
    if (st.type == FileSystemEntityType.notFound) return null;
    return '${st.size}:${st.modified.millisecondsSinceEpoch}';
  } catch (_) {
    return null;
  }
}

/// Orchestrates background removal for network images.
///
/// * Each URL is processed at most once; results are cached in memory and in
///   a [CutoutStore] (an entry is only valid while its PNG file exists).
/// * Failed URLs are not retried for the lifetime of the controller.
/// * At most [maxParallel] cutouts run at the same time; concurrent requests
///   for the same URL share one job.
/// * [revalidate] re-cuts an image when the source file behind its URL has
///   changed; [changes] notifies listeners (widgets) when that happens.
/// * [prefetch] warms up a list of URLs in the background.
///
/// Use [SubjectCutoutController.instance] for a shared, app-wide controller or
/// create your own (e.g. with fakes in tests).
class SubjectCutoutController {
  /// Creates a controller.
  ///
  /// Defaults: [NativeCutoutEngine], [cacheManagerSourceResolver] and
  /// [JsonFileCutoutStore.applicationSupport].
  SubjectCutoutController({
    CutoutEngine? engine,
    CutoutSourceResolver? sourceResolver,
    CutoutStore? store,
    int maxParallel = 2,
    this.maxPersisted = 300,
    this.debugLogging = false,
    int statsCapacity = 500,
  }) : assert(maxParallel > 0),
       assert(maxPersisted >= 0),
       engine = engine ?? const NativeCutoutEngine(),
       sourceResolver = sourceResolver ?? cacheManagerSourceResolver(),
       store = store ?? JsonFileCutoutStore.applicationSupport(),
       _maxParallel = maxParallel,
       stats = CutoutStats._(statsCapacity);

  static SubjectCutoutController? _instance;

  /// The shared default controller, created lazily with default settings.
  ///
  /// Assign a custom controller early (e.g. in `main`) to change the
  /// defaults used by every `SubjectCutoutImage` without a `controller`.
  static SubjectCutoutController get instance =>
      _instance ??= SubjectCutoutController();

  static set instance(SubjectCutoutController value) => _instance = value;

  /// The background-removal backend.
  final CutoutEngine engine;

  /// Resolves URLs to local source files.
  final CutoutSourceResolver sourceResolver;

  /// Persistent index of finished cutouts.
  final CutoutStore store;

  /// Maximum number of entries written to [store] (oldest are evicted).
  final int maxPersisted;

  /// Prints [CutoutStats.summary] after each [prefetch] in debug builds.
  final bool debugLogging;

  /// Timing statistics of processed jobs.
  final CutoutStats stats;

  int _maxParallel;

  /// Maximum number of cutouts running at the same time (>= 1).
  int get maxParallel => _maxParallel;
  set maxParallel(int value) {
    assert(value > 0);
    _maxParallel = math.max(1, value);
    // Hand freed capacity to waiting jobs.
    while (_waiters.isNotEmpty && _running < _maxParallel) {
      _running++;
      _waiters.removeAt(0).complete();
    }
  }

  final Map<String, CutoutPng> _done = {};
  final Map<String, CutoutPng> _persisted = {};
  final Set<String> _failed = {};
  final Map<String, Future<CutoutPng?>> _inflight = {};
  final Set<String> _checked = {};
  final ValueNotifier<int> _changes = ValueNotifier(0);
  Future<bool>? _model;
  Future<void>? _loaded;
  Future<void> _saving = Future.value();
  int _running = 0;
  final List<Completer<void>> _waiters = [];
  int _prefetchGeneration = 0;
  bool _disposed = false;

  /// Increments whenever an existing cutout is replaced or dropped (e.g. the
  /// source image changed). Widgets listen to it to refresh.
  ValueListenable<int> get changes => _changes;

  /// Loads the persisted index. Optional: call it at startup (and await it)
  /// so that already-processed images show their cutout on the very first
  /// frame after an app restart. Otherwise it is loaded on first use.
  Future<void> init() => _loaded ??= _load();

  Future<void> _load() async {
    try {
      final entries = await store.load();
      for (final e in entries.entries) {
        _persisted.putIfAbsent(e.key, () => e.value);
      }
    } catch (_) {}
  }

  /// Whether [url] failed in this session (it will not be retried).
  bool isFailed(String url) => _failed.contains(url);

  /// The finished cutout for [url], synchronously, or `null`.
  ///
  /// Checks memory first, then the loaded persistent index (an entry is only
  /// returned while its PNG file exists).
  CutoutPng? cachedFor(String url) {
    final hit = _done[url];
    if (hit != null) return hit;
    if (_failed.contains(url)) return null;
    final p = _persisted[url];
    if (p == null) return null;
    try {
      if (!File(p.path).existsSync()) return null;
    } catch (_) {
      return null;
    }
    return _done[url] = p;
  }

  /// Marks [url] as failed (e.g. its PNG could not be decoded) and forgets
  /// its cutout, so it falls back for the rest of the session.
  void markFailed(String url) {
    _done.remove(url);
    _failed.add(url);
    if (_persisted.remove(url) != null) _scheduleSave();
  }

  /// Returns the cutout for [url], processing it if needed.
  ///
  /// Never throws; resolves to `null` on any failure, on unsupported
  /// platforms, and for URLs that already failed in this session.
  Future<CutoutPng?> ensure(String url) {
    if (url.isEmpty || _disposed) return Future.value(null);
    final hit = cachedFor(url);
    if (hit != null) return Future.value(hit);
    if (_failed.contains(url)) return Future.value(null);
    if (!engine.supported) {
      _failed.add(url);
      return Future.value(null);
    }
    return _inflight[url] ??= _run(url).whenComplete(() {
      // Keep the block body: with `=>` the callback would return the
      // value of `remove` (this very Future), and `whenComplete` would wait
      // on its own future forever (deadlock).
      _inflight.remove(url);
    });
  }

  /// Processes [urls] in the background, in the given order, with at most
  /// [maxParallel] jobs in flight. On-screen requests via [ensure] therefore
  /// wait for at most one "wave" of prefetch jobs.
  ///
  /// Already-processed URLs are only [revalidate]d. A new call (or
  /// [cancelPrefetch]) cancels the remaining URLs of the previous call;
  /// jobs already running are allowed to finish.
  Future<void> prefetch(Iterable<String> urls) async {
    if (_disposed || !engine.supported) return;
    final gen = ++_prefetchGeneration;
    final list = urls.where((u) => u.isNotEmpty).toSet().toList();
    await init();
    var next = 0;
    final sw = Stopwatch()..start();
    final before = stats._entries.length;
    Future<void> worker() async {
      while (gen == _prefetchGeneration && next < list.length) {
        final u = list[next++];
        if (_failed.contains(u)) continue;
        if (cachedFor(u) != null) {
          await revalidate(u);
          continue;
        }
        await ensure(u);
      }
    }

    await Future.wait([for (var i = 0; i < _maxParallel; i++) worker()]);
    if (debugLogging && kDebugMode && stats._entries.length > before) {
      debugPrint(
        '[subject_cutout_image] prefetch ${sw.elapsedMilliseconds} ms · '
        '${stats.summary()}',
      );
    }
  }

  /// Stops the current [prefetch] after its running jobs.
  void cancelPrefetch() => _prefetchGeneration++;

  /// Checks (once per session per URL) whether the source image behind
  /// [url] changed since its cutout was made, and if so drops the old cutout
  /// and makes a new one. Listeners of [changes] are notified.
  Future<void> revalidate(String url) async {
    if (url.isEmpty || _disposed) return;
    await init();
    if (!_checked.add(url)) return;
    final hit = cachedFor(url);
    if (hit == null) return;
    try {
      final src = await sourceResolver(url);
      if (src == null) return;
      final sig = await fileSignature(src);
      if (sig == null) return;
      if (hit.signature == null) {
        // Entry without a signature: adopt the current one, keep the cutout.
        final upd = hit.copyWith(signature: sig);
        _done[url] = upd;
        _persist(url, upd);
        return;
      }
      if (hit.signature == sig) return;
      _drop(url, hit);
      _notify();
      await ensure(url);
      _notify();
    } catch (_) {
      // Could not check; keep the current cutout and try again later.
      _checked.remove(url);
    }
  }

  /// Forgets everything kept in memory for this session (cutouts, failures,
  /// revalidation marks). The persistent index and PNG files are kept.
  void clearMemory() {
    _done.clear();
    _failed.clear();
    _checked.clear();
    _model = null;
  }

  /// Releases resources. The controller must not be used afterwards.
  void dispose() {
    _disposed = true;
    cancelPrefetch();
    _changes.dispose();
  }

  void _notify() {
    if (!_disposed) _changes.value++;
  }

  void _drop(String url, CutoutPng old) {
    _done.remove(url);
    _failed.remove(url);
    if (_persisted.remove(url) != null) _scheduleSave();
    try {
      final f = File(old.path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  Future<void> _acquire() async {
    if (_running < _maxParallel) {
      _running++;
      return;
    }
    final c = Completer<void>();
    _waiters.add(c);
    await c.future; // The slot is handed over; _running is unchanged.
  }

  void _release() {
    if (_waiters.isNotEmpty && _running <= _maxParallel) {
      _waiters.removeAt(0).complete();
    } else {
      _running--;
    }
  }

  Future<CutoutPng?> _run(String url) async {
    try {
      await init();
      final persisted = cachedFor(url);
      if (persisted != null) return persisted;
      final ready = await (_model ??= engine.ensureModel().catchError(
        (Object _) => false,
      ));
      if (!ready) return _fail(url);
      await _acquire();
      final total = Stopwatch()..start();
      var srcMs = 0;
      var cutMs = 0;
      var ok = false;
      try {
        final src = await sourceResolver(url);
        srcMs = total.elapsedMilliseconds;
        if (src == null || !await File(src).exists()) return _fail(url);
        final sig = await fileSignature(src);
        final t0 = total.elapsedMilliseconds;
        final raw = await engine.cutout(src);
        cutMs = total.elapsedMilliseconds - t0;
        if (raw == null || !await File(raw.path).exists()) return _fail(url);
        final out = CutoutPng(raw.path, aspect: raw.aspect, signature: sig);
        _done[url] = out;
        _checked.add(url); // Fresh result; no need to revalidate this session.
        _persist(url, out);
        ok = true;
        return out;
      } finally {
        stats._add(
          CutoutStatEntry(
            url: url,
            sourceMs: srcMs,
            cutoutMs: cutMs,
            totalMs: total.elapsedMilliseconds,
            ok: ok,
          ),
        );
        _release();
      }
    } catch (_) {
      return _fail(url);
    }
  }

  CutoutPng? _fail(String url) {
    _failed.add(url);
    return null;
  }

  void _persist(String url, CutoutPng out) {
    _persisted
      ..remove(url)
      ..[url] = out;
    while (_persisted.length > maxPersisted) {
      _persisted.remove(_persisted.keys.first);
    }
    _scheduleSave();
  }

  void _scheduleSave() {
    final snapshot = Map.of(_persisted);
    _saving = _saving.then((_) => store.save(snapshot)).catchError((_) {});
  }

  /// Completes when all pending writes to [store] have finished.
  @visibleForTesting
  Future<void> flushStore() => _saving;
}

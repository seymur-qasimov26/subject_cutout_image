import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:subject_cutout_image/subject_cutout_image.dart';

import 'support/fakes.dart';

void main() {
  late Directory dir;
  late File src;
  late FakeEngine engine;
  late FakeResolver resolver;
  late MemoryCutoutStore store;
  late SubjectCutoutController c;

  SubjectCutoutController make({int maxParallel = 2, CutoutStore? s}) =>
      SubjectCutoutController(
        engine: engine,
        sourceResolver: resolver.call,
        store: s ?? store,
        maxParallel: maxParallel,
      );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('subject_cutout_test');
    src = File('${dir.path}/src.jpg')..writeAsBytesSync(kTinyPng);
    engine = FakeEngine(dir);
    resolver = FakeResolver(src);
    store = MemoryCutoutStore();
    c = make();
  });

  tearDown(() {
    c.dispose();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('ensure', () {
    test('processes a URL once and serves later calls from cache', () async {
      final r = await c.ensure('u1');
      expect(r, isNotNull);
      expect(r!.aspect, 1.5);
      expect(r.signature, isNotNull);
      expect(await c.ensure('u1'), same(r));
      expect(c.cachedFor('u1'), same(r));
      expect(engine.calls, 1);
    });

    test('de-duplicates concurrent requests for the same URL', () async {
      final a = c.ensure('u1');
      final b = c.ensure('u1');
      expect(identical(a, b), isTrue);
      final ra = await a, rb = await b;
      expect(identical(ra, rb), isTrue);
      expect(engine.calls, 1);
    });

    test('failure resolves to null and is not retried', () async {
      engine.ok = false;
      expect(await c.ensure('u2'), isNull);
      expect(c.isFailed('u2'), isTrue);
      engine.ok = true;
      expect(await c.ensure('u2'), isNull);
      expect(engine.calls, 1);
    });

    test('unsupported engine: never called, URL marked failed', () async {
      final e = FakeEngine(dir, isSupported: false);
      final u = SubjectCutoutController(
        engine: e,
        sourceResolver: resolver.call,
        store: store,
      );
      expect(await u.ensure('u3'), isNull);
      expect(u.isFailed('u3'), isTrue);
      expect(e.calls, 0);
      expect(e.modelCalls, 0);
      u.dispose();
    });

    test('model unavailable: falls back, model checked only once', () async {
      engine.model = false;
      expect(await c.ensure('m1'), isNull);
      expect(await c.ensure('m2'), isNull);
      expect(engine.modelCalls, 1);
      expect(engine.calls, 0);
    });

    test('missing source file fails without calling the engine', () async {
      resolver.file = File('${dir.path}/missing.jpg');
      expect(await c.ensure('u4'), isNull);
      expect(engine.calls, 0);
    });

    test('resolver exceptions do not leak', () async {
      resolver.error = StateError('offline');
      expect(await c.ensure('u5'), isNull);
      expect(c.isFailed('u5'), isTrue);
    });

    test('empty URL resolves to null', () async {
      expect(await c.ensure(''), isNull);
      expect(engine.calls, 0);
    });
  });

  group('parallel limit', () {
    test('at most maxParallel cutouts run at the same time', () async {
      engine.hold = Completer<void>();
      final fs = [for (var i = 0; i < 5; i++) c.ensure('q$i')];
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(engine.running, 2);
      engine.hold!.complete();
      final rs = await Future.wait(fs);
      expect(rs.every((r) => r != null), isTrue);
      expect(engine.maxRunning, 2);
      expect(engine.calls, 5);
      expect(c.stats.entries.where((e) => e.ok), hasLength(5));
      expect(c.stats.summary(), contains('5 processed, 5 ok'));
    });

    test('maxParallel = 1 runs jobs sequentially', () async {
      c.dispose();
      c = make(maxParallel: 1);
      engine.hold = Completer<void>();
      final fs = [for (var i = 0; i < 3; i++) c.ensure('s$i')];
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(engine.running, 1);
      engine.hold!.complete();
      await Future.wait(fs);
      expect(engine.maxRunning, 1);
    });
  });

  group('persistence', () {
    test('results survive a restart while the PNG file exists', () async {
      final r = await c.ensure('p1');
      await c.flushStore();
      expect(store.entries.keys, ['p1']);

      final c2 = make();
      await c2.init();
      expect(c2.cachedFor('p1')?.path, r!.path);
      expect(c2.cachedFor('p1')?.aspect, 1.5);
      expect(await c2.ensure('p1'), isNotNull);
      expect(engine.calls, 1, reason: 'served from the store');
      c2.dispose();

      File(r.path).deleteSync();
      final c3 = make();
      await c3.init();
      expect(c3.cachedFor('p1'), isNull, reason: 'file gone -> invalid');
      c3.dispose();
    });

    test('JsonFileCutoutStore round-trips and evicts oldest', () async {
      final json = JsonFileCutoutStore(File('${dir.path}/idx/index.json'));
      c.dispose();
      c = SubjectCutoutController(
        engine: engine,
        sourceResolver: resolver.call,
        store: json,
        maxPersisted: 2,
      );
      for (final u in ['a', 'b', 'c']) {
        await c.ensure(u);
      }
      await c.flushStore();
      final loaded = await json.load();
      expect(loaded.keys, ['b', 'c']);
      expect(loaded['c']!.aspect, 1.5);
      expect(loaded['c']!.signature, isNotNull);
    });

    test('JsonFileCutoutStore tolerates corrupt files', () async {
      final f = File('${dir.path}/bad.json')..writeAsStringSync('{oops');
      expect(await JsonFileCutoutStore(f).load(), isEmpty);
    });
  });

  group('revalidate', () {
    test('unchanged source: no re-cut', () async {
      await c.ensure('r1');
      c.clearMemory();
      await c.revalidate('r1');
      expect(engine.calls, 1);
    });

    test('changed source: old cutout dropped, new one made, '
        'listeners notified', () async {
      final first = (await c.ensure('r2'))!;
      await c.flushStore();
      // New session; the server replaced the image at the same URL.
      final c2 = make();
      await c2.init();
      src.writeAsBytesSync([...kTinyPng, 1, 2, 3, 4]);
      var notified = 0;
      c2.changes.addListener(() => notified++);
      await c2.revalidate('r2');
      expect(engine.calls, 2);
      expect(notified, 2);
      final now = c2.cachedFor('r2');
      expect(now, isNotNull);
      expect(now!.path, isNot(first.path));
      expect(now.signature, isNot(first.signature));
      expect(File(first.path).existsSync(), isFalse, reason: 'old PNG gone');
      c2.dispose();
    });

    test('runs at most once per URL per session', () async {
      await c.ensure('r3');
      await c.flushStore();
      final c2 = make();
      await c2.init();
      final before = resolver.calls;
      await c2.revalidate('r3');
      await c2.revalidate('r3');
      expect(resolver.calls, before + 1);
      c2.dispose();
    });

    test('entries without signature adopt the current one', () async {
      final png = File('${dir.path}/legacy.png')..writeAsBytesSync(kTinyPng);
      await store.save({'l1': CutoutPng(png.path, aspect: 1)});
      final c2 = make();
      await c2.init();
      await c2.revalidate('l1');
      expect(c2.cachedFor('l1')!.signature, isNotNull);
      expect(engine.calls, 0);
      c2.dispose();
    });
  });

  group('prefetch', () {
    test('processes all unique URLs; cached ones are not re-cut', () async {
      await c.prefetch(['p1', 'p2', 'p1', '']);
      expect(c.cachedFor('p1'), isNotNull);
      expect(c.cachedFor('p2'), isNotNull);
      expect(engine.calls, 2);
      await c.prefetch(['p1', 'p2']);
      expect(engine.calls, 2);
    });

    test(
      'a newer call cancels the remaining URLs of the previous one',
      () async {
        engine.hold = Completer<void>();
        final first = c.prefetch(['a', 'b', 'c', 'd', 'e']);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final second = c.prefetch(<String>[]);
        engine.hold!.complete();
        await Future.wait([first, second]);
        expect(engine.calls, 2, reason: 'only the 2 running jobs finished');
        expect(c.cachedFor('c'), isNull);
      },
    );

    test('cancelPrefetch stops after running jobs', () async {
      engine.hold = Completer<void>();
      final f = c.prefetch(['a', 'b', 'c', 'd']);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      c.cancelPrefetch();
      engine.hold!.complete();
      await f;
      expect(engine.calls, 2);
    });

    test('on-screen request waits for at most one prefetch wave', () async {
      engine.hold = Completer<void>();
      unawaited(c.prefetch(['a', 'b', 'c', 'd', 'e', 'f']));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final mine = c.ensure('visible');
      engine.hold!.complete();
      engine.hold = null;
      expect(await mine, isNotNull);
      // a, b (running) + visible + at most the next 2 prefetch jobs.
      expect(engine.calls, lessThanOrEqualTo(5));
    });

    test('unsupported engine: prefetch is a no-op', () async {
      final e = FakeEngine(dir, isSupported: false);
      final u = SubjectCutoutController(
        engine: e,
        sourceResolver: resolver.call,
        store: store,
      );
      await u.prefetch(['a', 'b']);
      expect(e.calls, 0);
      expect(resolver.calls, 0);
      u.dispose();
    });
  });

  test('markFailed drops the cutout and blocks retries', () async {
    await c.ensure('x');
    await c.flushStore();
    c.markFailed('x');
    await c.flushStore();
    expect(c.cachedFor('x'), isNull);
    expect(await c.ensure('x'), isNull);
    expect(store.entries, isEmpty);
    expect(engine.calls, 1);
  });

  group('NativeCutoutEngine', () {
    test('is unsupported on the test host (not iOS/Android)', () {
      expect(const NativeCutoutEngine().supported, isFalse);
    });

    test('parses iOS versions', () {
      expect(
        NativeCutoutEngine.parseIosMajorVersion('Version 17.2 (Build 21C62)'),
        17,
      );
      expect(NativeCutoutEngine.parseIosMajorVersion('16.7.2'), 16);
      expect(NativeCutoutEngine.parseIosMajorVersion('unknown'), isNull);
    });
  });
}

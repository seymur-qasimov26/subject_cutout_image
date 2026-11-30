import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subject_cutout_image/subject_cutout_image.dart';

import 'support/fakes.dart';

const _fallbackKey = ValueKey('fallback');

void main() {
  late Directory dir;
  late FakeEngine engine;
  late SubjectCutoutController controller;

  SubjectCutoutController make(FakeEngine e) => SubjectCutoutController(
    engine: e,
    sourceResolver: FakeResolver(
      File('${dir.path}/src.jpg')..writeAsBytesSync(kTinyPng),
    ).call,
    store: MemoryCutoutStore(),
  );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('subject_cutout_widget');
    engine = FakeEngine(dir);
    controller = make(engine);
  });

  tearDown(() {
    controller.dispose();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Widget host(
    String url, {
    SubjectCutoutController? c,
    bool disableAnimations = false,
    CutoutShadow? shadow = const CutoutShadow(),
  }) => MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SubjectCutoutImage(
          url: url,
          width: 120,
          height: 100,
          controller: c ?? controller,
          shadow: shadow,
          fallback: const SizedBox.expand(key: _fallbackKey),
        ),
      ),
    ),
  );

  // Real file IO only advances in the fake-async zone when runAsync and
  // pump are interleaved.
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 10; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump();
    }
    await t.pump(const Duration(milliseconds: 400));
  }

  final cutoutImage = find.byWidgetPredicate(
    (w) => w is Image && w.image is ResizeImage,
  );

  testWidgets('shows fallback, then cross-fades to the cutout', (t) async {
    await t.pumpWidget(host('w1'));
    expect(find.byKey(_fallbackKey), findsOneWidget);
    expect(cutoutImage, findsNothing);
    await settle(t);
    expect(cutoutImage, findsOneWidget);
    expect(find.byKey(_fallbackKey), findsNothing);
    expect(t.getSize(find.byType(SubjectCutoutImage)), const Size(120, 100));
    // Aspect 1.5 contain-fit into 110.4 x 92 -> width-bound.
    final size = t.getSize(cutoutImage);
    expect(size.width, closeTo(120 * 0.92, 0.01));
    expect(size.height, closeTo(120 * 0.92 / 1.5, 0.01));
    expect(find.byType(DecoratedBox), findsOneWidget, reason: 'shadow');
    expect(t.takeException(), isNull);
    expect(engine.calls, 1);
  });

  testWidgets('shadow can be disabled', (t) async {
    await t.pumpWidget(host('w1', shadow: null));
    await settle(t);
    expect(cutoutImage, findsOneWidget);
    expect(find.byType(DecoratedBox), findsNothing);
  });

  testWidgets('cached result is shown on the first frame', (t) async {
    await t.runAsync(() => controller.ensure('w2'));
    await t.pumpWidget(host('w2'));
    expect(find.byKey(_fallbackKey), findsNothing);
    expect(cutoutImage, findsOneWidget);
    expect(engine.calls, 1);
  });

  testWidgets('engine failure keeps the fallback', (t) async {
    engine.ok = false;
    await t.pumpWidget(host('w3'));
    await settle(t);
    expect(find.byKey(_fallbackKey), findsOneWidget);
    expect(cutoutImage, findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('undecodable PNG -> marked failed -> fallback', (t) async {
    engine.corrupt = true;
    await t.pumpWidget(host('w4'));
    await settle(t);
    // Give the image codec time to report the error.
    for (var i = 0; i < 5; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await t.pump(const Duration(milliseconds: 300));
    }
    expect(find.byKey(_fallbackKey), findsOneWidget);
    expect(controller.isFailed('w4'), isTrue);
    expect(controller.cachedFor('w4'), isNull);
    expect(t.takeException(), isNull);
  });

  testWidgets('unsupported platform: fallback, engine never called', (t) async {
    final e = FakeEngine(dir, isSupported: false);
    final c = make(e);
    await t.pumpWidget(host('w5', c: c));
    await settle(t);
    expect(find.byKey(_fallbackKey), findsOneWidget);
    expect(e.calls, 0);
    c.dispose();
  });

  testWidgets('real NativeCutoutEngine on the test host -> fallback', (
    t,
  ) async {
    final c = SubjectCutoutController(
      sourceResolver: (_) async => fail('must not resolve'),
      store: MemoryCutoutStore(),
    );
    await t.pumpWidget(host('w6', c: c));
    await settle(t);
    expect(find.byKey(_fallbackKey), findsOneWidget);
    expect(c.isFailed('w6'), isTrue);
    c.dispose();
  });

  testWidgets('disableAnimations switches without a cross-fade', (t) async {
    await t.runAsync(() => controller.ensure('w7'));
    await t.pumpWidget(host('other', disableAnimations: true));
    await t.pumpWidget(host('w7', disableAnimations: true));
    // Without animation the fallback is gone after a single frame.
    await t.pump();
    expect(find.byKey(_fallbackKey), findsNothing);
    expect(cutoutImage, findsOneWidget);
  });

  testWidgets('source changed at the same URL -> widget shows the new cut', (
    t,
  ) async {
    final old = File('${dir.path}/old.png')..writeAsBytesSync(kTinyPng);
    final store = MemoryCutoutStore();
    await t.runAsync(
      () => store.save({
        'w8': CutoutPng(old.path, aspect: 1, signature: 'stale'),
      }),
    );
    final c = SubjectCutoutController(
      engine: engine,
      sourceResolver: FakeResolver(
        File('${dir.path}/src.jpg')..writeAsBytesSync(kTinyPng),
      ).call,
      store: store,
    );
    await t.runAsync(c.init);
    await t.pumpWidget(host('w8', c: c));
    Image current() => t.widget<Image>(cutoutImage);
    String pathOf(Image i) =>
        ((i.image as ResizeImage).imageProvider as FileImage).file.path;
    expect(pathOf(current()), old.path, reason: 'cached cut on first frame');
    await settle(t);
    expect(engine.calls, 1, reason: 're-cut after signature mismatch');
    expect(pathOf(current()), isNot(old.path));
    expect(old.existsSync(), isFalse);
    c.dispose();
  });

  group('downscaleImageFile', () {
    Future<File> makePng(int w, int h) async {
      final rec = ui.PictureRecorder();
      Canvas(rec).drawRect(
        Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        Paint()..color = const Color(0xFFCC6633),
      );
      final img = await rec.endRecording().toImage(w, h);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return File('${dir.path}/big_${w}x$h.png')
        ..writeAsBytesSync(bd!.buffer.asUint8List());
    }

    testWidgets('large image: largest side -> maxSide, aspect kept', (t) async {
      await t.runAsync(() async {
        final f = await makePng(2000, 1000);
        final out = await downscaleImageFile(f.path, tempDirectory: dir);
        expect(out, isNotNull);
        final buf = await ui.ImmutableBuffer.fromFilePath(out!);
        final d = await ui.ImageDescriptor.encoded(buf);
        expect(d.width, kDefaultCutoutMaxSide);
        expect(d.height, kDefaultCutoutMaxSide ~/ 2);
        d.dispose();
        buf.dispose();
      });
    });

    testWidgets('small image untouched; corrupt file -> null', (t) async {
      await t.runAsync(() async {
        final f = await makePng(300, 200);
        expect(await downscaleImageFile(f.path), isNull);
        final bad = File('${dir.path}/bad.jpg')..writeAsStringSync('x');
        expect(await downscaleImageFile(bad.path), isNull);
      });
    });
  });
}

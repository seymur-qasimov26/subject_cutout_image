import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:subject_cutout_image/subject_cutout_image.dart';

/// A valid 1x1 transparent PNG.
final kTinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

/// Fake engine: writes a PNG into [dir] and records concurrency.
class FakeEngine implements CutoutEngine {
  FakeEngine(this.dir, {this.isSupported = true});

  final Directory dir;
  final bool isSupported;

  /// When false, [cutout] returns null.
  bool ok = true;

  /// Result of [ensureModel].
  bool model = true;

  /// When true, the written "PNG" is garbage (decode error in the widget).
  bool corrupt = false;

  /// When set, every [cutout] waits for it.
  Completer<void>? hold;

  int calls = 0;
  int modelCalls = 0;
  int running = 0;
  int maxRunning = 0;
  final List<String> sources = [];

  @override
  bool get supported => isSupported;

  @override
  Future<bool> ensureModel() async {
    modelCalls++;
    return model;
  }

  @override
  Future<CutoutPng?> cutout(String sourcePath) async {
    calls++;
    sources.add(sourcePath);
    running++;
    if (running > maxRunning) maxRunning = running;
    try {
      final h = hold;
      if (h != null) await h.future;
      if (!ok) return null;
      final f = File('${dir.path}/cut_$calls.png')
        ..writeAsBytesSync(corrupt ? utf8.encode('not a png') : kTinyPng);
      return CutoutPng(f.path, aspect: 1.5);
    } finally {
      running--;
    }
  }
}

/// Fake resolver: maps every URL to one local file and counts calls.
class FakeResolver {
  FakeResolver(this.file);

  File file;
  int calls = 0;
  Object? error;

  Future<String?> call(String url) async {
    calls++;
    final e = error;
    if (e != null) throw e;
    return file.path;
  }
}

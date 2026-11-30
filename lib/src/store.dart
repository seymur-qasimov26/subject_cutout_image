import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'cutout_png.dart';

/// Persistent index of finished cutouts (URL -> [CutoutPng]).
///
/// Only the index is stored here; the PNG files themselves live wherever the
/// engine wrote them. Entries whose file no longer exists are ignored by the
/// controller, so a store never needs to validate files itself.
abstract class CutoutStore {
  /// Loads all entries. Called once per controller. Should not throw;
  /// return an empty map when nothing is stored or data is corrupt.
  Future<Map<String, CutoutPng>> load();

  /// Replaces the stored index with [entries] (insertion order = age,
  /// oldest first). Should not throw.
  Future<void> save(Map<String, CutoutPng> entries);
}

/// A store that keeps nothing across app restarts. Useful for tests and for
/// apps that do not want to persist anything.
class MemoryCutoutStore implements CutoutStore {
  /// Creates an empty in-memory store.
  MemoryCutoutStore();

  final Map<String, CutoutPng> _entries = {};

  /// Snapshot of the currently stored entries.
  Map<String, CutoutPng> get entries => Map.unmodifiable(_entries);

  @override
  Future<Map<String, CutoutPng>> load() async => Map.of(_entries);

  @override
  Future<void> save(Map<String, CutoutPng> entries) async {
    _entries
      ..clear()
      ..addAll(entries);
  }
}

/// A store that keeps the index in a single small JSON file.
///
/// This is the default: it needs no database, adds only `path_provider`
/// (already a transitive dependency of `flutter_cache_manager`), and the index
/// is tiny (a few hundred short entries). Writes go to a temporary file that
/// is then renamed, so a crash mid-write never corrupts the index.
class JsonFileCutoutStore implements CutoutStore {
  /// Stores the index in [file].
  JsonFileCutoutStore(File file) : _file = Future.value(file);

  /// Stores the index as `subject_cutout_index.json` in the application
  /// support directory (resolved lazily via `path_provider`).
  ///
  /// If the directory cannot be resolved (e.g. in a plain unit test without
  /// plugins), the store silently behaves as an empty, non-persistent store.
  JsonFileCutoutStore.applicationSupport({
    String fileName = 'subject_cutout_index.json',
  }) : _file = _resolve(fileName);

  static Future<File?> _resolve(String fileName) async {
    try {
      final dir = await getApplicationSupportDirectory();
      return File('${dir.path}/$fileName');
    } catch (_) {
      return null;
    }
  }

  final Future<File?> _file;

  static const int _version = 1;

  @override
  Future<Map<String, CutoutPng>> load() async {
    try {
      final f = await _file;
      if (f == null || !await f.exists()) return {};
      final raw = jsonDecode(await f.readAsString());
      if (raw is! Map || raw['v'] != _version) return {};
      final entries = raw['entries'];
      if (entries is! Map) return {};
      final out = <String, CutoutPng>{};
      for (final e in entries.entries) {
        final png = CutoutPng.fromJson(e.value);
        if (e.key is String && png != null) out[e.key as String] = png;
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  @override
  Future<void> save(Map<String, CutoutPng> entries) async {
    try {
      final f = await _file;
      if (f == null) return;
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(
        jsonEncode({
          'v': _version,
          'entries': {for (final e in entries.entries) e.key: e.value.toJson()},
        }),
        flush: true,
      );
      await tmp.rename(f.path);
    } catch (_) {
      // Not persisted; results stay in memory for this session.
    }
  }
}

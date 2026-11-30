import 'package:flutter/foundation.dart';

/// The result of a successful background removal: a transparent PNG on disk.
@immutable
class CutoutPng {
  /// Creates a cutout result.
  const CutoutPng(this.path, {this.aspect, this.signature});

  /// Absolute path of the transparent PNG.
  final String path;

  /// Width / height of the cut-out subject, or `null` when unknown
  /// (the widget then treats the subject as square).
  final double? aspect;

  /// Signature of the *source* file the cutout was produced from
  /// (`size:modifiedMillis`). When the source behind a URL changes, the
  /// signature changes and the controller re-cuts the image.
  final String? signature;

  /// Returns a copy with the given fields replaced.
  CutoutPng copyWith({String? path, double? aspect, String? signature}) =>
      CutoutPng(
        path ?? this.path,
        aspect: aspect ?? this.aspect,
        signature: signature ?? this.signature,
      );

  /// Serialises this result to a compact JSON-compatible map.
  Map<String, Object?> toJson() => {
    'p': path,
    if (aspect != null) 'a': aspect,
    if (signature != null) 's': signature,
  };

  /// Parses a map produced by [toJson]. Returns `null` for malformed input.
  static CutoutPng? fromJson(Object? json) {
    if (json is! Map) return null;
    final p = json['p'];
    if (p is! String || p.isEmpty) return null;
    final a = json['a'];
    final s = json['s'];
    return CutoutPng(
      p,
      aspect: a is num ? a.toDouble() : null,
      signature: s is String ? s : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CutoutPng &&
      other.path == path &&
      other.aspect == aspect &&
      other.signature == signature;

  @override
  int get hashCode => Object.hash(path, aspect, signature);

  @override
  String toString() =>
      'CutoutPng($path, aspect: $aspect, signature: $signature)';
}

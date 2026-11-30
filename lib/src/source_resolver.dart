import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// Resolves an image URL to a local file path (downloading it if needed).
///
/// Returns `null` when the image is unavailable. May throw; the controller
/// treats exceptions as a failure for that URL.
typedef CutoutSourceResolver = Future<String?> Function(String url);

/// A [CutoutSourceResolver] backed by `flutter_cache_manager`.
///
/// With the default [cacheManager] this shares the cache used by
/// `cached_network_image`, so an image already shown on screen is not
/// downloaded twice. `getSingleFile` returns the cached file while it is
/// fresh and re-validates it (ETag / Cache-Control) when it expires, which is
/// what lets the controller notice a changed image at the same URL.
CutoutSourceResolver cacheManagerSourceResolver([
  BaseCacheManager? cacheManager,
]) {
  return (url) async {
    final file = await (cacheManager ?? DefaultCacheManager()).getSingleFile(
      url,
    );
    return file.path;
  };
}

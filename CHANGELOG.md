## 0.1.1

- README: author section.

## 0.1.0

* Initial release.
* `SubjectCutoutImage` widget with fallback, cross-fade, contain-fit subject
  and optional contact shadow.
* `SubjectCutoutController`: per-URL caching (memory + pluggable
  `CutoutStore`), bounded parallel queue, in-flight de-duplication, source
  revalidation, prefetch with cancellation and timing stats.
* `NativeCutoutEngine` on top of `native_cutout` (iOS 17+ Vision, Android ML
  Kit) with downscaling before segmentation.

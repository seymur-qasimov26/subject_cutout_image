import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'controller.dart';
import 'cutout_png.dart';

/// Appearance of the soft elliptical contact shadow drawn under a cutout.
@immutable
class CutoutShadow {
  /// Creates a contact shadow description.
  const CutoutShadow({
    this.color = const Color(0xFF000000),
    this.opacity = 0.28,
    this.widthFactor = 0.78,
    this.heightFactor = 0.14,
    this.blurFactor = 0.07,
  }) : assert(opacity >= 0 && opacity <= 1);

  /// Shadow color (its alpha is replaced by [opacity]).
  final Color color;

  /// Shadow opacity, 0..1.
  final double opacity;

  /// Shadow width relative to the subject width.
  final double widthFactor;

  /// Shadow height relative to the subject height (clamped to sane values).
  final double heightFactor;

  /// Blur radius relative to the shorter side of the box.
  final double blurFactor;
}

/// Shows a network image with its background removed on-device.
///
/// The widget always occupies exactly [width] x [height]. Until the cutout is
/// ready — and forever when it cannot be produced (unsupported platform,
/// iOS < 17, no subject found, network error, undecodable PNG) — it shows
/// [fallback]. When the cutout becomes ready it cross-fades to it (instantly
/// when the platform asks to disable animations).
///
/// The cutout is drawn with [BoxFit.contain] semantics inside the box scaled
/// by [subjectScale], using the subject's aspect ratio (clamped to
/// [minAspect]..[maxAspect]), with an optional [shadow] under it.
class SubjectCutoutImage extends StatefulWidget {
  /// Creates a cutout image.
  const SubjectCutoutImage({
    super.key,
    required this.url,
    required this.width,
    required this.height,
    required this.fallback,
    this.controller,
    this.subjectScale = 0.92,
    this.shadow = const CutoutShadow(),
    this.transitionDuration = const Duration(milliseconds: 260),
    this.transitionCurve = Curves.easeOutCubic,
    this.minAspect = 0.4,
    this.maxAspect = 2.5,
    this.filterQuality = FilterQuality.medium,
    this.semanticLabel,
  }) : assert(width > 0 && height > 0),
       assert(subjectScale > 0 && subjectScale <= 1),
       assert(minAspect > 0 && minAspect <= maxAspect);

  /// Creates a square cutout image of [size] x [size].
  const SubjectCutoutImage.square({
    Key? key,
    required String url,
    required double size,
    required Widget fallback,
    SubjectCutoutController? controller,
    double subjectScale = 0.92,
    CutoutShadow? shadow = const CutoutShadow(),
    Duration transitionDuration = const Duration(milliseconds: 260),
    double minAspect = 0.4,
    double maxAspect = 2.5,
    String? semanticLabel,
  }) : this(
         key: key,
         url: url,
         width: size,
         height: size,
         fallback: fallback,
         controller: controller,
         subjectScale: subjectScale,
         shadow: shadow,
         transitionDuration: transitionDuration,
         minAspect: minAspect,
         maxAspect: maxAspect,
         semanticLabel: semanticLabel,
       );

  /// Network URL of the source image.
  final String url;

  /// Width of the box.
  final double width;

  /// Height of the box.
  final double height;

  /// Shown until the cutout is ready, and whenever it is unavailable.
  final Widget fallback;

  /// Controller to use; defaults to [SubjectCutoutController.instance].
  final SubjectCutoutController? controller;

  /// Fraction of the box the subject may occupy (0..1].
  final double subjectScale;

  /// Contact shadow under the subject; `null` disables it.
  final CutoutShadow? shadow;

  /// Duration of the fallback -> cutout cross-fade.
  final Duration transitionDuration;

  /// Curve of the cross-fade.
  final Curve transitionCurve;

  /// Lower clamp of the subject aspect ratio (width / height).
  final double minAspect;

  /// Upper clamp of the subject aspect ratio (width / height).
  final double maxAspect;

  /// Filter quality used to draw the cutout.
  final FilterQuality filterQuality;

  /// Semantic label of the cutout image.
  final String? semanticLabel;

  @override
  State<SubjectCutoutImage> createState() => _SubjectCutoutImageState();
}

class _SubjectCutoutImageState extends State<SubjectCutoutImage> {
  CutoutPng? _png;
  late SubjectCutoutController _controller;

  SubjectCutoutController get _effective =>
      widget.controller ?? SubjectCutoutController.instance;

  @override
  void initState() {
    super.initState();
    _controller = _effective;
    _controller.changes.addListener(_onChanged);
    _resolve();
  }

  @override
  void didUpdateWidget(SubjectCutoutImage old) {
    super.didUpdateWidget(old);
    final next = _effective;
    if (!identical(next, _controller)) {
      _controller.changes.removeListener(_onChanged);
      _controller = next;
      _controller.changes.addListener(_onChanged);
      _png = null;
      _resolve();
    } else if (old.url != widget.url) {
      _png = null;
      _resolve();
    }
  }

  @override
  void dispose() {
    _controller.changes.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    final now = _controller.cachedFor(widget.url);
    if (now?.path == _png?.path) return;
    setState(() => _png = now);
    if (now == null) _resolve();
  }

  void _resolve() {
    final url = widget.url;
    final controller = _controller;
    final hit = controller.cachedFor(url);
    if (hit != null) {
      _png = hit;
      unawaited(controller.revalidate(url));
      return;
    }
    if (controller.isFailed(url)) return;
    controller.ensure(url).then((p) {
      if (!mounted || widget.url != url || p == null) return;
      if (!identical(controller, _controller)) return;
      setState(() => _png = p);
    });
  }

  void _onDecodeError() {
    final url = widget.url;
    final controller = _controller;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      controller.markFailed(url);
      if (!mounted || widget.url != url) return;
      setState(() => _png = null);
    });
  }

  /// Soft ellipse sitting on the subject's bottom edge.
  Widget _contactShadow(
    CutoutShadow shadow, {
    required double w,
    required double h,
    required double imgBottom,
  }) {
    final bw = widget.width, bh = widget.height;
    final sw = w * shadow.widthFactor;
    final sh = math.min(bh * 0.16, math.max(5.0, h * shadow.heightFactor));
    return Positioned(
      left: (bw - sw) / 2,
      top: imgBottom - sh * 0.75,
      width: sw,
      height: sh,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.all(Radius.elliptical(sw / 2, sh / 2)),
          boxShadow: [
            BoxShadow(
              color: shadow.color.withValues(alpha: shadow.opacity),
              blurRadius: math.min(bw, bh) * shadow.blurFactor,
            ),
          ],
        ),
      ),
    );
  }

  Widget _cutout(CutoutPng png) {
    final bw = widget.width, bh = widget.height;
    final maxW = bw * widget.subjectScale;
    final maxH = bh * widget.subjectScale;
    final a = (png.aspect ?? 1).clamp(widget.minAspect, widget.maxAspect);
    // Contain-fit the subject's aspect ratio into maxW x maxH.
    final double w, h;
    if (a >= maxW / maxH) {
      w = maxW;
      h = maxW / a;
    } else {
      h = maxH;
      w = maxH * a;
    }
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2;
    final imgBottom = (bh + h) / 2;
    final shadow = widget.shadow;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (shadow != null && shadow.opacity > 0)
          _contactShadow(shadow, w: w, h: h, imgBottom: imgBottom),
        Positioned(
          left: (bw - w) / 2,
          top: (bh - h) / 2,
          width: w,
          height: h,
          child: Image.file(
            File(png.path),
            width: w,
            height: h,
            fit: BoxFit.contain,
            cacheWidth: math.max(1, (w * dpr).round()),
            filterQuality: widget.filterQuality,
            gaplessPlayback: true,
            semanticLabel: widget.semanticLabel,
            errorBuilder: (_, _, _) {
              _onDecodeError();
              return const SizedBox.shrink();
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final png = _png;
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: AnimatedSwitcher(
        duration: reduce ? Duration.zero : widget.transitionDuration,
        switchInCurve: widget.transitionCurve,
        switchOutCurve: widget.transitionCurve,
        child: png == null
            ? KeyedSubtree(
                key: const ValueKey('subject-cutout-fallback'),
                child: widget.fallback,
              )
            : KeyedSubtree(
                key: ValueKey('subject-cutout:${png.path}'),
                child: _cutout(png),
              ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:ui';

import 'package:flutter/scheduler.dart';

import 'occlusion_models.dart';

enum _Cover { covered, uncovered, uncoveredLongEnough }

class LingeringRegions {
  LingeringRegions({
    required Future<List<Rect>?> Function() nativeViews,
    required Size? Function() viewSize,
  })  : _nativeViews = nativeViews,
        _viewSize = viewSize;

  static const int _maxFramesDrawnToAsk = 120;

  static const Duration _screenTrailsTheViewTree = Duration(seconds: 1);

  final Future<List<Rect>?> Function() _nativeViews;
  final Size? Function() _viewSize;

  FramePrivacy? _regions;
  _Cover _cover = _Cover.covered;

  Timer? _wait;
  bool _asking = false;
  int _framesDrawnToAsk = 0;

  FramePrivacy withLingering(FramePrivacy inFlight,
      {required bool composesNativeViews}) {
    if (composesNativeViews) {
      _regions = inFlight;
      _framesDrawnToAsk = 0;
      _become(_Cover.covered);
      return inFlight;
    }
    final lingering = _regions;
    if (lingering == null) return inFlight;
    _ask();
    final placed = lingering.size == inFlight.size;
    return FramePrivacy(
      inFlight.size,
      placed ? _both(inFlight.always, lingering.always) : null,
      placed ? _both(inFlight.textInput, lingering.textInput) : null,
      inFlight.bounds,
    );
  }

  void clear() {
    _regions = null;
    _framesDrawnToAsk = 0;
    _become(_Cover.covered);
  }

  void _ask() {
    if (_asking) return;
    _asking = true;
    _nativeViews().then((views) {
      _asking = false;
      final regions = _regions;
      if (regions == null) return;
      if (_covered(regions, views)) {
        _become(_Cover.covered);
        if (_framesDrawnToAsk++ < _maxFramesDrawnToAsk) {
          SchedulerBinding.instance.scheduleFrame();
        }
      } else if (_cover == _Cover.covered) {
        _become(_Cover.uncovered);
      } else if (_cover == _Cover.uncoveredLongEnough) {
        clear();
        SchedulerBinding.instance.scheduleFrame();
      }
    });
  }

  bool _covered(FramePrivacy regions, List<Rect>? views) {
    if (views == null) return true;
    return regions.size == _viewSize()
        ? regions.bounds.any((region) => views.any(region.overlaps))
        : views.isNotEmpty;
  }

  void _become(_Cover cover) {
    if (cover == _cover) return;
    _cover = cover;
    _wait?.cancel();
    _wait = cover != _Cover.uncovered
        ? null
        : Timer(_screenTrailsTheViewTree, () {
            _become(_Cover.uncoveredLongEnough);
            _ask();
          });
  }

  static List<String>? _both(List<String>? now, List<String>? before) =>
      now == null || before == null
          ? null
          : <String>{...now, ...before}.toList();
}

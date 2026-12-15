import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../internal/motion_reporter.dart';
import 'occlusion_models.dart';
import 'host_gateway.dart';
import 'scene_copy.dart';

class OcclusionRegistry with WidgetsBindingObserver {
  OcclusionRegistry._() {
    WidgetsBinding.instance.addObserver(this);
    _setupMethodChannelHandler();
    _setupPersistentFrameCallback();
  }

  static final OcclusionRegistry instance = OcclusionRegistry._();

  static const _detachedTtlMs = 1500;

  late final HostGateway hostGateway = HostGateway(
    manualRegions: _manualRegions,
    composesNativeViews: _frameHoldsPlatformView,
  );

  final Map<int, _OcclusionEntry> _entries = {};

  static const MethodChannel _requestChannel =
      MethodChannel('uxcam_occlusion_request');

  static const MethodChannel _pluginChannel = MethodChannel('flutter_uxcam');

  void _setupMethodChannelHandler() {
    _requestChannel.setMethodCallHandler(_handleMethodCall);
    if (!kIsWeb) {
      _pluginChannel.setMethodCallHandler(_handleMethodCall);
    }
  }

  List<Map<String, dynamic>> getOcclusionRects() => _handleCachedRectsRequest();

  void _setupPersistentFrameCallback() {
    SchedulerBinding.instance.addPersistentFrameCallback(_onFrame);
  }

  Duration? _measuredFrame;

  void _onFrame(Duration timestamp) {
    _measuredFrame = null;
    if (hostGateway.paused) return;
    hostGateway.onFrame();
    if (hostGateway.attached || _entries.isEmpty) return;

    final snapshot = _entries.values.toList();

    for (final entry in snapshot) {
      final box = entry.box;
      if (entry.attached && box != null && box.attached && box.hasSize) {
        box.updateBoundsFromTransform();
        _refreshEntryFromBox(entry, box);
      }
    }
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'requestOcclusionRects':
        _markNativeRecordingRequested();
        if (hostGateway.attached) return const <Map<String, dynamic>>[];
        final args = call.arguments;
        final sinceMs = args is Map ? (args['sinceMs'] as num?)?.toInt() : null;
        return _handleCachedRectsRequest(sinceMs: sinceMs);
      case 'requestAllOcclusionRects': //Currently iOS only
        _markNativeRecordingRequested();
        return _handleCachedRectsRequest();
      case 'requestSceneFrame':
        _markNativeRecordingRequested();
        return _handleSceneFrameRequest(call.arguments);
      case 'host.viewDetached':
        hostGateway.onViewDetached();
        return null;
      case 'host.ended':
        return hostGateway.onHostEnded(call.arguments);
      case 'host.requirements':
        hostGateway.onRequirements(call.arguments);
        return null;
      default:
        throw PlatformException(
          code: 'UNSUPPORTED',
          message: 'Method ${call.method} not supported',
        );
    }
  }

  int? _latestSceneRequestId;

  Future<Map<String, dynamic>> _handleSceneFrameRequest(
      dynamic arguments) async {
    final args = arguments is Map ? arguments : const <String, Object?>{};
    final includePixels = args['includePixels'] != false;
    // Android numbers its requests; requests queued behind a stall render only the newest.
    final requestId = (args['requestId'] as num?)?.toInt();
    if (requestId != null) {
      _latestSceneRequestId = requestId;
      await Future<void>.delayed(Duration.zero);
    }
    bool isStale() =>
        hostGateway.paused ||
        (requestId != null && _latestSceneRequestId != requestId);
    const stale = <String, dynamic>{'stale': true};
    if (isStale()) return stale;

    RenderView? renderView;
    for (final view in RendererBinding.instance.renderViews) {
      renderView = view;
      break;
    }

    final logicalSize =
        renderView?.hasConfiguration == true ? renderView!.size : Size.zero;
    // Android gives a width per layout shape: around a rotation this run's
    // layout can differ from the view native sees, so the shape of the layout
    // rendered here picks the width. iOS sends one targetWidth.
    final portraitWidth = (args['portraitTargetWidth'] as num?)?.toDouble();
    final landscapeWidth = (args['landscapeTargetWidth'] as num?)?.toDouble();
    final targetWidth = portraitWidth != null && landscapeWidth != null
        ? (logicalSize.width > logicalSize.height
            ? landscapeWidth
            : portraitWidth)
        : (args['targetWidth'] as num?)?.toDouble();
    final response = <String, dynamic>{
      // Android pairs these rects with the pixels below from the same layer
      // tree, so the current bounds are exact; iOS keeps the union.
      'rects': _handleCachedRectsRequest(
        currentFrameOnly: !kIsWeb && Platform.isAndroid,
      ),
      // _rectDataFromEntry emits logical points on iOS and physical pixels
      // (relative to the Flutter view) on Android.
      'coordinateSpace':
          !kIsWeb && Platform.isIOS ? 'sourceLogicalPoints' : 'physicalPixels',
      if (!logicalSize.isEmpty) ...{
        'referenceWidth': logicalSize.width,
        'referenceHeight': logicalSize.height,
      },
    };

    if (!includePixels || renderView == null || logicalSize.isEmpty) {
      return response;
    }

    try {
      // ignore: invalid_use_of_protected_member
      final rootLayer = renderView.layer;
      if (rootLayer is! OffsetLayer || !rootLayer.attached) return response;
      if (holdsPlatformView(rootLayer)) return response;

      final dpr = renderView.flutterView.devicePixelRatio;
      if (!(dpr > 0)) return response;
      final scale = scenePixelRatioForTarget(
        logicalSize: logicalSize,
        devicePixelRatio: dpr,
        targetWidth: targetWidth,
      );
      final image = await rootLayer.toImage(
        Offset.zero & (logicalSize * dpr),
        pixelRatio: scale / dpr,
      );
      try {
        if (isStale()) return stale;
        final byteData =
            await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (isStale()) return stale;
        if (byteData == null) return response;
        response.addAll(<String, dynamic>{
          'bytes': byteData.buffer.asUint8List(
            byteData.offsetInBytes,
            byteData.lengthInBytes,
          ),
          'pixelWidth': image.width,
          'pixelHeight': image.height,
          'logicalWidth': logicalSize.width,
          'logicalHeight': logicalSize.height,
          // This run's layout size in physical pixels; it can differ from the
          // native view's size around a rotation.
          'viewPixelWidth': (logicalSize.width * dpr).round(),
          'viewPixelHeight': (logicalSize.height * dpr).round(),
        });
      } finally {
        image.dispose();
      }
    } catch (_) {}
    return response;
  }

  bool _frameHoldsPlatformView() {
    for (final view in RendererBinding.instance.renderViews) {
      // ignore: invalid_use_of_protected_member
      final layer = view.layer;
      if (layer != null && holdsPlatformView(layer)) return true;
    }
    return false;
  }

  void _markNativeRecordingRequested() {
    if (!kIsWeb && Platform.isIOS) {
      MotionReporter.instance.markRecordingRequested();
    }
  }

  List<Map<String, dynamic>> _handleCachedRectsRequest({
    bool currentFrameOnly = false,
    int? sinceMs,
  }) =>
      [
        for (final (entry, bounds) in _protectedEntries(
          currentFrameOnly: currentFrameOnly,
          sinceMs: sinceMs,
        ))
          _rectDataFromEntry(entry, bounds),
      ];

  List<Rect> _manualRegions() {
    final entries = _protectedEntries(currentFrameOnly: true, forHost: true);
    _measuredFrame = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    return [for (final (_, bounds) in entries) bounds];
  }

  List<(_OcclusionEntry, Rect)> _protectedEntries({
    bool currentFrameOnly = false,
    bool forHost = false,
    int? sinceMs,
  }) {
    final requestTimestamp = DateTime.now().millisecondsSinceEpoch;

    _expireStaleEntries(requestTimestamp);

    final rects = <(_OcclusionEntry, Rect)>[];
    final snapshot = _entries.values.toList();
    final measureHost = forHost &&
        _measuredFrame != SchedulerBinding.instance.currentSystemFrameTimeStamp;

    for (final entry in snapshot) {
      if (entry.attached) {
        final box = entry.box;
        if (box == null || !box.attached || !box.hasSize) {
          final canUseCache = entry.lastBounds != null &&
              (requestTimestamp - entry.lastUpdatedMs) <= _detachedTtlMs;
          if (canUseCache) {
            rects.add((entry, entry.lastBounds!));
          }
          continue;
        }

        if (!forHost) {
          box.updateBoundsFromTransform();
        } else if (measureHost) {
          box.recalculateBounds();
        }

        final bounds = currentFrameOnly
            ? box.currentBounds ?? box.getUnionOfHistoricalBounds()
            : box.getUnionOfHistoricalBounds(sinceMs: sinceMs);
        if (bounds == null || bounds.width <= 0 || bounds.height <= 0) {
          continue;
        }

        _refreshEntryFromBox(entry, box, overrideBounds: bounds);
        rects.add((entry, bounds));
      } else {
        final bounds = entry.lastBounds;
        if (bounds == null || bounds.width <= 0 || bounds.height <= 0) {
          continue;
        }
        rects.add((entry, bounds));
      }
    }

    return rects;
  }

  void register(OcclusionReportingRenderBox box) {
    final entry = _entries[box.stableId] ?? _OcclusionEntry(id: box.stableId);
    entry
      ..box = box
      ..attached = true;
    _refreshEntryFromBox(entry, box);
    _entries[box.stableId] = entry;
  }

  void markDetached(OcclusionReportingRenderBox box) {
    final entry = _entries[box.stableId];
    if (entry == null) {
      return;
    }

    entry
      ..attached = false
      ..box = null
      ..lastBounds = box.getUnionOfHistoricalBounds()
      ..lastUpdatedMs = DateTime.now().millisecondsSinceEpoch
      ..devicePixelRatio = box.devicePixelRatio
      ..viewId = box.viewId
      ..type = box.currentType;
  }

  void remove(OcclusionReportingRenderBox box) {
    _entries.remove(box.stableId);
  }

  void _refreshEntryFromBox(
    _OcclusionEntry entry,
    OcclusionReportingRenderBox box, {
    Rect? overrideBounds,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    entry
      ..lastBounds = overrideBounds ?? box.currentBounds
      ..lastUpdatedMs = now
      ..devicePixelRatio = box.devicePixelRatio
      ..viewId = box.viewId
      ..type = box.currentType;
  }

  Map<String, dynamic> _rectDataFromEntry(_OcclusionEntry entry, Rect bounds) {
    final dpr = entry.devicePixelRatio ?? 1.0;
    if (!kIsWeb && Platform.isIOS) {
      return {
        'x0': bounds.left.floor(),
        'y0': bounds.top.floor(),
        'x1': bounds.right.ceil(),
        'y1': bounds.bottom.ceil(),
      };
    }
    return {
      'id': entry.id,
      'left': (bounds.left * dpr).roundToDouble(),
      'top': (bounds.top * dpr).roundToDouble(),
      'right': (bounds.right * dpr).roundToDouble(),
      'bottom': (bounds.bottom * dpr).roundToDouble(),
      'type': (entry.type ?? OcclusionType.overlay).index,
    };
  }

  void _expireStaleEntries(int nowMs) {
    _entries.removeWhere(
      (_, entry) =>
          !entry.attached && (nowMs - entry.lastUpdatedMs) > _detachedTtlMs,
    );
  }
}

class _OcclusionEntry {
  _OcclusionEntry({required this.id});

  final int id;
  OcclusionReportingRenderBox? box;
  Rect? lastBounds;
  double? devicePixelRatio;
  int? viewId;
  OcclusionType? type;
  int lastUpdatedMs = 0;
  bool attached = false;
}

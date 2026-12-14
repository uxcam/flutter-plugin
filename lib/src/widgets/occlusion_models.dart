import 'package:flutter/widgets.dart';

class ShownFromSnapshot implements Exception {
  const ShownFromSnapshot();

  static void check(BuildContext context) {
    context.visitAncestorElements((e) {
      final widget = e.widget;
      if (widget is SnapshotWidget && widget.controller.allowSnapshotting) {
        throw const ShownFromSnapshot();
      }
      return true;
    });
  }
}

/// Supported occlusion styles for the wrapper.
enum OcclusionType { overlay, blur, none }

class FramePrivacy {
  const FramePrivacy(this.size, this.always, this.textInput, this.bounds);

  final Size size;
  final List<String>? always;
  final List<String>? textInput;

  final List<Rect> bounds;
}

/// Contract implemented by render objects that report occlusion bounds.
abstract class OcclusionReportingRenderBox {
  int get stableId;
  Rect? get currentBounds;
  OcclusionType get currentType;
  double get devicePixelRatio;
  int get viewId;

  bool get attached;
  bool get hasSize;

  bool get hasValidBounds;

  /// Union of this widget's bounds since [sinceMs] (wall clock); the last
  /// 100 ms when null.
  Rect? getUnionOfHistoricalBounds({int? sinceMs});
  void recalculateBounds();
  void updateBoundsFromTransform();
}

class OcclusionUpdate {
  const OcclusionUpdate({
    required this.id,
    required this.bounds,
    required this.type,
    required this.devicePixelRatio,
    required this.viewId,
    required this.frameSequence,
  });

  final int id;
  final Rect? bounds; // null signals removal
  final OcclusionType type;
  final double devicePixelRatio;
  final int viewId;
  final int frameSequence;
}

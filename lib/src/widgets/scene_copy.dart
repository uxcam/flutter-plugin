import 'package:flutter/rendering.dart';

bool holdsPlatformView(Layer layer) {
  if (layer is PlatformViewLayer) return true;
  if (layer is ContainerLayer) {
    for (Layer? child = layer.firstChild;
        child != null;
        child = child.nextSibling) {
      if (holdsPlatformView(child)) return true;
    }
  }
  return false;
}

double scenePixelRatioForTarget({
  required Size logicalSize,
  required double devicePixelRatio,
  double? targetWidth,
}) {
  if (targetWidth == null || targetWidth <= 0) return devicePixelRatio;
  return (targetWidth / logicalSize.width)
      .clamp(0.05, devicePixelRatio)
      .toDouble();
}

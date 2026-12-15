import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import 'scene_copy.dart';

class HostFrameCapture {
  HostFrameCapture({
    required int? Function() revision,
    required String? Function(Size size) snapshotFields,
    required void Function(int requestId, Uint8List? packet) reply,
  })  : _revision = revision,
        _snapshotFields = snapshotFields,
        _reply = reply;

  final int? Function() _revision;

  final String? Function(Size size) _snapshotFields;

  final void Function(int requestId, Uint8List? packet) _reply;

  int _copiedFrames = 0;

  int copyInTurn(int requestId, int revision, double targetWidth) {
    if (revision != _revision()) return 0;
    final renderView = RendererBinding.instance.renderViews.firstOrNull;
    if (renderView == null || !renderView.hasConfiguration) return 0;
    final logicalSize = renderView.size;
    // ignore: invalid_use_of_protected_member
    final rootLayer = renderView.layer;
    final dpr = renderView.flutterView.devicePixelRatio;
    if (logicalSize.isEmpty ||
        !(dpr > 0) ||
        rootLayer is! OffsetLayer ||
        !rootLayer.attached ||
        holdsPlatformView(rootLayer)) {
      return 0;
    }
    final snapshot = _snapshotFields(logicalSize);
    if (snapshot == null) return 0;
    final scale = scenePixelRatioForTarget(
      logicalSize: logicalSize,
      devicePixelRatio: dpr,
      targetWidth: targetWidth,
    );
    final image = rootLayer.toImageSync(
      Offset.zero & (logicalSize * dpr),
      pixelRatio: scale / dpr,
    );
    final frameId = ++_copiedFrames;
    unawaited(_encodeAndReply(requestId, snapshot, revision, frameId, image));
    return frameId;
  }

  Future<void> _encodeAndReply(int requestId, String snapshot, int revision,
      int frameId, ui.Image image) async {
    Uint8List? packet;
    try {
      final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (pixels != null && revision == _revision()) {
        final header = const Utf8Encoder().convert(
          '{$snapshot,"revision":$revision,"frameId":$frameId,'
          '"pixelWidth":${image.width},"pixelHeight":${image.height}}',
        );
        packet = Uint8List(4 + header.length + pixels.lengthInBytes);
        ByteData.sublistView(packet).setUint32(0, header.length, Endian.little);
        packet.setRange(4, 4 + header.length, header);
        packet.setRange(
          4 + header.length,
          packet.length,
          pixels.buffer.asUint8List(pixels.offsetInBytes, pixels.lengthInBytes),
        );
      }
    } catch (_) {
      packet = null;
    } finally {
      image.dispose();
    }
    _reply(requestId, packet);
  }
}

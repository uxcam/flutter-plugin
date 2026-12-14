import 'dart:typed_data';

typedef CopyFrameInTurn = int Function(
    int requestId, int revision, double targetWidth);

class HostDirectCalls {
  HostDirectCalls({required CopyFrameInTurn copyFrame});

  void connect(Object? entry) {}

  bool? pushPrivacy(int revision, int frameId, Uint8List values) => null;
}

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef CopyFrameInTurn = int Function(
    int requestId, int revision, double targetWidth);

typedef _CopyFrame = Int64 Function(
    Int64 requestId, Int64 revision, Double targetWidth);

typedef _RegisterNative = Bool Function(Pointer<Void> copier,
    Pointer<NativeFunction<_CopyFrame>> copy, Pointer<Void> dartApi);

typedef _Register = bool Function(Pointer<Void> copier,
    Pointer<NativeFunction<_CopyFrame>> copy, Pointer<Void> dartApi);

typedef _PushPrivacy = Bool Function(Int64, Int64, Pointer<Uint8>, IntPtr);

class HostDirectCalls {
  HostDirectCalls({required CopyFrameInTurn copyFrame})
      : _copyFrame = copyFrame;

  final CopyFrameInTurn _copyFrame;
  NativeCallable<_CopyFrame>? _callable;
  bool Function(int, int, Pointer<Uint8>, int)? _push;

  void connect(Object? entry) {
    _push = null;
    if (entry is! Map) return;
    final push = entry['pushPrivacy'];
    if (push is int && push != 0) {
      _push = Pointer<NativeFunction<_PushPrivacy>>.fromAddress(push)
          .asFunction<bool Function(int, int, Pointer<Uint8>, int)>();
    }
    final register = entry['register'];
    final copier = entry['copier'];
    if (register is! int || copier is! int || register == 0 || copier == 0) {
      return;
    }
    final callable = _callable ??= NativeCallable<_CopyFrame>.isolateLocal(
        _copyFrame,
        exceptionalReturn: 0)
      ..keepIsolateAlive = false;
    Pointer<NativeFunction<_RegisterNative>>.fromAddress(register)
            .asFunction<_Register>()(Pointer<Void>.fromAddress(copier),
        callable.nativeFunction, NativeApi.initializeApiDLData);
  }

  bool? pushPrivacy(int revision, int frameId, Uint8List values) {
    final push = _push;
    if (push == null) return null;
    final Pointer<Uint8> bytes;
    try {
      bytes = malloc<Uint8>(values.length);
    } on ArgumentError {
      return push(revision, frameId, nullptr, 0);
    }
    try {
      bytes.asTypedList(values.length).setAll(0, values);
      return push(revision, frameId, bytes, values.length);
    } finally {
      malloc.free(bytes);
    }
  }
}

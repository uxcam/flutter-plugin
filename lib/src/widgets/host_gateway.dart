import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'host_direct_calls_web.dart'
    if (dart.library.io) 'host_direct_calls.dart';
import 'host_frame_capture.dart';
import 'lingering_regions.dart';
import 'occlusion_models.dart';
import 'textfield_finder.dart';

enum _Attachment { detached, waitingForView, waitingForTurn, attached }

enum _Delivery { sending, delivered, failed }

class _Push {
  _Push(this.revision, this.frameId, this.snapshot, {required this.isRetry});

  final int revision;
  final int frameId;
  final String snapshot;

  final bool isRetry;
  _Delivery delivery = _Delivery.sending;

  bool deliveredUnder(int revision) =>
      this.revision == revision && delivery == _Delivery.delivered;
}

class HostGateway {
  HostGateway({
    TextFieldFinder? finder,
    List<Rect> Function()? manualRegions,
    bool Function()? composesNativeViews,
    Future<List<Rect>?> Function()? nativeViews,
  })  : _finder = finder ?? TextFieldFinder(),
        _manualRegions = manualRegions ?? (() => const <Rect>[]),
        _composesNativeViews = composesNativeViews ?? (() => false),
        _nativeViewsOverride = nativeViews;

  static const String streamPrivacyRegions = 'privacy.regions';
  static const String streamCaptureReply = 'capture.reply';
  static const String policyAlways = 'always';
  static const String policyTextInput = 'textInput';

  static const MethodChannel _stream =
      MethodChannel('flutter_uxcam/host_stream');

  static const int _framesInFlight = 3;

  static const double _padding = 1;

  final TextFieldFinder _finder;
  final List<Rect> Function() _manualRegions;
  final bool Function() _composesNativeViews;
  final Future<List<Rect>?> Function()? _nativeViewsOverride;
  final List<FramePrivacy> _recentSnapshots = <FramePrivacy>[];

  late final HostFrameCapture _frameCapture = HostFrameCapture(
    revision: () => attached && !paused ? _revision : null,
    snapshotFields: _snapshotFieldsForPixels,
    reply: (requestId, packet) =>
        _invokeSend(streamCaptureReply, requestId, 0, packet)
            .catchError((Object _) {}),
  );

  late final HostDirectCalls _directCalls =
      HostDirectCalls(copyFrame: _frameCapture.copyInTurn);

  late final LingeringRegions _lingering = LingeringRegions(
    nativeViews: _nativeViewsOverride ?? _nativeViewsInTheHostView,
    viewSize: _windowSize,
  );

  MethodChannel? _channel;
  Future<void>? _pendingAttachment;

  _Attachment _attachment = _Attachment.detached;

  Duration _askedForTurn = Duration.zero;

  Timer? _recordingCheck;
  bool _optedOut = false;
  bool _required = false;
  int _revision = 0;

  _Push? _latestPush;
  int _pushedFrames = 0;
  bool _lostTrack = false;
  bool _reportScheduled = false;

  @visibleForTesting
  int pixelReports = 0;

  bool get attached => _attachment == _Attachment.attached;

  @visibleForTesting
  int get revision => _revision;

  Future<void> attach(MethodChannel channel) async {
    _channel = channel;
    try {
      final entry = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS
          ? await channel.invokeMethod<Object?>('hostDirectCalls')
          : null;
      _directCalls.connect(entry);
    } catch (_) {
      _directCalls.connect(null);
    }
    await _attachHost();
  }

  Future<void> _attachHost() => _pendingAttachment ??=
      _requestAttachment().whenComplete(() => _pendingAttachment = null);

  static Map<String, dynamic>? _decode(Object? value) {
    if (value is! String) return null;
    try {
      final decoded = jsonDecode(value);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> _requestAttachment() async {
    Map<String, dynamic>? answer;
    try {
      answer = _decode(await _channel!.invokeMethod<Object?>('attachHost'));
    } on Exception {
      answer = null;
    }
    final replacingView = _attachment == _Attachment.waitingForView;
    final revision = answer?['revision'];
    final policies = answer?['requiredPolicies'];
    if (answer == null ||
        answer.containsKey('error') ||
        revision is! int ||
        revision <= 0 ||
        policies is! List ||
        !policies.contains(policyAlways)) {
      final next = switch (answer?['error']) {
        'invalidAttachment' => _Attachment.waitingForView,
        'surfaceBusy' => _Attachment.waitingForTurn,
        _ => _Attachment.detached,
      };
      if (!replacingView || next != _Attachment.waitingForView) _revision = 0;
      _askedForTurn = SchedulerBinding.instance.currentSystemFrameTimeStamp;
      _resetView(next);
      return;
    }
    if (replacingView && revision <= _revision) return;
    _resetView(_Attachment.attached);
    _applyRequirements(revision, policies);
  }

  void _resetView(_Attachment attachment) {
    _attachment = attachment;
    _required = false;
    _latestPush = null;
    _recentSnapshots.clear();
    _lingering.clear();
  }

  void onViewDetached() {
    if (!attached) return;
    _resetView(_Attachment.waitingForView);
  }

  Future<void> onHostEnded(Object? arguments) async {
    if (!attached) return;
    final args = _decode(arguments);
    if (args?['reason'] != 'viewGone') return;
    final revision = args?['revision'];
    if (revision is! int || revision <= _revision) return;
    _revision = revision;
    onViewDetached();
    await _attachHost();
  }

  void onRequirements(Object? arguments) {
    if (!attached) return;
    final args = _decode(arguments);
    final revision = args?['revision'];
    final policies = args?['requiredPolicies'];
    if (revision is! int ||
        revision < _revision ||
        policies is! List ||
        !policies.contains(policyAlways)) return;
    _applyRequirements(revision, policies);
  }

  void _applyRequirements(int revision, List<Object?> policies) {
    if (revision != _revision) _recentSnapshots.clear();
    _revision = revision;
    _required = policies.contains(policyTextInput);
    _pushWithoutWaitingForAFrame();
  }

  void _pushWithoutWaitingForAFrame() {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      _pushSnapshot();
    } else {
      _scheduleReport();
    }
  }

  bool get paused => _optedOut || _recordingCheck != null;

  void pause({bool optOut = false}) {
    if (_optedOut) return;
    _recordingCheck?.cancel();
    _recordingCheck = null;
    _optedOut = optOut;
    if (!optOut && _channel != null) {
      _recordingCheck =
          Timer.periodic(const Duration(seconds: 1), (timer) async {
        try {
          final recording =
              await _channel?.invokeMethod<Object?>('isRecording');
          if (timer.isActive && recording == true) resume();
        } on Exception {
          return;
        }
      });
    }
    if (attached) _pushWithoutWaitingForAFrame();
  }

  void resume({bool optIn = false}) {
    if (!paused || (_optedOut && !optIn)) return;
    _optedOut = false;
    _recordingCheck?.cancel();
    _recordingCheck = null;
    if (attached) {
      _pushWithoutWaitingForAFrame();
    } else {
      onFrame();
    }
  }

  void onFrame() {
    if (!paused && _attachment != _Attachment.detached) _scheduleReport();
  }

  void _scheduleReport() {
    if (_reportScheduled) return;
    _reportScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _reportScheduled = false;
      switch (_attachment) {
        case _Attachment.detached:
          break;
        case _Attachment.waitingForView:
          unawaited(_attachHost());
        case _Attachment.waitingForTurn:
          final now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
          if (now - _askedForTurn >= const Duration(seconds: 1)) {
            unawaited(_attachHost());
          }
        case _Attachment.attached:
          _pushSnapshot();
      }
    });
  }

  void _pushSnapshot() {
    final size = _windowSize();
    if (size == null) return;
    final frame = paused
        ? FramePrivacy(size, null, null, const <Rect>[])
        : _observe(size);
    if (_recentSnapshots.isNotEmpty && _recentSnapshots.first.size != size) {
      _recentSnapshots.clear();
    }
    _recentSnapshots.insert(0, frame);
    if (_recentSnapshots.length > _framesInFlight) {
      _recentSnapshots.removeLast();
    }
    final inFlight = _inFlight(size);
    if (_trails(inFlight.always, frame.always) ||
        _trails(inFlight.textInput, frame.textInput)) {
      SchedulerBinding.instance.scheduleFrame();
    }
    final hidden = paused
        ? frame
        : _lingering.withLingering(inFlight,
            composesNativeViews: _composesNativeViews());
    final snapshot =
        '{${_snapshotFields(size, hidden.always, hidden.textInput)}}';
    final latest = _latestPush;
    if (latest != null &&
        latest.deliveredUnder(_revision) &&
        latest.snapshot == snapshot) {
      return;
    }
    final isRetry = latest != null &&
        latest.revision == _revision &&
        latest.delivery == _Delivery.failed;
    unawaited(
        _send(_Push(_revision, ++_pushedFrames, snapshot, isRetry: isRetry)));
  }

  Future<void> _send(_Push push) async {
    _latestPush = push;
    final bytes = const Utf8Encoder().convert(push.snapshot);
    bool delivered;
    try {
      final direct =
          _directCalls.pushPrivacy(push.revision, push.frameId, bytes);
      if (direct == null) {
        await _invokeSend(
            streamPrivacyRegions, push.revision, push.frameId, bytes);
      }
      delivered = direct ?? true;
    } on Exception {
      delivered = false;
    }
    push.delivery = delivered ? _Delivery.delivered : _Delivery.failed;
    if (!delivered &&
        !push.isRetry &&
        identical(push, _latestPush) &&
        push.revision == _revision) {
      SchedulerBinding.instance.scheduleFrame();
    }
  }

  Future<List<Rect>?> _nativeViewsInTheHostView() async {
    try {
      final values =
          await _channel?.invokeMethod<List<Object?>>('hostViewNativeViews');
      if (values == null || values.length % 4 != 0) return null;
      return [
        for (var i = 0; i < values.length; i += 4)
          Rect.fromLTWH(
            (values[i] as num).toDouble(),
            (values[i + 1] as num).toDouble(),
            (values[i + 2] as num).toDouble(),
            (values[i + 3] as num).toDouble(),
          ),
      ];
    } catch (_) {
      return null;
    }
  }

  String? _snapshotFieldsForPixels(Size size) {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase != SchedulerPhase.idle &&
        phase != SchedulerPhase.postFrameCallbacks) {
      return null;
    }
    pixelReports++;
    final frame = _observe(size);
    return _snapshotFields(size, frame.always, frame.textInput);
  }

  FramePrivacy _observe(Size size) {
    List<String>? always;
    List<String>? textInput;
    final bounds = <Rect>[];
    Object? failure;
    try {
      always = [
        for (final region in _manualRegions())
          _region(region.inflate(_padding), bounds),
      ];
    } on ShownFromSnapshot {
      always = null;
    } catch (e) {
      failure = e;
    }
    if (_required) {
      try {
        final dpr = RendererBinding
            .instance.renderViews.first.flutterView.devicePixelRatio;
        textInput = [
          for (final box in _finder.collect())
            _region(_scaled(box, 1 / dpr).inflate(_padding), bounds),
        ];
      } on ShownFromSnapshot {
        textInput = null;
      } on ShownInMagnifier {
        textInput = null;
      } catch (e) {
        failure = e;
      }
    }
    if (failure == null) {
      _lostTrack = false;
    } else if (!_lostTrack) {
      _lostTrack = true;
      debugPrint('UXCam: could not locate protected views: $failure');
      SchedulerBinding.instance.scheduleFrame();
    }
    return FramePrivacy(size, always, textInput, bounds);
  }

  FramePrivacy _inFlight(Size size) {
    List<String>? union(List<String>? Function(FramePrivacy) group) {
      final seen = <String>{};
      for (final frame in _recentSnapshots) {
        final regions = group(frame);
        if (regions == null) return null;
        seen.addAll(regions);
      }
      return seen.toList();
    }

    return FramePrivacy(
      size,
      union((frame) => frame.always),
      union((frame) => frame.textInput),
      [for (final frame in _recentSnapshots) ...frame.bounds],
    );
  }

  static bool _trails(List<String>? inFlight, List<String>? current) =>
      current != null &&
      (inFlight == null || inFlight.length > current.toSet().length);

  static Size? _windowSize() {
    for (final view in RendererBinding.instance.renderViews) {
      return view.hasConfiguration && !view.size.isEmpty ? view.size : null;
    }
    return null;
  }

  static Rect _scaled(Rect rect, double scale) => Rect.fromLTWH(
        rect.left * scale,
        rect.top * scale,
        rect.width * scale,
        rect.height * scale,
      );

  static String _region(Rect rect, List<Rect> bounds) {
    if (!rect.isFinite) throw StateError('Region $rect is not finite');
    bounds.add(rect);
    return '{"rect":[${rect.left},${rect.top},${rect.width},${rect.height}]}';
  }

  static String _group(String policy, List<String>? regions) => regions == null
      ? '{"policy":"$policy","state":"unknown"}'
      : '{"policy":"$policy","state":"complete",'
          '"regions":[${regions.join(',')}]}';

  static String _snapshotFields(
      Size size, List<String>? always, List<String>? textInput) {
    final groups = [
      _group(policyAlways, always),
      if (textInput != null) _group(policyTextInput, textInput),
    ];
    return '"referenceWidth":${size.width},"referenceHeight":${size.height},'
        '"privacy":[${groups.join(',')}]';
  }

  Future<void> _invokeSend(
      String stream, int token, int frameId, Uint8List? values) {
    return _stream.invokeMethod<void>('send', <String, Object?>{
      'stream': stream,
      'token': token,
      'frameId': frameId,
      'values': values,
    });
  }
}

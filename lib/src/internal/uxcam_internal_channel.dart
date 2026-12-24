import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

class AppScreenName {
  AppScreenName._();

  static final Expando<String> _byRoute = Expando<String>();
  static final List<ModalRoute<dynamic>> _firstBuilds = [];
  static String? _shown;
  static _PendingName? _pending;
  static bool _watchesTouches = false;

  static bool get hasOpening => _pending?.isForOpening ?? false;

  static String? of(Route<dynamic> route) => _byRoute[route];

  static void assign(Route<dynamic> route, String? name) {
    _byRoute[route] = name;
  }

  static void routeOpened(Route<dynamic> route) {
    if (route is! ModalRoute) return;
    if (_firstBuilds.isEmpty) {
      SchedulerBinding.instance
          .addPostFrameCallback((_) => _firstBuilds.clear());
    }
    _firstBuilds.add(route);
  }

  static void Function() set(String name) {
    final binding = WidgetsBinding.instance;
    if (!binding.isRootWidgetAttached || _isBuildingFrame) {
      final building = _firstBuilds.reversed
          .where((route) => route.subtreeContext != null)
          .firstOrNull;
      if (building != null) _byRoute[building] = name;
      _shown = building == null ? name : null;
      _pending = null;
      return () {};
    }
    _settlePending();
    final pending = _PendingName(name);
    _pending = pending;
    _watchTouches();
    _afterCaller(pending.turnEnded);
    binding.addPostFrameCallback((_) => pending.frameEnded = true);
    return pending.callerResumed;
  }

  static String? takeUnowned() {
    final pending = _pending;
    if (pending == null || pending.isForOpening || pending.touched) {
      return null;
    }
    _pending = null;
    return pending.name;
  }

  static String? takeShown() {
    _settlePending();
    final name = _shown;
    _shown = null;
    return name;
  }

  static void dropShown() {
    _shown = null;
  }

  static void dropOpening() {
    _pending = null;
  }

  static void _watchTouches() {
    if (_watchesTouches) return;
    _watchesTouches = true;
    WidgetsBinding.instance.pointerRouter.addGlobalRoute((event) {
      if (event is PointerDownEvent) _pending?.touched = true;
    });
  }

  static void _settlePending() {
    final pending = _pending;
    if (pending == null || pending.isForOpening) return;
    _shown = pending.name;
    _pending = null;
  }

  static bool get _isBuildingFrame =>
      SchedulerBinding.instance.schedulerPhase ==
      SchedulerPhase.persistentCallbacks;
}

class _PendingName {
  _PendingName(this.name);

  final String name;
  bool callerMayOpen = true;
  bool frameIsComing = false;
  bool frameEnded = false;
  bool touched = false;

  bool get isForOpening => callerMayOpen || (frameIsComing && !frameEnded);

  void turnEnded() {
    final scheduler = SchedulerBinding.instance;
    callerMayOpen = false;
    frameIsComing = scheduler.hasScheduledFrame ||
        scheduler.schedulerPhase != SchedulerPhase.idle;
  }

  void callerResumed() {
    callerMayOpen = true;
    _afterCaller(() => callerMayOpen = false);
  }
}

void _afterCaller(void Function() action) =>
    scheduleMicrotask(() => scheduleMicrotask(action));

class UXCamInternal {
  UXCamInternal._();

  static const MethodChannel _channel = MethodChannel('flutter_uxcam');

  static void Function(String name, Map<String, dynamic>? data)? debugSink;

  static Future<void> tagScreenName(String screenName) =>
      _channel.invokeMethod('tagScreenName', {"key": screenName});

  static void send(String name, [Map<String, dynamic>? data]) {
    final sink = debugSink;
    if (sink != null) {
      sink(name, data);
      return;
    }
    
    try {
      _channel
          .invokeMethod('uxcamInternalEvent', {'name': name, 'data': data})
          .catchError((Object _) => null);
    } catch (_) {}
  }
}

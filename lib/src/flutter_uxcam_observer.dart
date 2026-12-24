import 'package:flutter/material.dart';
import 'package:flutter_uxcam/flutter_uxcam.dart';
import 'package:flutter_uxcam/src/internal/uxcam_internal_channel.dart';

/// Here using NavigatorObserver instead of [RouteObserver] because
/// [RouteObserver] only works for Navigator 1.0 and will log nothing
/// or perform no calls in case of Navigator 2.0.
class FlutterUxcamNavigatorObserver extends NavigatorObserver {
  static WeakReference<NavigatorState>? _lastTagged;

  Route? get topRoute => _routes.lastOrNull;

  FlutterUxcamNavigatorObserver._internal();

  factory FlutterUxcamNavigatorObserver() {
    final instance = FlutterUxcamNavigatorObserver._internal();
    UxCam.navigationObserver = instance;
    return instance;
  }

  /// Using this approach as we need to keep track of screens
  /// before this one and keep track of screens previous to the
  /// current one.
  final List<Route<dynamic>> _routes = [];
  List<String> get screenNames => _routes.map(_nameOf).nonNulls.toList();

  Animation<double>? _transitionAnimation;
  Animation<double>? get transitionAnimation => _transitionAnimation;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);

    if (route is PageRoute) {
      _transitionAnimation = route.animation;
    }

    _routes.removeWhere((known) => known.navigator != navigator);
    _settleAppName(topRoute ?? previousRoute, opened: route);
    _insertAbove(previousRoute, route);
    if (!_isUnlisted(_nameOf(route))) {
      setAndTaggingScreenName();
    }
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _settleAppName(topRoute, opened: newRoute);
    if (newRoute != null) {
      _insertAbove(oldRoute, newRoute);
    }
    _routes.remove(oldRoute);
    setAndTaggingScreenName();
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute) {
      _transitionAnimation = route.animation;
    }
    _settleAppName(route);
    _routes.remove(route);
    if (previousRoute != null) {
      _routes.remove(previousRoute);
      _routes.add(previousRoute);
    }
    setAndTaggingScreenName();
    super.didPop(route, previousRoute);
  }

  @override
  void didRemove(Route route, Route? previousRoute) {
    if (route == topRoute) {
      _settleAppName(route);
      _routes.remove(route);
      setAndTaggingScreenName();
    } else {
      _routes.remove(route);
    }
    super.didRemove(route, previousRoute);
  }

  void _insertAbove(Route<dynamic>? below, Route<dynamic> route) {
    final index = below == null ? 0 : _routes.indexOf(below) + 1;
    _routes.insert(route.isCurrent ? _routes.length : index, route);
    AppScreenName.routeOpened(route);
  }

  bool _isUnlisted(String? name) => name != null && name.startsWith(":");

  String? _nameOf(Route<dynamic> route) {
    final isPopup = route is DialogRoute || route is ModalBottomSheetRoute;
    return AppScreenName.of(route) ??
        route.settings.name ??
        (isPopup ? ":popup" : null);
  }

  bool get _nestedNavigatorTaggedLast {
    final last = _lastTagged?.target;
    var parent = last != null && last.mounted
        ? last.context.findAncestorStateOfType<NavigatorState>()
        : null;
    while (parent != null && parent != navigator) {
      parent = parent.context.findAncestorStateOfType<NavigatorState>();
    }
    return parent != null;
  }

  void _settleUnownedName(Route<dynamic> shown, Route<dynamic> opened) {
    final name = AppScreenName.takeUnowned();
    if (name == null) return;
    if (opened.settings.name == null) {
      AppScreenName.assign(opened, name);
    } else {
      AppScreenName.dropShown();
      AppScreenName.assign(shown, null);
    }
  }

  void _settleAppName(Route<dynamic>? shown, {Route<dynamic>? opened}) {
    final opensPage =
        opened != null && opened.isCurrent && opened is! PopupRoute;
    if (shown != null && opensPage) {
      _settleUnownedName(shown, opened);
    }
    if (shown != null) {
      final name = AppScreenName.takeShown();
      if (name != null || _nestedNavigatorTaggedLast) {
        AppScreenName.assign(shown, name);
      }
    }
    final isNamedTop = opened != null &&
        opened.isCurrent &&
        opened.settings.name != null;
    if (opened == null || isNamedTop) {
      AppScreenName.dropOpening();
    }
  }

  /// This function will just perform operation for setting [taggingScreen] and
  /// depeding on the value of  [taggingScreen] will either discard or perform
  /// [FlutterUxcam.tagScreenName] operation.
  void setAndTaggingScreenName() {
    final isTopKnown = topRoute?.isCurrent ?? false;
    if (!isTopKnown || AppScreenName.hasOpening) return;
    final taggingScreen = screenNames.lastWhere(
      (name) => name.isNotEmpty && !_isUnlisted(name),
      orElse: () => '',
    );
    if (taggingScreen.isNotEmpty) {
      final navigator = this.navigator;
      _lastTagged = navigator == null ? null : WeakReference(navigator);
      AppScreenName.dropShown();
      UXCamInternal.tagScreenName(taggingScreen);
    }
  }

  bool isPopupOnTop() {
    final route = topRoute;
    return (route is DialogRoute || route is ModalBottomSheetRoute) &&
        route!.isActive &&
        route.isCurrent;
  }
}

import 'package:flutter_uxcam/flutter_uxcam.dart';
import 'package:flutter_uxcam/src/models/keys.dart';
import 'package:meta/meta.dart';

/// Configuration Model for specifying flags to be sent to server
///
/// For values that are not set, sdk defaults will be added.
///
/// [userAppKey] is String. Required. Should be present to start SDK
///
/// [enableIntegrationLogging] is boolean and default set to false.
///
/// [enableMultiSessionRecord] is boolean
///
/// [enableCrashHandling] is boolean
///
/// [enableAutomaticScreenNameTagging] is boolean
///
/// * See: [Flutter Tagging Approach](https://developer.uxcam.com/docs/flutter-tagging-approach)
///
/// [enableAdvancedGestureRecognition] is boolean
///
/// [enableSmartEvents] is boolean. When enabled, automatically tracks user
/// gestures and widget interactions without requiring any widget wrapper.
/// Default is true. Set to false to disable automatic gesture tracking.
///
/// [enableSecureWindowCapture] is boolean. **Experimental.**
/// Default is false: screen-capture-protected content is recorded as black.
/// Set to true to record it; occlusions you configure still apply.
/// On Android it covers windows flagged with `FLAG_SECURE` and maps to
/// `UXConfig.Builder.allowSecureWindowCapture`. On iOS it covers windows that
/// screenshot-protection packages host in a secure text field's layer and maps
/// to `UXCamConfiguration.allowSecureWindowCapture`; content placed inside a
/// secure text field, rather than a whole protected window, can still be blank.
/// It may change or be removed in a future release.
///
/// [occlusions] is FlutterOcclusion Object for occlusion or blurring
class FlutterUxConfig {
  String userAppKey;

  bool? enableIntegrationLogging;
  bool? enableMultiSessionRecord;
  bool? enableCrashHandling;
  bool? enableAutomaticScreenNameTagging;
  bool? enableNetworkLogging;
  bool? enableAdvancedGestureRecognition;
  bool? enableSmartEvents;

  /// Experimental: records screen-capture-protected content.
  /// See the class documentation.
  @experimental
  bool? enableSecureWindowCapture;

  List<FlutterUXOcclusion>? occlusions;

  FlutterUxConfig({
    required this.userAppKey,
    this.enableIntegrationLogging,
    this.enableMultiSessionRecord,
    this.enableCrashHandling,
    this.enableAutomaticScreenNameTagging,
    this.enableNetworkLogging,
    this.enableAdvancedGestureRecognition,
    this.enableSmartEvents,
    this.enableSecureWindowCapture,
    this.occlusions,
  });

  factory FlutterUxConfig.fromJson(Map<String, dynamic> json) {
    var userAppKey = json[FlutterUxConfigKeys.userAppKey];
    var config = FlutterUxConfig(userAppKey: userAppKey);
    config.enableIntegrationLogging =
        json[FlutterUxConfigKeys.enableIntegrationLogging];
    config.enableMultiSessionRecord =
        json[FlutterUxConfigKeys.enableMultiSessionRecord];
    config.enableCrashHandling = json[FlutterUxConfigKeys.enableCrashHandling];
    config.enableAutomaticScreenNameTagging =
        json[FlutterUxConfigKeys.enableAutomaticScreenNameTagging];
    config.enableNetworkLogging =
        json[FlutterUxConfigKeys.enableNetworkLogging];
    config.enableAdvancedGestureRecognition =
        json[FlutterUxConfigKeys.enableAdvancedGestureRecognition];
    config.enableSmartEvents = json[FlutterUxConfigKeys.enableSmartEvents];
    config.enableSecureWindowCapture =
        json[FlutterUxConfigKeys.enableSecureWindowCapture];
    return config;
  }

  Map<String, dynamic> toJson() {
    return {
      FlutterUxConfigKeys.userAppKey: userAppKey,
      FlutterUxConfigKeys.enableIntegrationLogging: enableIntegrationLogging,
      FlutterUxConfigKeys.enableMultiSessionRecord: enableMultiSessionRecord,
      FlutterUxConfigKeys.enableCrashHandling: enableCrashHandling,
      FlutterUxConfigKeys.enableAutomaticScreenNameTagging:
          enableAutomaticScreenNameTagging,
      FlutterUxConfigKeys.enableNetworkLogging: enableNetworkLogging,
      FlutterUxConfigKeys.enableAdvancedGestureRecognition:
          enableAdvancedGestureRecognition,
      FlutterUxConfigKeys.enableSmartEvents: enableSmartEvents,
      FlutterUxConfigKeys.enableSecureWindowCapture: enableSecureWindowCapture,
      FlutterUxConfigKeys.occlusion:
          occlusions?.map((occlusion) => occlusion.toJson()).toList()
    };
  }
}

# flutter_uxcam

UXCam session replay and product analytics for Flutter.

## Installation

Version 3.0.0 requires Flutter 3.41 or later and Dart 3.11 or later on all platforms.
Add the plugin under `dependencies` in your app's `pubspec.yaml`.

```yaml
dependencies:
  flutter_uxcam: ^3.0.0
```

### iOS setup

Set the Runner deployment target to iOS 15 or later. UXCam now uses
[Swift Package Manager](https://docs.flutter.dev/packages-and-plugins/swift-package-manager/for-app-developers)
(SwiftPM) exclusively. Other plugins can still use CocoaPods.

Flutter 3.44 and later enable SwiftPM by default. On Flutter 3.41 or if SwiftPM
was disabled, enable it in your app's existing `flutter` section.

```yaml
flutter:
  config:
    enable-swift-package-manager: true
```

Run `flutter pub get` from your app directory and rebuild the app.

## Upgrading from 2.x

- Check the Flutter and Dart versions in development and CI, including Android and web builds.
- For iOS, complete the [iOS setup](#ios-setup) before upgrading. If your app still needs
  iOS 13–14 or relies on CocoaPods for UXCam, pin `flutter_uxcam: 2.10.4` until you can migrate.
- Review your network capture settings. The [iOS SDK](https://developer.uxcam.com/docs/ios-changelog)
  now logs request metadata such as endpoints, response status and timing by default
  when the UXCam dashboard allows it. To disable this on iOS, pass
  `enableNetworkLogging: false` to `FlutterUxConfig`. The Android plugin does not
  forward this option.

## Usage

Call this function once after Flutter has initialized and the user has granted
recording permission. Pass your app key from the [UXCam dashboard](https://app.uxcam.com/).

```dart
import 'package:flutter_uxcam/flutter_uxcam.dart';

Future<bool> startUXCam(String appKey) async {
  await FlutterUxcam.optIntoSchematicRecordings();
  return FlutterUxcam.startWithConfiguration(
    FlutterUxConfig(userAppKey: appKey),
  );
}
```

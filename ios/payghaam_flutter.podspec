# payghaam_flutter 0.2.6+ is distributed through Swift Package Manager only
# (see payghaam_flutter/Package.swift).
#
# CocoaPods Trunk became read-only on 2 December 2026, so the `Payghaam` pod
# stops at 0.1.8, and this plugin needs the 0.1.9 APIs. Flutter never reads
# this file when Swift Package Manager is on: its podhelper skips any plugin
# that has a Package.swift. It exists for the app that has SPM turned off,
# where a plugin without a podspec is skipped silently. That app would build,
# lose the native plugin, and send through the HTTP fallback without APNs,
# so this stops the build and says what to do instead.
raise Pod::Informative, <<~MSG
  payghaam_flutter 0.2.6 and later require Swift Package Manager on iOS
  (Flutter 3.44 or later). CocoaPods is no longer supported.

  Turn it on:   flutter config --enable-swift-package-manager
  Or, for one app only, in its pubspec.yaml:
    flutter:
      config:
        enable-swift-package-manager: true

  To stay on CocoaPods, pin payghaam_flutter: 0.2.5
MSG

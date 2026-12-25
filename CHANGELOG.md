## 0.3.1

* Android: apps can set the notification icon. Name a one-colour drawable in
  `AndroidManifest.xml` as `com.payghaam.sdk.notification_icon`; Firebase's
  `com.google.firebase.messaging.default_notification_icon` works too. Before
  this the launcher icon was always used, which Android draws as a solid blob
  when it is full-colour. It is still the fallback. See ANDROID_SETUP.md.
* Native SDKs: Android `com.payghaam:payghaam:0.2.1`, iOS Payghaam `0.2.0`
  (Swift Package).

## 0.3.0

* In-app messages on iOS and Android. Messages designed in the dashboard show
  on top of the app when their trigger fires (app open, an event, a screen),
  with the priority, frequency and display conditions set there. Buttons can
  open a link, tag the user, track an event or ask for push permission.
  `trackScreen(name)` tells the SDK which screen the user is on, for messages
  limited to screens.
* The language set with `user.setLanguage` is no longer replaced by the
  phone's own locale on the next profile sync.
* Native SDKs: Android `com.payghaam:payghaam:0.2.0`, iOS Payghaam `0.2.0`
  (Swift Package).

## 0.2.6

* Channel registration is batched: email, SMS and push registered close
  together leave as one `POST /sdk/users`, and an unchanged value is not
  re-sent for 24 hours. Login sends its link, session ping and push token as
  one request.
* Logout hands this device's push token to the new guest straight away, and
  native adopts the anonymous id Dart rotated to instead of minting its own.
* **Breaking (iOS): Swift Package Manager only, and Flutter 3.44 or later.**
  CocoaPods Trunk became read-only on 2 December 2026, so the Payghaam iOS SDK
  this release needs (0.1.9) cannot be published there. With SPM turned off,
  `pod install` now stops and says how to turn it on, instead of leaving the
  plugin out of the app without a word. Apps on older Flutter resolve to
  0.2.5, which still installs through CocoaPods. To stay on CocoaPods, pin
  `payghaam_flutter: 0.2.5`. Upgrading from 0.2.5: run `flutter clean`, then
  `pod install` in `ios/`, so the old pod leaves the workspace (see the
  README).
* `dart run payghaam_flutter:install` links the notification service extension
  to the iOS SDK through Swift Package Manager.
* Native SDKs: Android `com.payghaam:payghaam:0.1.10`, iOS Payghaam `0.1.9`
  (Swift Package).

## 0.2.5

* Identity: `anonymousId`, language override, custom aliases, `removeEmail`,
  `removeSms`, `removeAlias`, `removeTags`, `optOut`, `optIn`, and
  `getExternalId`.
* Pin the native SDKs to the versions that are actually published: Android
  `com.payghaam:payghaam:0.1.9` and iOS Payghaam `>= 0.1.8`.

## 0.2.1

* Live Activities (iOS): plugin forwards push-wake to payghaam-ios
  (`handleRemoteNotification` → token refresh); Dart
  `PayghaamLiveActivities.refresh()` / token event streams; example
  AppDelegate `observe(DeliveryAttributes)` + local start/update/end
  method channel. CocoaPods/SPM require Payghaam iOS `>= 0.1.4`.
* Sessions: send `session_start` on cold start and when the app returns to the
  foreground after ≥30s in the background (OneSignal-style). Identify without
  that ping no longer counts as a session.
* Commit Flutter 3.47 `analysis_options` platform excludes so publish CI
  stays on a clean git tree after `flutter pub get`.

## 0.2.0

* Add `dart run payghaam_flutter:install`, an idempotent CLI that wires native
  push setup into the host Flutter app (`--android`, `--ios`, `--dry-run`,
  `--app-group=`).
* Android: applies the Google services Gradle plugin in `settings.gradle(.kts)`
  and `app/build.gradle(.kts)`, and raises minSdk / JVM target when hardcoded
  too low.
* iOS: adds Push + App Group entitlements, Background Modes, and a `PayghaamNSE`
  Notification Service Extension with `NotificationService.swift` from this
  package.
* Still manual after the CLI: place `android/app/google-services.json` from
  Firebase; add FCM / APNs credentials in the Payghaam dashboard; call
  `shareConfig` from Dart (App Group id on iOS).

## 0.1.2

* Fix: an API key/base URL change (e.g. rotating a key) wasn't picked up by
  the native iOS/Android bridge until the app process was fully killed and
  relaunched — a Flutter hot restart kept the old key bound natively,
  causing "Invalid API key" 401s. `initialize()`/`login()` now await the
  native sync instead of firing it unawaited, and the native SDKs rebind
  their client whenever the key/base URL actually changes.
* Pin Android native SDK to `com.payghaam:payghaam:0.1.7` (includes the
  hot-restart rebind fix already published on Maven Central).

## 0.1.0

* Initial release of the Payghaam Flutter SDK.
* User identification, tags, email/SMS subscriptions, and event tracking.
* Native push on iOS (APNs) and Android (FCM) via [PayghaamPushProvider].
* Pluggable [PushProvider] interface and consent gating.

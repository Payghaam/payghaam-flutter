import 'dart:async';

import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter/widgets.dart';

import 'api_bridge.dart';
import 'api_client.dart';
import 'channels.dart';
import 'config.dart';
import 'device_context.dart';
import 'native_push_provider.dart';
import 'notifications.dart';
import 'offline_queue.dart';
import 'storage.dart';
import 'user_manager.dart';

/// Entry point for the Payghaam Flutter SDK.
class Payghaam with WidgetsBindingObserver {
  Payghaam._();

  /// Singleton SDK instance. Call [initialize] once at app startup.
  static final Payghaam instance = Payghaam._();

  late PayghaamConfig _config;
  // HTTP fallback, used only where there's no native SDK to delegate to
  // (web/desktop — see api_bridge.dart). On iOS/Android every call below goes
  // through [_bridge] instead.
  late ApiClient _api;
  final ApiBridge _bridge = ApiBridge();
  late UserManager _user;
  // Batching for the HTTP fallback (web/desktop); see channels.dart.
  late FallbackChannels _fallback;
  ChannelIdentity get _channelIdentity =>
      ChannelIdentity(_externalId, _anonymousId);
  final Storage _storage = Storage();
  // Defaults to native push (iOS APNs / Android FCM). Pass a different
  // PushProvider to initialize() to override (e.g. NoopPushProvider for
  // comms-only usage with no push).
  PushProvider _push = PayghaamPushProvider();

  bool _initialized = false;
  bool _consentGiven = false;
  String? _externalId;
  late String _anonymousId;
  String? _registeredToken;
  String? _language;
  String? _pendingPushToken; // captured before login completes
  String? _pushPermission; // granted | denied | unknown
  final SessionTracker _sessions = SessionTracker();
  final List<StreamSubscription<dynamic>> _subs = [];
  Future<void>? _profileSyncFuture;
  Future<void>? _postLoginFuture;

  final StreamController<Map<String, dynamic>> _opened =
      StreamController<Map<String, dynamic>>.broadcast();

  /// How long a cold-launch tap waits for the app to subscribe to
  /// [onNotificationOpened] before the SDK decides nobody is listening and opens
  /// the deep link itself. A tap that launches the app necessarily arrives before
  /// `initialize()` returns, so without this window the fallback would always win
  /// the race against an app that does its own routing.
  static const Duration _openedHandlerGrace = Duration(milliseconds: 400);

  /// User-scoped helpers (tags, email, SMS).
  UserManager get user => _user;

  /// Stable anonymous identifier generated for this install.
  String get anonymousId => _anonymousId;

  /// Returns the current anonymous ID.
  String getAnonymousId() => _anonymousId;

  /// Returns the current external ID, or null if unauthenticated.
  String? get externalId => _externalId;

  /// Returns the current external ID, or null if unauthenticated.
  String? getExternalId() => _externalId;

  /// Returns the device push token, or null if not yet registered.
  String? get pushToken => _registeredToken;

  /// Current language override.
  String? get language => _language;

  /// Set language override.
  Future<void> setLanguage(String? language) => _user.setLanguage(language);

  /// Add custom alias label/value pair.
  Future<void> addAlias(String label, String value) =>
      _user.addAlias(label, value);

  /// Add custom aliases map.
  Future<void> addAliases(Map<String, String> aliases) =>
      _user.addAliases(aliases);

  /// Remove a custom alias.
  Future<void> removeAlias(String label) => _user.removeAlias(label);

  /// Remove multiple custom aliases.
  Future<void> removeAliases(List<String> labels) =>
      _user.removeAliases(labels);

  /// Remove a profile tag.
  Future<void> removeTag(String key) => _user.removeTag(key);

  /// Remove multiple profile tags.
  Future<void> removeTags(List<String> keys) => _user.removeTags(keys);

  /// Opt out of push notifications.
  Future<void> optOut() async {
    if (!_canSend) return;
    try {
      await _bridge.optOut();
    } on MissingPluginException {
      if (_registeredToken != null) {
        await _api.optOut(_push.subscriptionType, _registeredToken!);
      }
    }
  }

  /// Opt in to push notifications.
  Future<void> optIn() async {
    if (!_canSend) return;
    try {
      await _bridge.optIn();
    } on MissingPluginException {
      if (_registeredToken != null) {
        await _api.optIn(_push.subscriptionType, _registeredToken!);
      }
    }
  }

  /// Emits the full push payload whenever the user taps a notification — your
  /// custom `data` keys plus Payghaam's own `ek_*` keys.
  ///
  /// ```dart
  /// Payghaam.instance.onNotificationOpened.listen((payload) {
  ///   final target = payload['targetId'];
  ///   if (target is String) navigator.pushNamed('/offers/$target');
  /// });
  /// ```
  /// With no subscriber, the SDK opens `ek_url` (the campaign's deep link)
  /// itself. Subscribing suppresses that — routing becomes yours, including the
  /// deep link, available as `payload['ek_url']`.
  Stream<Map<String, dynamic>> get onNotificationOpened => _opened.stream;

  /// True after [initialize] has completed its local setup (network pings may still be in flight).
  bool get isInitialized => _initialized;

  /// Whether network calls are currently allowed (respects consent gating).
  bool get _canSend =>
      _initialized && (!_config.requireConsent || _consentGiven);

  void _reportError(Object error, String context) {
    if (_config.debug) {
      // ignore: avoid_print
      print('[Payghaam] $context: $error');
    }
    _config.onError?.call(error, context);
  }

  /// Initialize the SDK. Optionally pass a [PushProvider] (e.g. a
  /// firebase_messaging-backed implementation) to enable push registration.
  Future<void> initialize(PayghaamConfig config, {PushProvider? push}) async {
    _config = config;
    _api = ApiClient(config);
    _api.queue = OfflineQueue(_api.rawRequest);
    _fallback = FallbackChannels(_api, () => _language);
    if (push != null) _push = push;

    _externalId = await _storage.getExternalId();
    _anonymousId = await _storage.getAnonymousId();
    _language = await _storage.getLanguage();
    _user = UserManager(
      _bridge,
      _api,
      () => _externalId,
      () => _anonymousId,
      () => _canSend,
      onLanguageChanged: (lang) async {
        _language = lang;
        await _storage.setLanguage(lang);
      },
      fallback: _fallback,
    );
    _consentGiven = config.requireConsent ? await _storage.getConsent() : true;
    _initialized = true;

    // Mirror config/identity into the native bridge (see api_bridge.dart) so
    // apiIdentify/apiTrack/etc. work on iOS/Android without a separate
    // "did you call login() yet" state machine there.
    try {
      await _bridge.sync(
        apiKey: config.apiKey,
        baseUrl: config.baseUrl,
        externalId: _externalId,
        anonymousId: _anonymousId,
        language: _language,
      );
    } on MissingPluginException {
      // web/desktop — ApiClient holds config directly
    }

    _wirePushListeners();
    WidgetsBinding.instance.addObserver(this);

    try {
      final initial = await _push.getInitialNotification();
      // Not awaited: dispatch gives the app a grace window to subscribe to
      // onNotificationOpened, and initialize() must not block on that.
      if (initial != null) {
        unawaited(_dispatchOpened(initial, allowGrace: true));
      }
    } catch (e) {
      _reportError(e, 'getInitialNotification');
    }

    final freshSession = _sessions.noteForegroundResume();
    unawaited(_syncDeviceProfile(sessionStart: freshSession));
    if (freshSession) unawaited(_startInAppSession());
  }

  /// In-app messages live in the native SDK, but a wrapper owns session
  /// timing, so the native side is told when a session starts. Web and desktop
  /// have no native in-app engine yet; there this does nothing.
  Future<void> _startInAppSession() async {
    try {
      await _bridge.startInAppSession();
    } on MissingPluginException {
      // No native engine on this platform.
    } catch (e) {
      _reportError(e, 'startInAppSession');
    }
  }

  /// The screen the user is on, for in-app messages limited to screens.
  Future<void> trackScreen(String? name) async {
    try {
      await _bridge.trackScreen(name);
    } on MissingPluginException {
      // No native engine on this platform.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_onForeground());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _sessions.noteBackground();
    }
  }

  Future<void> _onForeground() async {
    // Drain anything queued while the device was offline — both the native
    // bridge's queue and the HTTP-fallback queue may have accumulated items.
    unawaited(_bridge.flushQueue());
    unawaited(_api.queue?.flush());
    if (!_canSend) return;
    if (!_sessions.noteForegroundResume()) return;
    unawaited(_syncDeviceProfile(sessionStart: true));
    unawaited(_startInAppSession());
  }

  /// One identify per call site; concurrent callers share a single in-flight request.
  Future<void> _syncDeviceProfile({bool sessionStart = false}) {
    final existing = _profileSyncFuture;
    if (existing != null) return existing;
    _profileSyncFuture =
        _doSyncDeviceProfile(sessionStart: sessionStart).whenComplete(() {
      _profileSyncFuture = null;
    });
    return _profileSyncFuture!;
  }

  Future<void> _doSyncDeviceProfile({bool sessionStart = false}) async {
    if (!_canSend) return;
    try {
      final ctx = await DeviceContext.collect(
        sessionStart: false,
        pushPermission: _pushPermission,
        languageOverride: _language,
      );
      final json = ctx.toJson();
      try {
        await _bridge.identify(deviceContext: json);
      } on MissingPluginException {
        await _fallback.identify(_channelIdentity, json);
      }
      if (sessionStart) {
        try {
          await _bridge.track(kSessionEventName);
        } on MissingPluginException {
          await _api.track(
            name: kSessionEventName,
            externalId: _externalId,
            anonymousId: _anonymousId,
          );
        }
      }
    } catch (e) {
      _reportError(e, 'syncDeviceProfile');
    }
  }

  void _wirePushListeners() {
    // onError guards keep the SDK usable on platforms without the native plugin
    // (e.g. web/desktop/tests) where the event channels aren't available.
    _subs.add(
      _push.onTokenRefresh.listen(
        (token) => _registerPushToken(token),
        onError: (e) => _reportError(e, 'onTokenRefresh'),
      ),
    );
    _subs.add(
      _push.onNotificationOpened.listen(
        (data) => unawaited(_dispatchOpened(data)),
        onError: (e) => _reportError(e, 'onNotificationOpened'),
      ),
    );
    _subs.add(
      _push.onForegroundMessage.listen(
        (data) => _reportReceiptFromData(data, 'delivered'),
        onError: (e) => _reportError(e, 'onForegroundMessage'),
      ),
    );
  }

  /// Route a notification tap: always report the receipt, then hand the payload
  /// to the app if it is listening, else fall back to opening `ek_url`.
  Future<void> _dispatchOpened(
    Map<String, dynamic> data, {
    bool allowGrace = false,
  }) async {
    _reportReceiptFromData(data, 'opened');

    if (allowGrace && !_opened.hasListener) {
      await Future<void>.delayed(_openedHandlerGrace);
    }
    if (_opened.hasListener) {
      _opened.add(data);
      return;
    }

    final url = data['ek_url'];
    if (url is! String || url.trim().isEmpty) return;
    try {
      final opened = await _push.openDeepLink(url.trim());
      if (!opened) {
        // Silently doing nothing here is the single most confusing failure in the
        // whole tap path, so say exactly what's wrong: the platform found no app
        // willing to handle the scheme.
        _reportError(
          'Nothing on the device can open "$url". Register the scheme with the OS: '
              'on Android add an <intent-filter> with android.intent.action.VIEW, '
              'category BROWSABLE/DEFAULT and your <data android:scheme="..."/> to the '
              'launcher activity in AndroidManifest.xml; on iOS add a URL Type in '
              'Info.plist (CFBundleURLSchemes).',
          'openDeepLink',
        );
      }
    } catch (e) {
      _reportError(e, 'openDeepLink');
    }
  }

  void _reportReceiptFromData(Map<String, dynamic> data, String event) {
    final messageId = data['ek_message_id'];
    if (messageId is String && messageId.isNotEmpty) {
      reportPushReceipt(messageId, event, properties: data);
    }
  }

  /// Report a push delivery/engagement receipt (delivered | opened | clicked).
  Future<void> reportPushReceipt(
    String messageId,
    String event, {
    Map<String, dynamic>? properties,
  }) async {
    if (!_canSend) return;
    try {
      try {
        await _bridge.reportReceipt(messageId, event, properties);
      } on MissingPluginException {
        await _api.reportReceipt(
          messageId: messageId,
          event: event,
          externalId: _externalId,
          properties: properties,
        );
      }
    } catch (e) {
      _reportError(e, 'reportPushReceipt');
    }
  }

  /// Identify the current user by your backend's user id (External ID).
  ///
  /// If the project has Identity Verification enabled, pass [identityHash] =
  /// HMAC-SHA256(externalId) computed **on your server** with the project secret
  /// (never ship the secret in the app).
  Future<void> login(String externalId, {String? identityHash}) async {
    _externalId = externalId;
    _api.identityHash = identityHash;
    await _storage.setExternalId(externalId);
    try {
      await _bridge.sync(
        apiKey: _config.apiKey,
        baseUrl: _config.baseUrl,
        externalId: externalId,
        identityHash: identityHash,
        anonymousId: _anonymousId,
        language: _language,
      );
    } on MissingPluginException {
      // web/desktop
    }
    if (!_canSend) return;

    // Started before the link identify, not after it: the native SDK (and the
    // fallback batcher) merge calls that arrive within one window into a single
    // identify. Awaiting the link first made login three requests — link, push
    // token, profile — instead of one. Still never blocks [login].
    final postLogin = _runPostLoginTasks();

    // Explicitly link anonymous ID with external ID on backend
    try {
      final ctx = await DeviceContext.collect(
        sessionStart: false,
        pushPermission: _pushPermission,
        languageOverride: _language,
      );
      final json = ctx.toJson();
      try {
        await _bridge.identify(deviceContext: json);
      } on MissingPluginException {
        await _fallback.identify(_channelIdentity, json);
      }
    } catch (e) {
      _reportError(e, 'loginLink');
    }

    unawaited(postLogin);
  }

  /// Best-effort push registration and one identify — never blocks [login].
  Future<void> _runPostLoginTasks() {
    final existing = _postLoginFuture;
    if (existing != null) return existing;
    _postLoginFuture = _doPostLoginTasks().whenComplete(() {
      _postLoginFuture = null;
    });
    return _postLoginFuture!;
  }

  Future<void> _doPostLoginTasks() async {
    // Concurrently, for the same reason login starts these early.
    await Future.wait([
      _syncDeviceProfile(sessionStart: _sessions.noteForegroundResume()),
      () async {
        final token = _pendingPushToken ?? await _push.getToken();
        if (token != null) await _registerPushToken(token);
      }(),
    ]);
  }

  /// Clear the current user identity on this device.
  Future<void> logout() async {
    // A pending fallback batch carries its own identity, so it still goes to
    // the user who is logging out.
    try {
      await _fallback.batcher.flush();
    } catch (_) {}
    _externalId = null;
    _api.identityHash = null;
    await _storage.setExternalId(null);
    _anonymousId = await _storage.resetAnonymousId();
    unawaited(_bridge.clearIdentity(anonymousId: _anonymousId));
  }

  /// Track a custom event (drives journeys + analytics).
  Future<void> trackEvent(
    String name, [
    Map<String, dynamic>? properties,
  ]) async {
    if (!_canSend) return;
    try {
      try {
        await _bridge.track(name, properties);
      } on MissingPluginException {
        await _api.track(
          name: name,
          externalId: _externalId,
          anonymousId: _anonymousId,
          properties: properties,
        );
      }
    } catch (e) {
      _reportError(e, 'trackEvent');
    }
  }

  /// Prompt for OS notification permission (delegates to the PushProvider) and
  /// register the resulting token if granted.
  Future<bool> requestPushPermission() async {
    final granted = await _push.requestPermission();
    _pushPermission = granted ? 'granted' : 'denied';
    if (granted) {
      unawaited(() async {
        final token = await _push.getToken();
        if (token != null) await _registerPushToken(token);
        await _syncDeviceProfile();
      }());
    } else if (_canSend) {
      unawaited(_syncDeviceProfile());
    }
    return granted;
  }

  /// Manually register a device push token (call this if you manage tokens
  /// yourself instead of via a PushProvider).
  Future<void> registerPushToken(
    String token,
    SubscriptionType platform,
  ) async {
    await _registerPushToken(token, platform: platform);
  }

  Future<void> _registerPushToken(
    String token, {
    SubscriptionType? platform,
  }) async {
    _registeredToken = token;
    if (!_canSend) return;
    try {
      final ctx = await DeviceContext.collect(
        pushPermission: _pushPermission,
        languageOverride: _language,
      );
      final type = platform ?? _push.subscriptionType;
      final deviceOs = ctx.osVersion != null
          ? '${ctx.os ?? ''} ${ctx.osVersion}'.trim()
          : ctx.os;
      try {
        await _bridge.addSubscription(
          type: type.wire,
          token: token,
          deviceModel: ctx.deviceModel,
          deviceOs: deviceOs,
          appVersion: ctx.appVersion,
        );
      } on MissingPluginException {
        await _fallback.register(_channelIdentity, {
          'type': type.wire,
          'token': token,
          if (ctx.deviceModel != null) 'deviceModel': ctx.deviceModel,
          if (deviceOs != null) 'deviceOs': deviceOs,
          if (ctx.appVersion != null) 'appVersion': ctx.appVersion,
          if (ctx.sdkVersion != null) 'sdk': ctx.sdkVersion,
        });
      }
      _pendingPushToken = null;
    } catch (e) {
      _reportError(e, 'registerPushToken');
    }
  }

  // ── Consent gating ──────────────────────────────────────────────────────────

  /// Updates whether consent is required before any network calls are made.
  void setConsentRequired(bool required) {
    _config = PayghaamConfig(
      appId: _config.appId,
      apiKey: _config.apiKey,
      baseUrl: _config.baseUrl,
      requireConsent: required,
      timeout: _config.timeout,
      debug: _config.debug,
      onError: _config.onError,
    );
  }

  /// Records user consent. When [given] is true, identification and token
  /// registration are re-run if a user is already logged in.
  Future<void> setConsentGiven(bool given) async {
    _consentGiven = given;
    await _storage.setConsent(given);
    if (given) {
      // re-run identification + token registration now that we're allowed.
      final id = _externalId;
      if (id != null) await login(id);
    }
  }

  /// Tear down listeners and the HTTP client.
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    unawaited(_opened.close());
    _api.close();
  }
}

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

const _methods = MethodChannel('payghaam/methods');
const kPayghaamSdkVersion = '0.1.0';
const kSessionEventName = 'session_start';

/// Auto-collected locale, device, and app metadata sent on identify / session pings.
class DeviceContext {
  final String? country;
  final String? language;
  final String? timezone;
  final String? os;
  final String? osVersion;
  final String? appVersion;
  final String? deviceModel;
  final String? sdkVersion;
  final String? pushPermission;
  final bool sessionStart;

  const DeviceContext({
    this.country,
    this.language,
    this.timezone,
    this.os,
    this.osVersion,
    this.appVersion,
    this.deviceModel,
    this.sdkVersion,
    this.pushPermission,
    this.sessionStart = false,
  });

  Map<String, dynamic> toJson() => {
        if (country != null) 'country': country,
        if (language != null) 'language': language,
        if (timezone != null) 'timezone': timezone,
        if (os != null) 'os': os,
        if (osVersion != null) 'osVersion': osVersion,
        if (appVersion != null) 'appVersion': appVersion,
        if (deviceModel != null) 'deviceModel': deviceModel,
        if (sdkVersion != null) 'sdkVersion': sdkVersion,
        if (pushPermission != null) 'pushPermission': pushPermission,
        if (sessionStart) 'sessionStart': true,
      };

  /// [languageOverride] is the language set with `user.setLanguage`. It wins
  /// over the device locale: every profile sync sends this context, and the
  /// phone's language here put the server back to it about a second after the
  /// user chose another one.
  static Future<DeviceContext> collect({
    bool sessionStart = false,
    String? pushPermission,
    String? languageOverride,
  }) async {
    Map<dynamic, dynamic>? native;
    try {
      native = await _methods.invokeMethod<Map<dynamic, dynamic>>(
        'getDeviceContext',
      );
    } catch (_) {
      native = null;
    }

    final locale = _readLocale();
    final fallbackOs = _fallbackOs();

    return DeviceContext(
      country: _str(native?['country']) ?? locale.countryCode,
      language: _str(languageOverride) ??
          _str(native?['language']) ??
          locale.languageCode,
      timezone: _str(native?['timezone']) ?? _fallbackTimezone(),
      os: _str(native?['os']) ?? fallbackOs,
      osVersion: _str(native?['osVersion']),
      appVersion: _str(native?['appVersion']),
      deviceModel: _str(native?['deviceModel']),
      sdkVersion: _str(native?['sdkVersion']) ?? kPayghaamSdkVersion,
      pushPermission: pushPermission,
      sessionStart: sessionStart,
    );
  }

  static String? _str(dynamic v) => v is String && v.isNotEmpty ? v : null;

  static Locale _readLocale() {
    try {
      return WidgetsBinding.instance.platformDispatcher.locale;
    } catch (_) {
      return const Locale('en');
    }
  }

  static String? _fallbackTimezone() {
    try {
      return DateTime.now().timeZoneName;
    } catch (_) {
      return null;
    }
  }

  static String _fallbackOs() {
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
        return 'iOS';
      case TargetPlatform.android:
        return 'Android';
      case TargetPlatform.macOS:
        return 'macOS';
      case TargetPlatform.windows:
        return 'Windows';
      case TargetPlatform.linux:
        return 'Linux';
      case TargetPlatform.fuchsia:
        return 'Fuchsia';
    }
  }
}

/// Decides when a foreground resume starts a new session: the first one, and
/// any that follows at least 30s in the background.
///
/// The gap is measured from when the app left the foreground, not from when
/// the session began. Measuring from the start made every resume after the
/// first 30s of use a new session, so a user who tapped a link in an in-app
/// message and came straight back saw the same message again — the session
/// reset is what clears its per-session cap.
class SessionTracker {
  SessionTracker({DateTime Function()? clock}) : _now = clock ?? DateTime.now;

  static const _gap = Duration(seconds: 30);
  final DateTime Function() _now;
  bool _started = false;
  DateTime? _backgroundedAt;

  /// The app left the foreground. Only the first call of a background spell
  /// counts: inactive and paused both arrive on the way out.
  void noteBackground() {
    if (_started) _backgroundedAt ??= _now();
  }

  bool noteForegroundResume() {
    if (!_started) {
      _started = true;
      return true;
    }
    final since = _backgroundedAt;
    // Still in the foreground: several call sites ask during one launch.
    if (since == null) return false;
    _backgroundedAt = null;
    return _now().difference(since) >= _gap;
  }
}

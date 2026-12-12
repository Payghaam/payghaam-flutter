import 'dart:async';
import 'dart:collection';

import 'api_client.dart';
import 'config.dart';

// Channel registration for the HTTP fallback (web/desktop). On iOS/Android
// every call goes through the native SDK, which batches, skips unchanged
// channels and supersedes queued registrations itself; these classes give the
// fallback the same behaviour. Mirrors payghaam-ios `IdentifyBatcher` /
// `ChannelRegistry`, so every platform sends the same request shape.

/// The user a request is for.
class ChannelIdentity {
  const ChannelIdentity(this.externalId, this.anonymousId);

  final String? externalId;
  final String anonymousId;

  /// The id the server resolves this identity to — what registrations are
  /// remembered under.
  String get key => externalId ?? 'anon:$anonymousId';

  @override
  bool operator ==(Object other) =>
      other is ChannelIdentity &&
      other.externalId == externalId &&
      other.anonymousId == anonymousId;

  @override
  int get hashCode => Object.hash(externalId, anonymousId);
}

/// Remembers which channel values were last delivered to the server, so an
/// unchanged email, phone or token is not re-registered on every call.
///
/// Only the latest value per type is kept, so a changed value is never
/// skipped: A → B sends B, and A → B → A sends A again. Entries expire after
/// [refresh], so a channel deleted server-side comes back within a day rather
/// than never. In memory: the fallback runs on web/desktop, where repeat app
/// launches are not where duplicate registrations piled up.
class ChannelRegistry {
  ChannelRegistry({
    this.refresh = const Duration(hours: 24),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final Duration refresh;
  final DateTime Function() _now;
  String? _identity;
  final Map<String, ({String token, DateTime sentAt})> _entries = {};

  bool isFresh(String identity, String type, String token) {
    if (_identity != identity) return false;
    final entry = _entries[type];
    return entry != null &&
        entry.token == token &&
        _now().difference(entry.sentAt) < refresh;
  }

  void markSent(String identity, List<Map<String, dynamic>> subscriptions) {
    if (_identity != identity) {
      _identity = identity;
      _entries.clear();
    }
    final at = _now();
    for (final sub in subscriptions) {
      final type = sub['type'];
      final token = sub['token'];
      if (type is String && token is String) {
        _entries[type] = (token: token, sentAt: at);
      }
    }
  }

  /// After a channel is removed, adding it back must reach the server even if
  /// it is the same value that was registered a minute ago.
  void forget(String identity, String type) {
    if (_identity == identity) _entries.remove(type);
  }
}

/// One identify request's worth of work for a single identity.
class IdentifyBatch {
  IdentifyBatch(this.identity);

  final ChannelIdentity identity;
  final Map<String, dynamic> deviceContext = {};

  /// Keyed by subscription type: the latest value for a type wins.
  final LinkedHashMap<String, Map<String, dynamic>> channels = LinkedHashMap();

  List<Map<String, dynamic>> get subscriptions =>
      (channels.keys.toList()..sort()).map((t) => channels[t]!).toList();

  void mergeDeviceContext(Map<String, dynamic> context) {
    context.forEach((key, value) {
      // A session start must survive the merge: overwriting it with a later
      // non-session ping would silently drop a counted session.
      deviceContext[key] = key == 'sessionStart'
          ? deviceContext[key] == true || value == true
          : value;
    });
  }
}

/// Coalesces identify calls and channel registrations made close together
/// into one `POST /sdk/users` carrying a `subscriptions` array.
///
/// The window is fixed from the first arrival, not reset by each new one, so
/// a steady trickle of calls cannot postpone the send indefinitely. A batch
/// for a different identity is sent before a new one starts.
class IdentifyBatcher {
  IdentifyBatcher(
    this._send, {
    this.window = const Duration(milliseconds: 250),
  });

  final Future<void> Function(IdentifyBatch batch) _send;
  final Duration window;
  IdentifyBatch? _batch;
  List<Completer<void>> _waiters = [];
  Timer? _timer;

  bool get hasPending => _batch != null;

  /// Stage work and complete with the request that carries it. A failure
  /// reaches every caller whose work was in it.
  Future<void> add(
    ChannelIdentity identity, {
    Map<String, dynamic>? deviceContext,
    Map<String, dynamic>? channel,
  }) async {
    await _flushIfIdentityChanged(identity);
    final waiter = Completer<void>();
    _stageNow(identity, deviceContext, channel);
    _waiters.add(waiter);
    return waiter.future;
  }

  /// Stage without waiting. Pair with [flush] to send now.
  Future<void> stage(
    ChannelIdentity identity, {
    Map<String, dynamic>? deviceContext,
    Map<String, dynamic>? channel,
  }) async {
    await _flushIfIdentityChanged(identity);
    _stageNow(identity, deviceContext, channel);
  }

  Future<void> _flushIfIdentityChanged(ChannelIdentity identity) async {
    final pending = _batch;
    if (pending != null && pending.identity != identity) {
      try {
        await flush();
      } catch (_) {
        // The callers of that batch already received the error.
      }
    }
  }

  void _stageNow(
    ChannelIdentity identity,
    Map<String, dynamic>? deviceContext,
    Map<String, dynamic>? channel,
  ) {
    final batch = _batch ??= IdentifyBatch(identity);
    if (deviceContext != null) batch.mergeDeviceContext(deviceContext);
    final type = channel?['type'];
    if (channel != null && type is String) batch.channels[type] = channel;
    _timer ??= Timer(window, () {
      _timer = null;
      unawaited(flush().catchError((Object _) {}));
    });
  }

  /// Send whatever is pending now.
  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    final batch = _batch;
    if (batch == null) return;
    // Detach before sending, so work staged during the request starts a fresh
    // batch instead of being lost when this one completes.
    _batch = null;
    final waiters = _waiters;
    _waiters = [];
    try {
      await _send(batch);
      for (final w in waiters) {
        w.complete();
      }
    } catch (e, st) {
      for (final w in waiters) {
        w.completeError(e, st);
      }
      rethrow;
    }
  }
}

/// The fallback's channel operations, shared by `Payghaam` and `UserManager`.
class FallbackChannels {
  FallbackChannels(this._api, this._language);

  final ApiClient _api;
  final String? Function() _language;
  final ChannelRegistry registry = ChannelRegistry();
  late final IdentifyBatcher batcher = IdentifyBatcher(_sendBatch);

  Future<void> _sendBatch(IdentifyBatch batch) async {
    final subscriptions = batch.subscriptions;
    final sent = await _api.identifyReporting(
      externalId: batch.identity.externalId,
      anonymousId: batch.identity.anonymousId,
      language: _language(),
      deviceContext: batch.deviceContext.isEmpty ? null : batch.deviceContext,
      subscriptions: subscriptions.isEmpty ? null : subscriptions,
    );
    // Only once the server has them: a queued request may yet be dropped.
    if (sent) registry.markSent(batch.identity.key, subscriptions);
  }

  /// Identify carrying device context, batched with nearby registrations.
  Future<void> identify(
          ChannelIdentity identity, Map<String, dynamic> context) =>
      batcher.add(identity, deviceContext: context);

  /// Register a channel: skipped when unchanged, otherwise batched.
  Future<void> register(
      ChannelIdentity identity, Map<String, dynamic> channel) async {
    final type = channel['type'] as String;
    final token = channel['token'] as String;
    if (registry.isFresh(identity.key, type, token)) return;
    await batcher.add(identity, channel: channel);
  }

  /// Remove a channel. A pending add must land first, or add-then-remove
  /// within the window would arrive as remove-then-add.
  Future<void> remove(
      ChannelIdentity identity, SubscriptionType type, String token) async {
    try {
      await batcher.flush();
    } catch (_) {
      // Reported to that batch's callers.
    }
    registry.forget(identity.key, type.wire);
    await _api.removeSubscription(
      externalId: identity.externalId,
      anonymousId: identity.anonymousId,
      type: type,
      token: token,
    );
  }
}

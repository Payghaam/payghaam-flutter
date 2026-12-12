import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';

/// Persistent offline queue for fire-and-forget SDK calls (events, tags,
/// receipts, subscriptions). Calls that fail with a retryable error (network,
/// timeout, 5xx) are parked in shared_preferences and drained FIFO on the next
/// app-resume / successful send — offline activity is no longer lost.
class OfflineQueue {
  static const _key = 'payghaam.queue.v1';
  static const _maxQueue = 200;
  static const _maxAge = Duration(days: 7);

  final Future<void> Function(
    String method,
    String path,
    Map<String, dynamic> body,
  ) _sender;
  bool _flushing = false;

  OfflineQueue(this._sender);

  /// 4xx (except 408/429) will never be accepted; everything else retries.
  static bool isRetryable(Object error) {
    if (error is PayghaamApiException) {
      return error.statusCode == 408 ||
          error.statusCode == 429 ||
          error.statusCode >= 500;
    }
    return error is SocketException ||
        error is HttpException ||
        true; // timeouts and unknown transport errors retry
  }

  // ── Channel supersession ───────────────────────────────────────────────────
  //
  // Every launch that failed to reach the server used to park another copy of
  // the same subscription, and the drain replays them back to back: one device
  // sent 14 identical registrations within a second of reconnecting. A newer
  // registration of a channel makes every older queued one for the same user
  // redundant, so it replaces them instead of joining them. Same rules as the
  // native SDKs' queues.

  static String? _nonEmpty(Object? v) => v is String && v.isNotEmpty ? v : null;

  /// The user an op is for and the channel types it registers, or null when it
  /// registers no channel. Recognises the identify body's `subscriptions`, the
  /// standalone `/subscriptions` route, and the legacy
  /// `/users/{externalId}/subscriptions` route — queues persisted by versions
  /// before 0.2.2 still hold those, and they replay after an upgrade.
  static ({String? externalId, String? anonymousId, Set<String> types})?
      channelOp(String method, String path, Map<String, dynamic> body) {
    if (method != 'POST') return null;
    final externalId = _nonEmpty(body['externalId']);
    final anonymousId = _nonEmpty(body['anonymousId']);
    final route = path.startsWith('/') ? path : '/$path';
    if (route == '/users') {
      final subs = body['subscriptions'];
      final types = <String>{
        if (subs is List)
          for (final s in subs)
            if (s is Map && _nonEmpty(s['type']) != null) s['type'] as String,
      };
      return types.isEmpty
          ? null
          : (externalId: externalId, anonymousId: anonymousId, types: types);
    }
    final type = _nonEmpty(body['type']);
    if (type == null) return null;
    if (route == '/subscriptions') {
      return (externalId: externalId, anonymousId: anonymousId, types: {type});
    }
    final parts = route.split('/').where((p) => p.isNotEmpty).toList();
    if (parts.length == 3 &&
        parts[0] == 'users' &&
        parts[2] == 'subscriptions') {
      String id;
      try {
        id = Uri.decodeComponent(parts[1]);
      } catch (_) {
        id = parts[1];
      }
      return (externalId: id, anonymousId: null, types: {type});
    }
    return null;
  }

  static bool _sameUser(
    ({String? externalId, String? anonymousId, Set<String> types}) a,
    ({String? externalId, String? anonymousId, Set<String> types}) b,
  ) {
    if (a.externalId != null && b.externalId != null) {
      return a.externalId == b.externalId;
    }
    if (a.anonymousId != null && b.anonymousId != null) {
      return a.anonymousId == b.anonymousId;
    }
    return false;
  }

  /// Fields an identify body can carry besides the user and its channels. An
  /// op whose channels were all superseded is dropped only when it carries
  /// none of these — a session ping or alias link still has to replay.
  static const _identityOnlyKeys = {
    'externalId',
    'anonymousId',
    'userId',
    'language',
    'subscriptions',
  };

  /// [ops] with every channel the new op registers removed from older ops for
  /// the same user.
  static List<Map<String, dynamic>> supersede(
    List<Map<String, dynamic>> ops,
    String method,
    String path,
    Map<String, dynamic> body,
  ) {
    final incoming = channelOp(method, path, body);
    if (incoming == null) return ops;
    final result = <Map<String, dynamic>>[];
    for (final op in ops) {
      final opBody = (op['body'] as Map?)?.cast<String, dynamic>();
      final opPath = op['path'] as String? ?? '';
      final existing = opBody == null
          ? null
          : channelOp(op['method'] as String? ?? '', opPath, opBody);
      if (existing == null || !_sameUser(existing, incoming)) {
        result.add(op);
        continue;
      }
      final route = opPath.startsWith('/') ? opPath : '/$opPath';
      if (route != '/users') {
        // Standalone or legacy route: one channel per op.
        if (!incoming.types.containsAll(existing.types)) result.add(op);
        continue;
      }
      final copy = Map<String, dynamic>.from(opBody!);
      final kept = (copy['subscriptions'] as List)
          .where((s) => s is! Map || !incoming.types.contains(s['type']))
          .toList();
      if (kept.isEmpty) {
        copy.remove('subscriptions');
        if (copy.keys.every(_identityOnlyKeys.contains)) continue;
      } else {
        copy['subscriptions'] = kept;
      }
      result.add({...op, 'body': copy});
    }
    return result;
  }

  Future<List<Map<String, dynamic>>> _load(SharedPreferences p) async {
    final raw = p.getString(_key);
    if (raw == null) return [];
    try {
      final cutoff = DateTime.now().subtract(_maxAge).millisecondsSinceEpoch;
      return (jsonDecode(raw) as List)
          .cast<Map<String, dynamic>>()
          .where((o) => (o['queuedAt'] as int? ?? 0) > cutoff)
          .toList();
    } catch (_) {
      return []; // corrupt queue: start fresh rather than wedge the SDK
    }
  }

  Future<void> _save(SharedPreferences p, List<Map<String, dynamic>> ops) =>
      p.setString(_key, jsonEncode(ops));

  Future<void> enqueue(
    String method,
    String path,
    Map<String, dynamic> body,
  ) async {
    final p = await SharedPreferences.getInstance();
    final ops = supersede(await _load(p), method, path, body);
    ops.add({
      'method': method,
      'path': path,
      'body': body,
      'queuedAt': DateTime.now().millisecondsSinceEpoch,
    });
    if (ops.length > _maxQueue) ops.removeRange(0, ops.length - _maxQueue);
    await _save(p, ops);
  }

  /// Drain FIFO. Stops at the first retryable failure (still offline); drops
  /// ops the server permanently rejects. Safe to call repeatedly.
  Future<void> flush() async {
    if (_flushing) return;
    _flushing = true;
    try {
      final p = await SharedPreferences.getInstance();
      while (true) {
        final ops = await _load(p);
        if (ops.isEmpty) return;
        final op = ops.first;
        try {
          await _sender(
            op['method'] as String,
            op['path'] as String,
            (op['body'] as Map).cast<String, dynamic>(),
          );
        } catch (e) {
          if (isRetryable(e)) return; // still offline — retry later
          // permanently rejected: fall through and drop
        }
        final after = await _load(p);
        if (after.isNotEmpty) after.removeAt(0);
        await _save(p, after);
      }
    } finally {
      _flushing = false;
    }
  }
}

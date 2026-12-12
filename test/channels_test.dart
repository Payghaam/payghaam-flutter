import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:payghaam_flutter/src/api_bridge.dart';
import 'package:payghaam_flutter/src/api_client.dart';
import 'package:payghaam_flutter/src/channels.dart';
import 'package:payghaam_flutter/src/config.dart';
import 'package:payghaam_flutter/src/offline_queue.dart';
import 'package:payghaam_flutter/src/user_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ChannelRegistry', () {
    var clock = DateTime(2027, 1, 1);
    ChannelRegistry registry() => ChannelRegistry(now: () => clock);
    List<Map<String, dynamic>> email(String token) => [
          {'type': 'EMAIL', 'token': token}
        ];

    test('skips the same value within a day', () {
      final r = registry();
      expect(r.isFresh('alice', 'EMAIL', 'a@x.com'), isFalse);
      r.markSent('alice', email('a@x.com'));
      expect(r.isFresh('alice', 'EMAIL', 'a@x.com'), isTrue);
    });

    test('sends a changed email, and switching back to an earlier one', () {
      final r = registry();
      r.markSent('alice', email('a@x.com'));
      expect(r.isFresh('alice', 'EMAIL', 'b@x.com'), isFalse);
      r.markSent('alice', email('b@x.com'));
      expect(r.isFresh('alice', 'EMAIL', 'a@x.com'), isFalse);
    });

    test('re-sends an unchanged value after a day', () {
      final r = registry();
      r.markSent('alice', email('a@x.com'));
      clock = clock.add(const Duration(hours: 24));
      expect(r.isFresh('alice', 'EMAIL', 'a@x.com'), isFalse);
    });

    test('never skips for another user; forget re-enables the same value', () {
      final r = registry();
      r.markSent('alice', email('a@x.com'));
      expect(r.isFresh('bob', 'EMAIL', 'a@x.com'), isFalse);
      r.forget('alice', 'EMAIL');
      expect(r.isFresh('alice', 'EMAIL', 'a@x.com'), isFalse);
    });
  });

  group('IdentifyBatcher', () {
    const alice = ChannelIdentity('alice', 'anon-1');
    const anon = ChannelIdentity(null, 'anon-2');

    test('merges email, SMS and push in one window into one request', () async {
      final sent = <IdentifyBatch>[];
      final b = IdentifyBatcher((batch) async => sent.add(batch),
          window: const Duration(milliseconds: 20));
      await Future.wait([
        b.add(alice, channel: {'type': 'EMAIL', 'token': 'old@x.com'}),
        b.add(alice, channel: {'type': 'EMAIL', 'token': 'a@x.com'}),
        b.add(alice, channel: {'type': 'SMS', 'token': '+1555'}),
        b.add(alice, channel: {'type': 'ANDROID_PUSH', 'token': 'tok'}),
      ]);
      expect(sent, hasLength(1));
      expect(sent.single.subscriptions.map((s) => s['type']),
          ['ANDROID_PUSH', 'EMAIL', 'SMS']);
      expect(sent.single.channels['EMAIL']!['token'], 'a@x.com');
    });

    test('keeps a session start when a later identify in the window has none',
        () async {
      final sent = <IdentifyBatch>[];
      final b = IdentifyBatcher((batch) async => sent.add(batch),
          window: const Duration(milliseconds: 20));
      await Future.wait([
        b.add(alice, deviceContext: {'sessionStart': true, 'os': 'web'}),
        b.add(alice, deviceContext: {'language': 'en'}),
      ]);
      expect(sent.single.deviceContext,
          {'sessionStart': true, 'os': 'web', 'language': 'en'});
    });

    test("sends a different user's pending batch first", () async {
      final sent = <IdentifyBatch>[];
      final b = IdentifyBatcher((batch) async => sent.add(batch),
          window: const Duration(milliseconds: 20));
      await b.stage(alice, channel: {'type': 'EMAIL', 'token': 'a'});
      await b.add(anon, channel: {'type': 'EMAIL', 'token': 'b'});
      expect(sent.map((s) => s.identity), [alice, anon]);
    });

    test('a failure reaches every caller in the batch', () async {
      final b = IdentifyBatcher(
          (_) async => throw PayghaamApiException(400, 'bad'),
          window: const Duration(milliseconds: 20));
      final results = await Future.wait([
        b.add(alice, channel: {'type': 'EMAIL', 'token': 'x'}).then((_) => 'ok',
            onError: (_) => 'err'),
        b.add(alice, channel: {'type': 'SMS', 'token': 'y'}).then((_) => 'ok',
            onError: (_) => 'err'),
      ]);
      expect(results, ['err', 'err']);
    });
  });

  group('OfflineQueue.supersede', () {
    Map<String, dynamic> op(String path, Map<String, dynamic> body,
            [String method = 'POST']) =>
        {'method': method, 'path': path, 'body': body, 'queuedAt': 1};

    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('collapses repeated registrations to one (the 14-request burst)',
        () async {
      final q = OfflineQueue((_, __, ___) async => throw Exception('offline'));
      for (var i = 0; i < 14; i++) {
        await q.enqueue('POST', '/subscriptions',
            {'externalId': 'alice', 'type': 'ANDROID_PUSH', 'token': 'tok'});
      }
      final raw = (await SharedPreferences.getInstance())
          .getString('payghaam.queue.v1')!;
      expect(jsonDecode(raw) as List, hasLength(1));
    });

    test('supersedes legacy-path ops left by older SDK versions', () {
      final legacy = op('/users/alice%40x.com/subscriptions',
          {'type': 'ANDROID_PUSH', 'token': 'old'});
      final result = OfflineQueue.supersede(
          [legacy, legacy],
          'POST',
          '/users',
          {
            'externalId': 'alice@x.com',
            'subscriptions': [
              {'type': 'ANDROID_PUSH', 'token': 'new'}
            ],
          });
      expect(result, isEmpty);
    });

    test('keeps a queued session ping, minus the superseded channel', () {
      final ping = op('/users', {
        'externalId': 'alice',
        'sessionStart': true,
        'subscriptions': [
          {'type': 'ANDROID_PUSH', 'token': 'tok'},
          {'type': 'EMAIL', 'token': 'a@x.com'},
        ],
      });
      final result = OfflineQueue.supersede(
          [ping],
          'POST',
          '/users',
          {
            'externalId': 'alice',
            'subscriptions': [
              {'type': 'ANDROID_PUSH', 'token': 'tok'}
            ],
          });
      expect(result.single['body'], {
        'externalId': 'alice',
        'sessionStart': true,
        'subscriptions': [
          {'type': 'EMAIL', 'token': 'a@x.com'}
        ],
      });
    });

    test('leaves other users, other types and non-channel ops alone', () {
      final ops = [
        op('/subscriptions',
            {'externalId': 'bob', 'type': 'EMAIL', 'token': 'b'}),
        op('/subscriptions',
            {'externalId': 'alice', 'type': 'SMS', 'token': '+1'}),
        op('/events', {'externalId': 'alice', 'name': 'purchase'}),
        op('/tags', {'externalId': 'alice', 'tags': {}}, 'PUT'),
        op('/subscriptions/remove',
            {'externalId': 'alice', 'type': 'EMAIL', 'token': 'a'}),
      ];
      final result = OfflineQueue.supersede(ops, 'POST', '/subscriptions',
          {'externalId': 'alice', 'type': 'EMAIL', 'token': 'a'});
      expect(result, hasLength(5));
    });
  });

  group('fallback (web/desktop) channel registration on the wire', () {
    late List<http.Request> requests;
    late int status;
    late UserManager user;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      requests = [];
      status = 202;
      final api = ApiClient(
        PayghaamConfig(
            appId: 'app',
            apiKey: 'ek_client_test',
            baseUrl: 'https://api.test'),
        client: MockClient((request) async {
          requests.add(request);
          return http.Response('{}', status);
        }),
      );
      // No native plugin under test: every bridge call throws
      // MissingPluginException, which is exactly the web/desktop path.
      user = UserManager(
          ApiBridge(), api, () => 'alice', () => 'anon-1', () => true);
    });

    String route(http.Request r) => r.url.path.replaceFirst('/api/sdk', '');

    test('email and SMS added together are one identify', () async {
      await Future.wait(
          [user.addEmail('a@x.com'), user.addSms('+15550001111')]);
      expect(requests.map(route), ['/users']);
      expect(jsonDecode(requests.single.body)['subscriptions'], [
        {'type': 'EMAIL', 'token': 'a@x.com'},
        {'type': 'SMS', 'token': '+15550001111'},
      ]);
    });

    test('an unchanged email sends nothing; a changed one is sent', () async {
      await user.addEmail('a@x.com');
      await user.addEmail('a@x.com');
      expect(requests, hasLength(1));
      await user.addEmail('b@x.com');
      expect(requests, hasLength(2));
    });

    test('re-adding a removed email reaches the server', () async {
      await user.addEmail('a@x.com');
      await user.removeEmail('a@x.com');
      await user.addEmail('a@x.com');
      expect(
          requests.map(route), ['/users', '/subscriptions/remove', '/users']);
    });

    test('a rejected registration still throws to the caller', () async {
      status = 400;
      await expectLater(
          user.addEmail('nope'), throwsA(isA<PayghaamApiException>()));
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:payghaam_flutter/src/device_context.dart';

void main() {
  late DateTime now;
  SessionTracker tracker() => SessionTracker(clock: () => now);

  setUp(() => now = DateTime(2026, 12, 18, 12));

  test('first resume is a new session', () {
    expect(tracker().noteForegroundResume(), isTrue);
  });

  test('asking again without leaving the foreground is the same session', () {
    final sessions = tracker();
    expect(sessions.noteForegroundResume(), isTrue);
    now = now.add(const Duration(minutes: 10));
    expect(sessions.noteForegroundResume(), isFalse);
  });

  // The regression: a long first session made a quick trip to the browser
  // count as a new session, re-showing a capped in-app message.
  test('a short background after a long session is the same session', () {
    final sessions = tracker();
    sessions.noteForegroundResume();
    now = now.add(const Duration(minutes: 25));
    sessions.noteBackground();
    now = now.add(const Duration(seconds: 9));
    expect(sessions.noteForegroundResume(), isFalse);
  });

  test('30s or more in the background is a new session', () {
    final sessions = tracker();
    sessions.noteForegroundResume();
    sessions.noteBackground();
    now = now.add(const Duration(seconds: 30));
    expect(sessions.noteForegroundResume(), isTrue);
  });

  test('the gap counts from the first background signal', () {
    final sessions = tracker();
    sessions.noteForegroundResume();
    sessions.noteBackground();
    now = now.add(const Duration(seconds: 20));
    sessions.noteBackground();
    now = now.add(const Duration(seconds: 15));
    expect(sessions.noteForegroundResume(), isTrue);
  });
}

import 'package:caldav_free/data/focus/focus_store.dart';
import 'package:caldav_free/data/focus/focus_timer_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the app-scoped timer starts, pauses and resets', () async {
    final timer = FocusTimerController(FocusStore.inMemory());
    addTearDown(timer.dispose);

    expect(timer.running, isFalse);
    expect(timer.remaining, 25 * 60);
    expect(timer.hasStarted, isFalse);

    timer.start();
    expect(timer.running, isTrue);
    expect(timer.hasStarted, isTrue);
    expect(timer.remaining, 25 * 60);

    timer.pause();
    expect(timer.running, isFalse);
    expect(timer.hasStarted, isTrue);

    timer.start();
    expect(timer.running, isTrue);
    timer.reset();
    expect(timer.running, isFalse);
    expect(timer.hasStarted, isFalse);
    expect(timer.remaining, 25 * 60);
  });

  test('duration changes are ignored while running', () {
    final timer = FocusTimerController(FocusStore.inMemory());
    addTearDown(timer.dispose);

    timer.setMinutes(45);
    expect(timer.minutes, 45);
    expect(timer.remaining, 45 * 60);

    timer.start();
    timer.setMinutes(60);
    expect(timer.minutes, 45);
  });

  test('only one timer drives a shared store instance', () async {
    final store = FocusStore.inMemory();
    final timer = FocusTimerController(store);
    addTearDown(timer.dispose);

    expect(timer.minutes, FocusTimerController.durations.first);
    expect(timer.remaining, FocusTimerController.durations.first * 60);
  });
}

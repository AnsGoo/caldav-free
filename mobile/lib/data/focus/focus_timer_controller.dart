import 'dart:async';

import 'package:flutter/foundation.dart';

import 'focus_store.dart';

/// App-scoped pomodoro timer state, shared by the full focus page and the
/// desktop widget. Keeping it outside either page lets the countdown keep
/// running while the user switches between the two window shapes.
class FocusTimerController extends ChangeNotifier {
  FocusTimerController(this._store);

  final FocusStore _store;

  static const durations = [25, 45, 60];

  int _minutes = durations.first;
  int _remaining = durations.first * 60;
  bool _running = false;
  DateTime? _startedAt;
  DateTime? _deadline;
  Timer? _ticker;

  /// Fired after a completed session has been recorded, for UI feedback.
  VoidCallback? onCompleted;

  int get minutes => _minutes;
  int get remaining => _remaining;
  bool get running => _running;
  DateTime? get startedAt => _startedAt;
  bool get hasStarted => _startedAt != null;

  void setMinutes(int value) {
    if (_running || !durations.contains(value)) return;
    _minutes = value;
    _remaining = value * 60;
    _startedAt = null;
    notifyListeners();
  }

  void start() {
    if (_running) return;
    final now = DateTime.now();
    _startedAt ??= now;
    _deadline = now.add(Duration(seconds: _remaining));
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    _running = true;
    notifyListeners();
  }

  void pause() {
    if (!_running) return;
    _ticker?.cancel();
    _ticker = null;
    final deadline = _deadline;
    if (deadline != null) {
      final left = deadline.difference(DateTime.now()).inSeconds;
      _remaining = left < 0 ? 0 : left;
    }
    _running = false;
    notifyListeners();
  }

  void reset() {
    _ticker?.cancel();
    _ticker = null;
    _running = false;
    _startedAt = null;
    _deadline = null;
    _remaining = _minutes * 60;
    notifyListeners();
  }

  void _tick() {
    final deadline = _deadline;
    if (deadline == null) return;
    final left = deadline.difference(DateTime.now()).inSeconds;
    if (left <= 0) {
      unawaited(_complete());
      return;
    }
    _remaining = left;
    notifyListeners();
  }

  Future<void> _complete() async {
    _ticker?.cancel();
    _ticker = null;
    final started = _startedAt ?? DateTime.now();
    final ended = DateTime.now();
    final seconds = _minutes * 60;
    _running = false;
    _remaining = _minutes * 60;
    _startedAt = null;
    _deadline = null;
    notifyListeners();
    try {
      await _store.saveSession(
        startedAt: started,
        endedAt: ended,
        durationSeconds: seconds,
      );
      onCompleted?.call();
    } catch (error, stack) {
      debugPrint('专注记录本地保存失败: $error\n$stack');
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}

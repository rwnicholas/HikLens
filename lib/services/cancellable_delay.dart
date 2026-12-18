import 'dart:async';

/// A cancellable async sleep helper that cancels its underlying [Timer]
/// immediately when [cancel] is called, preventing dangling timers on stop/dispose.
class CancellableDelay {
  Timer? _timer;
  Completer<void>? _completer;
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void reset() {
    cancel();
    _cancelled = false;
  }

  Future<void> wait(Duration duration) async {
    if (_cancelled) return;
    _timer?.cancel();
    if (_completer != null && !_completer!.isCompleted) {
      _completer!.complete();
    }
    final completer = Completer<void>();
    _completer = completer;
    _timer = Timer(duration, () {
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    await completer.future;
    if (identical(_completer, completer)) {
      _timer = null;
      _completer = null;
    }
  }

  void cancel() {
    _cancelled = true;
    _timer?.cancel();
    _timer = null;
    if (_completer != null && !_completer!.isCompleted) {
      _completer!.complete();
    }
    _completer = null;
  }
}

import 'dart:async';

/// Identifies the signed-in lifetime of an academic request, including guest use.
/// A response started before logout must never reach a page or its cache.
class AcademicSession {
  AcademicSession() : _startedAt = _generation;

  final int _startedAt;
  static int _generation = 0;
  static bool _clearing = false;
  static final _writes = <Future<void>>{};

  bool get isCurrent => !_clearing && _startedAt == _generation;

  void check() {
    if (!isCurrent) throw StateError('教务账号已退出，请重新打开页面');
  }

  Future<T> run<T>(Future<T> Function() operation) async {
    check();
    final result = await operation();
    check();
    return result;
  }

  /// Only local I/O is drained on logout. A slow school server never holds it up.
  static Future<T> write<T>(Future<T> Function() operation) async {
    AcademicSession().check();
    final done = Completer<void>();
    _writes.add(done.future);
    try {
      return await operation();
    } finally {
      _writes.remove(done.future);
      done.complete();
    }
  }

  static Future<T> duringLogout<T>(Future<T> Function() clear) async {
    if (_clearing) throw StateError('正在退出教务账号');
    _clearing = true;
    _generation++;
    try {
      await Future.wait(_writes.toList());
      return await clear();
    } finally {
      // Operations created during cleanup also belong to the expired lifetime.
      _generation++;
      _clearing = false;
    }
  }
}

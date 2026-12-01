import 'dart:async';

/// Keeps work for one account alive until it has finished before changing it.
///
/// Nested operations (including unawaited syncs) hold their own lease. A delayed
/// callback cannot start new work after its lease has ended or the account has
/// changed.
class AccountOperationGate {
  static final instance = AccountOperationGate();

  final Object _zoneKey = Object();
  final Set<_AccountOperation> _operations = {};
  Completer<void>? _drained;
  bool _isTransitioning = false;
  int _generation = 0;

  bool get isTransitioning => _isTransitioning;
  int get generation => _generation;

  bool get canRun {
    final parent = Zone.current[_zoneKey] as _AccountOperation?;
    if (parent != null) {
      return parent.active && parent.generation == _generation;
    }
    return !_isTransitioning;
  }

  Future<T> run<T>(Future<T> Function() action) {
    if (!canRun) {
      return Future.error(
        StateError('The account changed or is being changed.'),
      );
    }
    final operation = _AccountOperation(_generation);
    _operations.add(operation);
    return runZoned(() async {
      try {
        return await action();
      } finally {
        operation.active = false;
        _operations.remove(operation);
        if (_operations.isEmpty) {
          _drained?.complete();
          _drained = null;
        }
      }
    }, zoneValues: {_zoneKey: operation});
  }

  Future<T> transition<T>(Future<T> Function() action) async {
    if (_isTransitioning) {
      throw StateError('An account change is already in progress.');
    }
    final parent = Zone.current[_zoneKey] as _AccountOperation?;
    if (parent != null) {
      throw StateError('An account change cannot run inside account work.');
    }
    _isTransitioning = true;
    try {
      if (_operations.isNotEmpty) {
        _drained = Completer<void>();
        await _drained!.future;
      }
      _generation++;
      return await action();
    } finally {
      _isTransitioning = false;
    }
  }
}

class _AccountOperation {
  _AccountOperation(this.generation);

  final int generation;
  bool active = true;
}

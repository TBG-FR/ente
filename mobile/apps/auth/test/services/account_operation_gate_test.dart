import 'dart:async';

import 'package:ente_auth/services/account_operation_gate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'a transition drains work and blocks new independent operations',
    () async {
      final gate = AccountOperationGate();
      final release = Completer<void>();
      final events = <String>[];
      final running = gate.run(() async {
        events.add('work');
        await release.future;
        events.add('finished');
      });
      final switching = gate.transition(() async {
        events.add('switch');
        expect(gate.generation, 1);
        expect(gate.isTransitioning, isTrue);
      });

      expect(gate.isTransitioning, isTrue);
      await expectLater(gate.run(() async {}), throwsStateError);
      expect(events, ['work']);
      release.complete();
      await Future.wait([running, switching]);
      expect(events, ['work', 'finished', 'switch']);
      expect(gate.isTransitioning, isFalse);
      expect(await gate.run(() async => 'next account'), 'next account');
    },
  );

  test('draining work may finish a nested operation', () async {
    final gate = AccountOperationGate();
    final release = Completer<void>();
    final events = <String>[];
    final running = gate.run(() async {
      await release.future;
      await gate.run(() async => events.add('nested'));
      events.add('parent');
    });
    final switching = gate.transition(() async => events.add('switch'));
    release.complete();
    await Future.wait([running, switching]);
    expect(events, ['nested', 'parent', 'switch']);
  });

  test(
    'an unawaited child holds its own lease after its parent finishes',
    () async {
      final gate = AccountOperationGate();
      final release = Completer<void>();
      final events = <String>[];
      late Future<void> child;
      await gate.run(() async {
        child = gate.run(() async {
          await release.future;
          await gate.run(() async => events.add('child'));
        });
      });

      final switching = gate.transition(() async => events.add('switch'));
      expect(events, isEmpty);
      release.complete();
      await Future.wait([child, switching]);
      expect(events, ['child', 'switch']);
    },
  );

  test(
    'callbacks from a completed lease cannot start work on another account',
    () async {
      final gate = AccountOperationGate();
      final release = Completer<void>();
      late Future<void> lateWork;
      await gate.run(() async {
        lateWork = release.future.then((_) => gate.run(() async {}));
      });
      final rejected = expectLater(lateWork, throwsStateError);
      await gate.transition(() async {});
      release.complete();
      await rejected;
    },
  );

  test(
    'failed work releases its lease and a failed transition unlocks the gate',
    () async {
      final gate = AccountOperationGate();
      final release = Completer<void>();
      final running = gate.run<void>(() async {
        await release.future;
        throw StateError('work failed');
      });
      final workError = expectLater(running, throwsStateError);
      final switching = gate.transition<void>(() async {
        throw StateError('switch failed');
      });
      final switchError = expectLater(switching, throwsStateError);
      release.complete();
      await Future.wait([workError, switchError]);
      expect(gate.isTransitioning, isFalse);
      expect(await gate.run(() async => 42), 42);
    },
  );

  test('overlapping transitions cannot interleave their mutations', () async {
    final gate = AccountOperationGate();
    final release = Completer<void>();
    final first = gate.transition(() => release.future);
    await expectLater(gate.transition(() async {}), throwsStateError);
    release.complete();
    await first;
    expect(gate.generation, 1);
  });

  test(
    'a transition inside account work fails instead of deadlocking',
    () async {
      final gate = AccountOperationGate();
      await expectLater(
        gate.run(() => gate.transition(() async {})),
        throwsStateError,
      );
      expect(gate.isTransitioning, isFalse);
      await gate.transition(() async {});
    },
  );
}

import 'dart:async';
import 'dart:io';

import 'package:ente_accounts/services/user_service.dart';
import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/services/account_operation_gate.dart';
import 'package:ente_auth/services/accounts/account_store.dart';
import 'package:ente_auth/services/authenticated_session.dart';
import 'package:ente_auth/services/authenticator_service.dart';
import 'package:ente_auth/services/billing_service.dart';
import 'package:ente_auth/services/watch/service.dart';
import 'package:ente_auth/store/authenticator_db.dart';
import 'package:ente_auth/store/code_display_store.dart';
import 'package:ente_auth/store/code_store.dart';
import 'package:ente_auth/store/offline_authenticator_db.dart';
import 'package:ente_network/network.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

/// Changes only the active vault. Existing services keep their single-account
/// contract; no background sync runs on behalf of inactive accounts.
class AccountService extends ChangeNotifier {
  AccountService._();

  static final instance = AccountService._();
  final _store = AccountStore.instance;
  final _config = Configuration.instance;
  final _gate = AccountOperationGate.instance;
  final _logger = Logger('AccountService');
  bool _isSwitching = false;
  bool _finishingAdd = false;
  Object? _lastError;
  late Zone _applicationZone;

  bool get isSwitching => _isSwitching;
  int get generation => _gate.generation;
  Object? get lastError => _lastError;

  void clearError() {
    _lastError = null;
    notifyListeners();
  }

  Future<void> init() async {
    _applicationZone = Zone.current;
    _config.onLogout = _logout;
    _config.onAccountReady = _scheduleCompleteAdd;
    await _completeAddIfReady();
  }

  Future<void> switchAccount(String id) async {
    if (id == _store.activeAccountId) return;
    if (!_store.accounts.any((account) => account.id == id)) {
      throw StateError('Account is not saved on this device');
    }
    final abandoned = _store.hasPendingAccount ? _store.activeAccountId : null;
    await _change(
      () => _store.activate(id, finishAdding: true),
      requireConfigured: true,
      discardId: abandoned,
    );
  }

  Future<void> beginAddAccount() async {
    if (_store.hasPendingAccount) return;
    final endpoint = _config.getHttpEndpoint();
    await _change(() async {
      await _store.beginAdd(endpoint);
    });
  }

  Future<void> cancelAddAccount() async {
    final previous = _store.pendingPreviousAccountId;
    if (previous == null) return;
    final abandoned = _store.activeAccountId;
    await _change(
      () => _store.activate(previous, finishAdding: true),
      discardId: abandoned,
    );
  }

  void _scheduleCompleteAdd() {
    // Login may be holding an account lease. The transition must be requested
    // outside that lease, then wait for the full login operation to finish.
    _applicationZone.run(() {
      unawaited(
        _completeAddIfReady().catchError((Object error, StackTrace stack) {
          _logger.severe('Could not finish adding account', error, stack);
        }),
      );
    });
  }

  Future<void> _completeAddIfReady() async {
    if (_finishingAdd ||
        _isSwitching ||
        !_store.hasPendingAccount ||
        !_config.hasConfiguredAccount() ||
        _config.getKeyAttributes() == null) {
      return;
    }
    _finishingAdd = true;
    try {
      final candidate = _store.activeAccountId;
      final matching = _store.accounts.where(
        (account) =>
            account.id != candidate &&
            account.userId == _config.getUserID() &&
            account.endpoint == _config.getHttpEndpoint(),
      );
      if (matching.isNotEmpty) {
        // Reuse the existing local vault, including any unsynced edits.
        final existing = matching.first.id;
        await _change(
          () async {
            await _config.refreshSavedAccountCredentials(existing);
            await _store.activate(existing, finishAdding: true);
          },
          requireConfigured: true,
          discardId: candidate,
        );
      } else {
        _isSwitching = true;
        notifyListeners();
        try {
          await _gate.run(() => _store.completeAdd());
        } finally {
          _isSwitching = false;
          notifyListeners();
        }
      }
    } finally {
      _finishingAdd = false;
    }
  }

  Future<void> _change(
    Future<void> Function() select, {
    bool requireConfigured = false,
    String? discardId,
  }) async {
    if (_isSwitching) {
      throw StateError('An account change is already in progress');
    }
    _lastError = null;
    _isSwitching = true;
    notifyListeners();
    try {
      await _gate.transition(() async {
        final previous = _store.activeAccountId;
        final previousPending = _store.pendingPreviousAccountId;
        await _prepareChange();
        try {
          await select();
          await _loadSelectedAccount();
          if (requireConfigured && !_config.hasConfiguredAccount()) {
            throw StateError('The saved account could not be unlocked');
          }
        } catch (_) {
          // A failed secure-storage read or preference write must leave the
          // previous account selected, never a mixture of two accounts.
          await _store.restoreSelection(previous, previousPending);
          await _loadSelectedAccount();
          rethrow;
        }
        if (discardId != null) await _discard(discardId);
      });
    } catch (error) {
      _lastError = error;
      rethrow;
    } finally {
      _isSwitching = false;
      notifyListeners();
      WatchService.scheduleRefresh();
      if (_config.hasConfiguredAccount()) {
        unawaited(AuthenticatorService.instance.onlineSync());
      }
    }
  }

  Future<void> _prepareChange() async {
    await WatchService.clearBeforeLogout();
    clearAuthenticatedSession();
    await AuthenticatorDB.instance.close();
    await OfflineAuthenticatorDB.instance.close();
    CodeStore.instance.clearCache();
    CodeDisplayStore.instance.clearSelection();
    BillingService.instance.clearCache();
    final temporary = Directory(_config.getTempDirectory());
    if (await temporary.exists()) await temporary.delete(recursive: true);
    await temporary.create(recursive: true);
  }

  Future<void> _loadSelectedAccount() async {
    await _config.init([AuthenticatorDB.instance]);
    UserService.instance.resetAccountState();
    Network.instance.enteDio.options.baseUrl = _config.getHttpEndpoint();
  }

  Future<void> _logout(bool autoLogout) async {
    if (_isSwitching) {
      throw StateError('An account change is already in progress');
    }
    _lastError = null;
    _isSwitching = true;
    notifyListeners();
    try {
      await _gate.transition(() async {
        await _prepareChange();
        await _config.logoutCurrentAccount(autoLogout: autoLogout);
        UserService.instance.resetAccountState();
      });
    } catch (error) {
      _lastError = error;
      rethrow;
    } finally {
      _isSwitching = false;
      notifyListeners();
    }
  }

  Future<void> _discard(String id) async {
    // Cleanup is intentionally after successful activation; failures cannot
    // cause a rollback into a partially erased, abandoned login.
    await AuthenticatorDB.forAccount(id).clearTable();
    await AuthenticatorDB.forAccount(id).close();
    await OfflineAuthenticatorDB.forAccount(id).clearTable();
    await OfflineAuthenticatorDB.forAccount(id).close();
    await _config.discardAccountStorage(id);
    await _store.remove(id);
    notifyListeners();
  }
}

import 'dart:async';
import 'dart:typed_data';

import 'package:ente_account_settings/account_settings.dart';
import 'package:ente_accounts/services/user_service.dart';
import 'package:ente_auth/services/account_operation_gate.dart';
import 'package:ente_auth/services/accounts/account_store.dart';
import 'package:ente_auth/services/authenticated_session.dart';
import 'package:ente_auth/services/watch/service.dart';
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/account_deletion.dart'
    as account_deletion;
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/active_sessions.dart'
    as active_sessions;
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/recovery.dart'
    as recovery;
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/security.dart'
    as security;
import 'package:ente_base/models/accounts.dart' show accountsKeyAttributes;
import 'package:ente_base/models/database.dart';
import 'package:ente_base/models/key_attributes.dart';
import 'package:ente_configuration/base_configuration.dart';
import 'package:ente_crypto_api/ente_crypto_api.dart';
import 'package:ente_lock_screen/lock_screen_host.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class Configuration extends BaseConfiguration
    implements LockScreenHost, AccountSettingsHost {
  Configuration._privateConstructor();

  static final Configuration instance = Configuration._privateConstructor();
  @override
  EnteAppIdentity get appIdentity => const EnteAppIdentity(
    app: "auth",
    clientPackageName: "io.ente.auth",
    passkeyRedirectUrl: "enteauth://passkey",
    referralSourcePrefix: "auth",
  );

  static const authSecretKeyKey = "auth_secret_key";
  static const offlineAuthSecretKey = "offline_auth_secret_key";
  static const hasOptedForOfflineModeKey = "has_opted_for_offline_mode";
  static const autoBackupPasswordKey = "autoBackupPassword";

  String get accountId => AccountStore.instance.activeAccountId;

  @override
  String accountStorageKey(String key) =>
      AccountStore.storageKeyFor(accountId, key);

  @override
  int get accountSessionGeneration => AccountOperationGate.instance.generation;

  @override
  Future<T> withAccountOperation<T>(Future<T> Function() operation) =>
      AccountOperationGate.instance.run(operation);

  /// Installed by the account coordinator after startup. Boot-time recovery
  /// still works before the rest of the app has been initialized.
  Future<void> Function(bool autoLogout)? onLogout;
  VoidCallback? onAccountReady;

  @override
  Future<void> setToken(String token) async {
    await super.setToken(token);
    onAccountReady?.call();
  }

  @override
  Future<void> setKeyAttributes(KeyAttributes attributes) async {
    await super.setKeyAttributes(attributes);
    onAccountReady?.call();
  }

  static const accountPreferenceKeys = [
    ...BaseConfiguration.accountPreferenceKeys,
    hasOptedForOfflineModeKey,
    'lastEntitySyncTime',
    'lastSelectedTag',
    'tagOrder',
    'local_time_offset',
    UserService.keyUserDetails,
    UserService.keyHasEnabledTwoFactor,
    UserService.kIsEmailMFAEnabled,
    UserService.kReferralSource,
    'isAutoBackupEnabled',
    'autoBackupPath',
    'autoBackupTreeUri',
    'autoBackupIosBookmark',
    'hasConfiguredBackupLocation',
    'lastBackupDay',
  ];

  bool get hasOtherSavedAccounts =>
      AccountStore.instance.accounts.any((account) => account.id != accountId);

  late SharedPreferences _preferences;
  String? _authSecretKey;
  String? _offlineAuthKey;
  late FlutterSecureStorage _secureStorage;

  @override
  Future<void> init(List<EnteBaseDatabase> dbs) async {
    await AccountStore.instance.init();
    _preferences = await SharedPreferences.getInstance();
    _authSecretKey = null;
    _offlineAuthKey = null;
    _secureStorage = const FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
      ),
    );
    await super.init(dbs);
    if (!isLoggedIn() &&
        !hasOptedForOfflineMode() &&
        !hasOtherSavedAccounts &&
        !AccountStore.instance.hasPendingAccount) {
      for (final key in lockScreenSecureStorageKeys) {
        await _secureStorage.delete(key: key);
      }
      await _preferences.remove(LockScreenSettings.keyAppLockSet);
      await _preferences.remove(LockScreenSettings.keyShouldShowLockScreen);
      await _preferences.remove(LockScreenSettings.keyInvalidAttempts);
      await _preferences.remove(LockScreenSettings.lastInvalidAttemptTime);
    }
    sqfliteFfiInit();
    await _initOfflineAccount();
    await _initOnlineAccount();
  }

  Future<void> _initOfflineAccount() async {
    _offlineAuthKey = await _secureStorage.read(
      key: accountStorageKey(offlineAuthSecretKey),
    );
  }

  Future<void> _initOnlineAccount() async {
    if (hasConfiguredAccount()) {
      _authSecretKey = await _secureStorage.read(
        key: accountStorageKey(authSecretKeyKey),
      );
    }
  }

  @override
  // This includes both base keys (key, secretKey) and auth-specific keys.
  List<String> get secureStorageKeys => [
    ...BaseConfiguration.accountSecureStorageKeys,
    authSecretKeyKey,
    // Note: offlineAuthSecretKey is intentionally not included here
    // as it persists across logouts for offline mode
  ];

  @override
  List<String> get lockScreenSecureStorageKeys =>
      hasOtherSavedAccounts || AccountStore.instance.hasPendingAccount
      ? const []
      : [
          LockScreenSettings.saltKey,
          LockScreenSettings.pin,
          LockScreenSettings.password,
        ];

  @override
  Future<AccountDeletionSummary?> getDeletionSummary() => withAccountOperation(
    () => account_deletion.getDeletionSummary(session: authenticatedSession()),
  );

  @override
  Future<String> getDeleteChallenge() => withAccountOperation(
    () => account_deletion.getDeleteChallenge(session: authenticatedSession()),
  );

  @override
  Future<void> deleteAccount({
    required String encryptedChallenge,
    required String reason,
    String? feedback,
  }) => withAccountOperation(
    () => account_deletion.deleteAccount(
      session: authenticatedSession(),
      encryptedChallenge: encryptedChallenge,
      reason: reason,
      feedback: feedback,
    ),
  );

  @override
  Future<void> logoutLocally() => logout();

  @override
  Future<List<ActiveSession>> listActiveSessions() => withAccountOperation(
    () => active_sessions.listActiveSessions(session: authenticatedSession()),
  );

  @override
  Future<void> revokeActiveSession(String id) => withAccountOperation(
    () => active_sessions.revokeActiveSession(
      session: authenticatedSession(),
      id: id,
    ),
  );

  @override
  Future<void> logoutThisDevice(BuildContext context) =>
      UserService.instance.logout(context);

  @override
  Future<void> setEmailMfa(bool enabled) => withAccountOperation(() async {
    await security.setEmailMfa(
      session: authenticatedSession(),
      enabled: enabled,
    );
    await UserService.instance.setEmailMFAStatus(enabled);
  });

  @override
  Future<void> setupSrp(String password) => withAccountOperation(
    () => security.setupSrp(
      session: authenticatedSession(),
      password: password,
      keyAttributes: accountsKeyAttributes(getKeyAttributes()!.toMap()),
    ),
  );

  @override
  String recoveryKeyToMnemonic(String recoveryKeyHex) =>
      recovery.recoveryKeyToMnemonic(recoveryKeyHex: recoveryKeyHex);

  @override
  Future<void> logout({bool autoLogout = false}) async {
    if (autoLogout && AccountOperationGate.instance.isTransitioning) {
      // A missing/unavailable credential during a switch is not consent to
      // erase that account's locally queued codes.
      throw StateError('The saved account could not be unlocked');
    }
    final handler = onLogout;
    if (handler != null) {
      await handler(autoLogout);
    } else {
      await logoutCurrentAccount(autoLogout: autoLogout);
    }
  }

  /// Called only after outstanding account work has drained (or at startup).
  Future<void> logoutCurrentAccount({bool autoLogout = false}) async {
    clearAuthenticatedSession();
    await WatchService.clearBeforeLogout();
    _authSecretKey = null;
    await clearBackupPassword();
    await super.logout(autoLogout: autoLogout);
  }

  @override
  Future<void> clearPreferencesForLogout() async {
    for (final key in accountPreferenceKeys) {
      // Keep the selected server for signing in again.
      if (key == BaseConfiguration.endPointKey) continue;
      await _preferences.remove(accountStorageKey(key));
    }
    if (!hasOtherSavedAccounts && !AccountStore.instance.hasPendingAccount) {
      for (final key in [
        LockScreenSettings.keyAppLockSet,
        LockScreenSettings.keyShouldShowLockScreen,
        LockScreenSettings.keyInvalidAttempts,
        LockScreenSettings.lastInvalidAttemptTime,
      ]) {
        await _preferences.remove(key);
      }
    }
  }

  /// Removes an abandoned additional login without touching any other vault.
  Future<void> discardAccountStorage(String id) async {
    if (id == accountId) throw StateError('Cannot discard the active account');
    for (final key in [
      ...secureStorageKeys,
      offlineAuthSecretKey,
      autoBackupPasswordKey,
    ]) {
      await _secureStorage.delete(key: AccountStore.storageKeyFor(id, key));
    }
    for (final key in accountPreferenceKeys) {
      await _preferences.remove(AccountStore.storageKeyFor(id, key));
    }
  }

  /// Reauthentication of an already saved identity refreshes credentials,
  /// while retaining its database, authenticator key and queued edits.
  Future<void> refreshSavedAccountCredentials(String id) async {
    final matching = AccountStore.instance.accounts.any(
      (account) =>
          account.id == id &&
          account.userId == getUserID() &&
          account.endpoint == getHttpEndpoint(),
    );
    if (!matching || !hasConfiguredAccount()) {
      throw StateError('Cannot refresh a different account');
    }
    final values = <String, String?>{};
    for (final key in BaseConfiguration.accountSecureStorageKeys) {
      values[key] = await _secureStorage.read(key: accountStorageKey(key));
    }
    if (values[BaseConfiguration.tokenKey] == null ||
        values[BaseConfiguration.keyKey] == null) {
      throw StateError('Credentials are unavailable');
    }
    for (final entry in values.entries) {
      final target = AccountStore.storageKeyFor(id, entry.key);
      await _secureStorage.write(key: target, value: entry.value);
      if (await _secureStorage.read(key: target) != entry.value) {
        throw StateError('Credentials were not saved');
      }
    }
    for (final key in [
      BaseConfiguration.emailKey,
      BaseConfiguration.keyAttributesKey,
      BaseConfiguration.encryptedTokenKey,
    ]) {
      final value = _preferences.getString(accountStorageKey(key));
      final target = AccountStore.storageKeyFor(id, key);
      if (value == null) {
        await _preferences.remove(target);
      } else if (!await _preferences.setString(target, value)) {
        throw StateError('Account details were not saved');
      }
    }
    await _preferences.remove(
      AccountStore.storageKeyFor(id, BaseConfiguration.tokenKey),
    );
    if (!await _preferences.setBool(
      AccountStore.storageKeyFor(id, BaseConfiguration.hasSecureTokenKey),
      true,
    )) {
      throw StateError('Account details were not saved');
    }
  }

  Future<void> setAuthSecretKey(String? authSecretKey) async {
    _authSecretKey = authSecretKey;
    await _secureStorage.write(
      key: accountStorageKey(authSecretKeyKey),
      value: authSecretKey,
    );
  }

  Uint8List? getAuthSecretKey() {
    return _authSecretKey == null
        ? null
        : CryptoUtil.base642bin(_authSecretKey!);
  }

  Uint8List? getOfflineSecretKey() {
    return _offlineAuthKey == null
        ? null
        : CryptoUtil.base642bin(_offlineAuthKey!);
  }

  bool hasOptedForOfflineMode() {
    return _preferences.getBool(accountStorageKey(hasOptedForOfflineModeKey)) ??
        false;
  }

  Future<void> optForOfflineMode() async {
    if ((await _secureStorage.containsKey(
      key: accountStorageKey(offlineAuthSecretKey),
    ))) {
      _offlineAuthKey = await _secureStorage.read(
        key: accountStorageKey(offlineAuthSecretKey),
      );
    } else {
      _offlineAuthKey = CryptoUtil.bin2base64(CryptoUtil.generateKey());
      await _secureStorage.write(
        key: accountStorageKey(offlineAuthSecretKey),
        value: _offlineAuthKey,
      );
    }
    await _preferences.setBool(
      accountStorageKey(hasOptedForOfflineModeKey),
      true,
    );
  }

  Future<String?> getBackupPassword() async {
    return _secureStorage.read(key: accountStorageKey(autoBackupPasswordKey));
  }

  Future<void> setBackupPassword(String password) async {
    await _secureStorage.write(
      key: accountStorageKey(autoBackupPasswordKey),
      value: password,
    );
  }

  Future<void> clearBackupPassword() async {
    await _secureStorage.delete(key: accountStorageKey(autoBackupPasswordKey));
  }
}

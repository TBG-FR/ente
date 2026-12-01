import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ente_accounts/services/user_service.dart';
import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/services/account_operation_gate.dart';
import 'package:ente_auth/services/accounts/account_service.dart';
import 'package:ente_auth/services/accounts/account_store.dart';
import 'package:ente_auth/services/authenticated_session.dart';
import 'package:ente_auth/services/authenticator_service.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/src/rust/api/sync_api.dart';
import 'package:ente_auth/src/rust/frb_generated.dart';
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/session.dart';
import 'package:ente_auth/store/authenticator_db.dart';
import 'package:ente_auth/store/code_store.dart';
import 'package:ente_auth/store/offline_authenticator_db.dart';
import 'package:ente_auth/ui/home_page.dart';
import 'package:ente_base/models/key_attributes.dart';
import 'package:ente_configuration/base_configuration.dart';
import 'package:ente_crypto_api/ente_crypto_api.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:ente_network/network.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final gate = AccountOperationGate.instance;
  final config = Configuration.instance;
  final store = AccountStore.instance;
  final service = AccountService.instance;
  final secureValues = <String, String>{};
  final failingReads = <String>{};
  final ids = <String>{'legacy'};
  late Directory root;
  late SharedPreferences preferences;
  late String secondId;

  Future<void> configure(int userId, String token) async {
    ids.add(store.activeAccountId);
    await config.init([AuthenticatorDB.instance]);
    await config.setUserID(userId);
    await config.setEmail('account$userId@example.com');
    await config.setKeyAttributes(
      KeyAttributes('', '', '', '', '', '', 0, 0, '', '', 'key', 'nonce'),
    );
    await config.setKey(base64Encode(List.filled(32, userId)));
    await config.setSecretKey(base64Encode(List.filled(32, userId + 1)));
    await config.setToken(token);
    await config.setAuthSecretKey(base64Encode(List.filled(32, userId + 2)));
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> finishSwitch() async {
    if (!service.isSwitching) return;
    final finished = Completer<void>();
    void listener() {
      if (!service.isSwitching && !finished.isCompleted) finished.complete();
    }

    service.addListener(listener);
    try {
      await finished.future.timeout(const Duration(seconds: 5));
    } finally {
      service.removeListener(listener);
    }
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('auth_accounts_');
    messenger.setMockMethodCallHandler(paths, (_) async => root.path);
    messenger.setMockMethodCallHandler(secure, (call) async {
      final arguments = call.arguments as Map;
      final key = arguments['key'] as String?;
      switch (call.method) {
        case 'read':
          if (failingReads.contains(key)) {
            throw PlatformException(code: 'unavailable');
          }
          return secureValues[key];
        case 'write':
          secureValues[key!] = arguments['value'] as String;
        case 'delete':
          secureValues.remove(key);
        case 'containsKey':
          return secureValues.containsKey(key);
      }
      return null;
    });
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Ente Auth',
      packageName: 'io.ente.auth',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    registerCryptoApi(_Crypto());
    EnteAuthRust.initMock(api: _OfflineApi());
    databaseFactory = databaseFactoryFfi;
    await store.init();
    await config.init([AuthenticatorDB.instance]);
    await Network.instance.init(config);
    await UserService.instance.init(
      config,
      const HomePage(),
      createAccountsClient: ({required config}) => throw UnimplementedError(),
    );
    await PreferenceService.instance.init();
    await CodeStore.instance.init();
    await AuthenticatorService.instance.init();
    preferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await gate.transition(() async {
      config.onAccountReady = null;
      config.onLogout = null;
      clearAuthenticatedSession();
      await preferences.clear();
      secureValues.clear();
      failingReads.clear();
      await store.init();
      await AuthenticatorDB.instance.clearTable();
      await configure(1, 'token-1');
      secondId = await store.beginAdd('https://second.example.com');
      await configure(2, 'token-2');
      await store.completeAdd();
      await store.activate('legacy');
      await config.init([AuthenticatorDB.instance]);
      UserService.instance.resetAccountState();
      Network.instance.enteDio.options.baseUrl = config.getHttpEndpoint();
    });
    await service.init();
  });

  tearDownAll(() async {
    await gate.transition(() async {
      clearAuthenticatedSession();
      for (final id in ids) {
        await AuthenticatorDB.forAccount(id).close();
        await OfflineAuthenticatorDB.forAccount(id).close();
      }
    });
    messenger.setMockMethodCallHandler(paths, null);
    messenger.setMockMethodCallHandler(secure, null);
    await root.delete(recursive: true);
  });

  test(
    'switches offline with isolated keys, cursor and pending codes',
    () async {
      await AuthenticatorDB.instance.insert('first-pending', 'header');
      await AuthenticatorDB.forAccount(
        secondId,
      ).insert('second-pending', 'header');
      await preferences.setInt('lastEntitySyncTime', 123);
      await preferences.setInt(
        AccountStore.storageKeyFor(secondId, 'lastEntitySyncTime'),
        456,
      );
      await service.switchAccount(secondId);
      expect(config.getToken(), 'token-2');
      expect(config.getUserID(), 2);
      expect(config.getAuthSecretKey(), List.filled(32, 4));
      expect(
        Network.instance.enteDio.options.baseUrl,
        'https://second.example.com',
      );
      expect(
        UserService.instance.emailValueNotifier.value,
        'account2@example.com',
      );
      expect(
        (await AuthenticatorDB.instance.getAll()).single.encryptedData,
        'second-pending',
      );
      expect(
        preferences.getInt(config.accountStorageKey('lastEntitySyncTime')),
        456,
      );
      await service.switchAccount('legacy');
      expect(config.getToken(), 'token-1');
      expect(config.getAuthSecretKey(), List.filled(32, 3));
      expect(
        (await AuthenticatorDB.instance.getAll()).single.encryptedData,
        'first-pending',
      );
      expect(await AuthenticatorDB.instance.getNeedSyncCount(), 1);
      expect(preferences.getInt('lastEntitySyncTime'), 123);
    },
  );

  test('logout cannot bypass a switch that is draining account work', () async {
    await AuthenticatorDB.instance.insert('first-pending', 'header');
    final release = Completer<void>();
    final pending = gate.run(() => release.future);
    final switching = service.switchAccount(secondId);
    try {
      expect(gate.isTransitioning, isTrue);
      await expectLater(config.logout(), throwsStateError);
      expect(config.getToken(), 'token-1');
    } finally {
      release.complete();
      await pending;
      await switching;
    }
    expect(store.activeAccountId, secondId);
    expect(config.getToken(), 'token-2');
    expect(
      (await AuthenticatorDB.forAccount(
        'legacy',
      ).getAll()).single.encryptedData,
      'first-pending',
    );
    expect(secureValues[BaseConfiguration.tokenKey], 'token-1');
  });

  test(
    'unavailable target secure storage rolls back without deleting either vault',
    () async {
      await AuthenticatorDB.forAccount(secondId).insert('retained', 'header');
      failingReads.add(
        AccountStore.storageKeyFor(secondId, BaseConfiguration.tokenKey),
      );
      await expectLater(service.switchAccount(secondId), throwsStateError);
      expect(store.activeAccountId, 'legacy');
      expect(config.getToken(), 'token-1');
      expect(
        (await AuthenticatorDB.forAccount(
          secondId,
        ).getAll()).single.encryptedData,
        'retained',
      );
      expect(
        secureValues[AccountStore.storageKeyFor(
          secondId,
          BaseConfiguration.tokenKey,
        )],
        'token-2',
      );
    },
  );

  test(
    'missing target master key does not trigger destructive auto logout during switch',
    () async {
      await AuthenticatorDB.forAccount(secondId).insert('retained', 'header');
      secureValues.remove(
        AccountStore.storageKeyFor(secondId, BaseConfiguration.keyKey),
      );
      await expectLater(service.switchAccount(secondId), throwsStateError);
      expect(store.activeAccountId, 'legacy');
      expect(
        (await AuthenticatorDB.forAccount(
          secondId,
        ).getAll()).single.encryptedData,
        'retained',
      );
      expect(
        preferences.getBool(
          AccountStore.storageKeyFor(
            secondId,
            BaseConfiguration.hasSecureTokenKey,
          ),
        ),
        true,
      );
    },
  );

  test(
    'restart on a secondary account and logout preserve the first account and device lock',
    () async {
      await AuthenticatorDB.instance.insert('first-pending', 'header');
      await preferences.setBool(LockScreenSettings.keyAppLockSet, true);
      secureValues[LockScreenSettings.pin] = 'pin-hash';
      await service.switchAccount(secondId);
      await AuthenticatorDB.instance.insert('second-pending', 'header');
      // Same initialization order as main, including database selection.
      await store.init();
      await config.init([AuthenticatorDB.instance]);
      expect(config.getUserID(), 2);
      await config.logout();
      expect(config.getToken(), isNull);
      expect(await AuthenticatorDB.forAccount(secondId).getAll(), isEmpty);
      expect(
        (await AuthenticatorDB.forAccount(
          'legacy',
        ).getAll()).single.encryptedData,
        'first-pending',
      );
      expect(secureValues[BaseConfiguration.tokenKey], 'token-1');
      expect(secureValues[LockScreenSettings.pin], 'pin-hash');
      expect(preferences.getBool(LockScreenSettings.keyAppLockSet), true);
      await service.switchAccount('legacy');
      expect(config.getToken(), 'token-1');
    },
  );

  test(
    'cancelling waits for a late login before discarding only its candidate',
    () async {
      await service.beginAddAccount();
      final candidate = store.activeAccountId;
      ids.add(candidate);
      final reply = Completer<void>();
      final lateLogin = gate.run(() async {
        await reply.future;
        await configure(3, 'late-token');
      });
      final cancel = service.cancelAddAccount();
      expect(service.isSwitching, true);
      expect(store.activeAccountId, candidate);
      reply.complete();
      await lateLogin;
      await cancel;
      expect(store.activeAccountId, 'legacy');
      expect(config.getToken(), 'token-1');
      expect(store.hasPendingAccount, false);
      expect(
        store.accounts.map((account) => account.id),
        isNot(contains(candidate)),
      );
      expect(
        secureValues[AccountStore.storageKeyFor(
          candidate,
          BaseConfiguration.tokenKey,
        )],
        isNull,
      );
      expect(
        secureValues[AccountStore.storageKeyFor(
          secondId,
          BaseConfiguration.tokenKey,
        )],
        'token-2',
      );
    },
  );

  test(
    'signing in to an existing identity refreshes its token and keeps queued codes',
    () async {
      await AuthenticatorDB.instance.insert('never-uploaded', 'header');
      await service.beginAddAccount();
      final candidate = store.activeAccountId;
      ids.add(candidate);
      await gate.run(() => configure(1, 'fresh-token'));
      await finishSwitch();
      expect(store.activeAccountId, 'legacy');
      expect(config.getToken(), 'fresh-token');
      expect(
        (await AuthenticatorDB.instance.getAll()).single.encryptedData,
        'never-uploaded',
      );
      expect(await AuthenticatorDB.instance.getNeedSyncCount(), 1);
      expect(store.accounts, hasLength(2));
    },
  );
}

class _OfflineApi extends Fake implements EnteAuthRustApi {
  @override
  Session enteFrbLibSessionOpenSession({required OpenSessionInput input}) =>
      _Session();
  @override
  Future<AuthDiffPage> crateApiSyncApiGetDiff({
    required Session session,
    required int sinceTime,
  }) async {
    throw StateError('Network unavailable in this test');
  }
}

class _Session extends Fake implements Session {
  @override
  void updateAuthToken({required String authToken}) {}
  @override
  void dispose() {}
}

class _Crypto extends Fake implements CryptoApi {
  @override
  Uint8List base642bin(String value) => base64Decode(value);
  @override
  String bin2base64(Uint8List value, {bool urlSafe = false}) =>
      base64Encode(value);
}

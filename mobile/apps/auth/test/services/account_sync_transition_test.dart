import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/events/trigger_logout_event.dart';
import 'package:ente_auth/services/account_operation_gate.dart';
import 'package:ente_auth/services/accounts/account_store.dart';
import 'package:ente_auth/services/authenticated_session.dart';
import 'package:ente_auth/services/authenticator_service.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/src/rust/api/sync_api.dart';
import 'package:ente_auth/src/rust/frb_generated.dart';
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/session.dart';
import 'package:ente_auth/store/authenticator_db.dart';
import 'package:ente_base/models/key_attributes.dart';
import 'package:ente_crypto_api/ente_crypto_api.dart';
import 'package:ente_events/event_bus.dart';
import 'package:ente_network/network.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final gate = AccountOperationGate.instance;
  final config = Configuration.instance;
  final store = AccountStore.instance;
  final databases = <AuthenticatorDB>{};
  final api = _Api();
  late AuthenticatorService service;
  late SharedPreferences preferences;
  late Directory root;
  late String secondId;

  Future<void> configure(int userId) async {
    final db = AuthenticatorDB.instance;
    databases.add(db);
    await config.init([db]);
    await config.setUserID(userId);
    await config.setEmail('account$userId@example.com');
    await config.setKeyAttributes(
      KeyAttributes('', '', '', '', '', '', 0, 0, '', '', 'key', 'nonce'),
    );
    await config.setKey(base64Encode(List.filled(32, userId)));
    await config.setToken('token-$userId');
    // Let SignedIn listeners observe the closed gate before it is released.
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> activate(String id) async {
    clearAuthenticatedSession();
    await store.activate(id);
    await config.init([AuthenticatorDB.instance]);
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('auth_switch_sync_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) async => root.path);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Ente Auth',
      packageName: 'io.ente.auth',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    registerCryptoApi(_Crypto());
    EnteAuthRust.initMock(api: api);
    databaseFactory = databaseFactoryFfi;
    await store.init();
    await config.init([AuthenticatorDB.instance]);
    await Network.instance.init(config);
    await PreferenceService.instance.init();
    service = AuthenticatorService.instance;
    await service.init();
    preferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await gate.transition(() async {
      clearAuthenticatedSession();
      api.diff = null;
      api.fetchKey = null;
      await preferences.clear();
      FlutterSecureStorage.setMockInitialValues({});
      await store.init();
      await AuthenticatorDB.instance.clearTable();
      await configure(1);
      secondId = await store.beginAdd(config.getHttpEndpoint());
      await configure(2);
      await store.completeAdd();
      await activate(AccountStore.legacyAccountId);
    });
  });

  tearDownAll(() async {
    clearAuthenticatedSession();
    for (final db in databases) {
      await db.close();
    }
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, null);
    await root.delete(recursive: true);
  });

  test(
    'a delayed diff finishes in its original vault before switching',
    () async {
      final requested = Completer<void>();
      final response = Completer<AuthDiffPage>();
      final requests = <(int, int)>[];
      api.diff = (session, cursor) {
        requests.add((session.userId, cursor));
        if (session.userId == 1) {
          requested.complete();
          return response.future;
        }
        return Future.value(_page('account-2', 20));
      };
      final sync = service.onlineSync();
      await requested.future;
      final switchAccount = gate.transition(() => activate(secondId));
      expect(await service.onlineSync(), isFalse);
      expect(config.getUserID(), 1);
      response.complete(_page('account-1', 10));
      expect(await sync, isTrue);
      await switchAccount;

      expect(config.getUserID(), 2);
      expect(await AuthenticatorDB.instance.getAll(), isEmpty);
      expect(
        (await AuthenticatorDB.forAccount(
          'legacy',
        ).getAll()).single.encryptedData,
        'account-1',
      );
      expect(preferences.getInt('lastEntitySyncTime'), 10);
      expect(
        preferences.getInt(config.accountStorageKey('lastEntitySyncTime')),
        isNull,
      );

      expect(await service.onlineSync(), isTrue);
      expect(requests, [(1, 0), (2, 0)]);
      expect(
        (await AuthenticatorDB.instance.getAll()).single.encryptedData,
        'account-2',
      );
      expect(
        preferences.getInt(config.accountStorageKey('lastEntitySyncTime')),
        20,
      );
      expect(preferences.getInt('lastEntitySyncTime'), 10);
    },
  );

  test(
    'an old unauthorized response cannot request logout of the next account',
    () async {
      await AuthenticatorDB.instance.insertOrReplace(
        _page('cached-account-1', 42).entities,
      );
      await preferences.setInt('lastEntitySyncTime', 42);
      final requested = Completer<void>();
      final response = Completer<AuthDiffPage>();
      api.diff = (_, _) {
        requested.complete();
        return response.future;
      };
      var logoutEvents = 0;
      final subscription = Bus.instance.on<TriggerLogoutEvent>().listen((_) {
        logoutEvents++;
      });
      addTearDown(subscription.cancel);
      final sync = service.onlineSync();
      await requested.future;
      final switchAccount = gate.transition(() => activate(secondId));
      response.completeError(const AuthSyncError.unauthorized());
      expect(await sync, isFalse);
      await switchAccount;
      await Future<void>.delayed(Duration.zero);
      expect(logoutEvents, 0);
      expect(config.getToken(), 'token-2');
      expect(
        (await AuthenticatorDB.forAccount(
          'legacy',
        ).getAll()).single.encryptedData,
        'cached-account-1',
      );
      expect(preferences.getInt('lastEntitySyncTime'), 42);
    },
  );

  test(
    'a key fetch cannot save the previous account key in the new profile',
    () async {
      final requested = Completer<void>();
      final response = Completer<AuthKey?>();
      api.fetchKey = (_) {
        requested.complete();
        return response.future;
      };
      final keyFetch = service.getOrCreateAuthDataKey(AccountMode.online);
      await requested.future;
      final switchAccount = gate.transition(() => activate(secondId));
      final firstKey = base64Encode(List.filled(32, 7));
      response.complete(
        AuthKey(encryptedKey: firstKey, header: base64Encode([1])),
      );
      expect(await keyFetch, List.filled(32, 7));
      await switchAccount;
      expect(config.getAuthSecretKey(), isNull);
      const secure = FlutterSecureStorage();
      expect(await secure.read(key: Configuration.authSecretKeyKey), firstKey);
      expect(
        await secure.read(
          key: config.accountStorageKey(Configuration.authSecretKeyKey),
        ),
        isNull,
      );
    },
  );

  test(
    'an active 401 preserves pending edits and only resets its own cursor',
    () async {
      final first = AuthenticatorDB.instance;
      final second = AuthenticatorDB.forAccount(secondId);
      await first.insertOrReplace(_page('cached-first', 42).entities);
      await first.insert('pending-first', 'header');
      await second.insertOrReplace(_page('cached-second', 87).entities);
      await preferences.setInt('lastEntitySyncTime', 42);
      final secondCursor = AccountStore.storageKeyFor(
        secondId,
        'lastEntitySyncTime',
      );
      await preferences.setInt(secondCursor, 87);
      api.diff = (_, _) => Future.error(const AuthSyncError.unauthorized());

      expect(await service.onlineSync(), isFalse);
      expect((await first.getAll()).single.encryptedData, 'pending-first');
      expect(preferences.getInt('lastEntitySyncTime'), isNull);
      expect((await second.getAll()).single.encryptedData, 'cached-second');
      expect(preferences.getInt(secondCursor), 87);
    },
  );
}

AuthDiffPage _page(String data, int cursor) => AuthDiffPage(
  entities: [
    AuthEntity(
      id: 'shared-id',
      encryptedData: data,
      header: 'header',
      createdAt: 1,
      updatedAt: cursor,
    ),
  ],
  deletedIds: const [],
  nextCursor: cursor,
  hasMore: false,
);

class _Api extends Fake implements EnteAuthRustApi {
  Future<AuthDiffPage> Function(_Session, int)? diff;
  Future<AuthKey?> Function(_Session)? fetchKey;

  @override
  Session enteFrbLibSessionOpenSession({required OpenSessionInput input}) =>
      _Session(input.userId);

  @override
  Future<AuthDiffPage> crateApiSyncApiGetDiff({
    required Session session,
    required int sinceTime,
  }) => diff!(session as _Session, sinceTime);

  @override
  Future<AuthKey?> crateApiSyncApiFetchKey({required Session session}) =>
      fetchKey!(session as _Session);
}

class _Session extends Fake implements Session {
  _Session(this.userId);
  final int userId;
  @override
  void updateAuthToken({required String authToken}) {}
  @override
  void dispose() {}
}

class _Crypto extends Fake implements CryptoApi {
  @override
  Uint8List base642bin(String value) => base64Decode(value);
  @override
  String bin2base64(Uint8List bin, {bool urlSafe = false}) => base64Encode(bin);
  @override
  Uint8List decryptSync(Uint8List cipher, Uint8List key, Uint8List nonce) =>
      cipher;
}

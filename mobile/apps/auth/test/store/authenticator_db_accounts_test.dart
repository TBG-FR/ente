import 'dart:io';

import 'package:ente_auth/src/rust/api/sync_api.dart';
import 'package:ente_auth/store/authenticator_db.dart';
import 'package:ente_auth/store/offline_authenticator_db.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final first = AuthenticatorDB.forAccount('legacy');
  final second = AuthenticatorDB.forAccount(
    '00000000-0000-4000-8000-000000000002',
  );
  final firstOffline = OfflineAuthenticatorDB.forAccount('legacy');
  final secondOffline = OfflineAuthenticatorDB.forAccount(
    '00000000-0000-4000-8000-000000000002',
  );
  late Directory root;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('auth_account_databases_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) async => root.path);
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  tearDownAll(() async {
    await first.close();
    await second.close();
    await firstOffline.close();
    await secondOffline.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, null);
    await root.delete(recursive: true);
  });

  test(
    'separate files preserve overlapping server IDs and pending local edits',
    () async {
      await first.insertOrReplace([_entity('same-server-id', 'first-account')]);
      await second.insertOrReplace([
        _entity('same-server-id', 'second-account'),
      ]);
      final firstRow = (await first.getAll()).single;
      final secondRow = (await second.getAll()).single;
      expect(firstRow.generatedID, secondRow.generatedID);

      await first.updateEntry(
        firstRow.generatedID,
        'pending-first-edit',
        'header',
      );
      expect((await second.getAll()).single.encryptedData, 'second-account');
      expect(await first.getNeedSyncCount(), 1);
      expect(await second.getNeedSyncCount(), 0);

      final legacyPath = (await first.database).path;
      expect(legacyPath.endsWith('ente.authenticator.db'), isTrue);
      expect(legacyPath, isNot(contains('account.legacy')));
      expect((await second.database).path, isNot(legacyPath));

      await first.close();
      expect((await first.getAll()).single.encryptedData, 'pending-first-edit');
      expect(await first.getNeedSyncCount(), 1);

      await second.clearTable();
      expect(await second.getAll(), isEmpty);
      expect((await first.getAll()).single.encryptedData, 'pending-first-edit');
    },
  );

  test(
    'offline vaults remain separate and survive closing an account',
    () async {
      final firstId = await firstOffline.insert(
        'legacy-offline',
        'legacy-header',
      );
      final secondId = await secondOffline.insert(
        'second-offline',
        'second-header',
      );
      expect(firstId, secondId);
      await secondOffline.updateEntry(
        secondId,
        'second-edited',
        'second-header',
      );
      expect(
        (await firstOffline.getAll()).single.encryptedData,
        'legacy-offline',
      );
      await firstOffline.close();
      await secondOffline.close();
      expect(
        (await firstOffline.getAll()).single.encryptedData,
        'legacy-offline',
      );
      expect(
        (await secondOffline.getAll()).single.encryptedData,
        'second-edited',
      );
      await secondOffline.clearTable();
      expect(
        (await firstOffline.getAll()).single.encryptedData,
        'legacy-offline',
      );
    },
  );
}

AuthEntity _entity(String id, String encryptedData) => AuthEntity(
  id: id,
  encryptedData: encryptedData,
  header: 'header',
  createdAt: 1,
  updatedAt: 1,
);

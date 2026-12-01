import 'dart:convert';

import 'package:ente_auth/services/accounts/account_store.dart';
import 'package:ente_configuration/base_configuration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = AccountStore.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      BaseConfiguration.emailKey: 'first@example.com',
      BaseConfiguration.userIDKey: 42,
      BaseConfiguration.hasSecureTokenKey: true,
    });
    await store.init();
  });

  test('adopts the existing account without copying its storage', () async {
    final preferences = await SharedPreferences.getInstance();
    expect(store.activeAccountId, AccountStore.legacyAccountId);
    expect(store.accounts.single.email, 'first@example.com');
    expect(AccountStore.storageKeyFor('legacy', 'token'), 'token');
    expect(preferences.containsKey(AccountStore.registryKey), false);
    expect(preferences.getKeys(), {
      BaseConfiguration.emailKey,
      BaseConfiguration.userIDKey,
      BaseConfiguration.hasSecureTokenKey,
    });
  });

  test(
    'an unfinished login retains its return account after restart',
    () async {
      final id = await store.beginAdd('https://second.example.com');
      await store.init();
      expect(store.activeAccountId, id);
      expect(store.pendingPreviousAccountId, 'legacy');
      expect(store.accounts.map((account) => account.id), ['legacy']);
      await store.activate('legacy', finishAdding: true);
      await store.remove(id);
      await store.init();
      expect(store.hasPendingAccount, false);
      expect(store.activeAccountId, 'legacy');
    },
  );

  test(
    'same user id on different servers has separate account metadata',
    () async {
      final id = await store.beginAdd('https://second.example.com');
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(
        AccountStore.storageKeyFor(id, BaseConfiguration.emailKey),
        'second@example.com',
      );
      await preferences.setInt(
        AccountStore.storageKeyFor(id, BaseConfiguration.userIDKey),
        42,
      );
      await preferences.setBool(
        AccountStore.storageKeyFor(id, BaseConfiguration.hasSecureTokenKey),
        true,
      );
      await store.completeAdd();
      await store.init();
      expect(store.accounts, hasLength(2));
      expect(store.accounts.last.endpoint, 'https://second.example.com');
      expect(store.accounts.last.email, 'second@example.com');
      expect(store.accounts.first.email, 'first@example.com');
      expect(
        preferences.getString(AccountStore.registryKey),
        isNot(contains('token')),
      );
    },
  );

  test(
    'an invalid registry fails closed instead of opening a different vault',
    () async {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(
        AccountStore.registryKey,
        jsonEncode({
          'ids': ['legacy', '../../outside'],
          'active': '../../outside',
          'previous': null,
        }),
      );
      await expectLater(store.init(), throwsFormatException);
      expect(store.activeAccountId, 'legacy');
    },
  );

  test(
    'cannot remove the selected account or an add-account return target',
    () async {
      await expectLater(store.remove('legacy'), throwsStateError);
      final id = await store.beginAdd('https://second.example.com');
      await expectLater(store.remove(id), throwsStateError);
      await expectLater(store.remove('legacy'), throwsStateError);
    },
  );
}

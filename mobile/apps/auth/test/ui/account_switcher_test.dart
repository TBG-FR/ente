import 'dart:async';

import 'package:ente_accounts/pages/login_page.dart';
import 'package:ente_accounts/services/user_service.dart';
import 'package:ente_auth/services/accounts/account_store.dart';
import 'package:ente_auth/ui/account/account_switcher_page.dart';
import 'package:ente_auth/ui/account/account_transition_view.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_configuration/base_configuration.dart';
import 'package:ente_network/network.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:ente_ui/pages/base_home_page.dart';
import 'package:ente_ui/theme/theme_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LoginConfiguration extends BaseConfiguration {
  @override
  EnteAppIdentity get appIdentity => const EnteAppIdentity(
    app: 'auth',
    clientPackageName: 'io.ente.auth',
    passkeyRedirectUrl: 'enteauth://passkey',
    referralSourcePrefix: 'auth',
  );

  @override
  List<String> get secureStorageKeys => const [];

  @override
  String recoveryKeyToMnemonic(String recoveryKeyHex) => recoveryKeyHex;

  @override
  String? getEmail() => null;
}

class _SessionConfiguration extends _LoginConfiguration {
  int generation = 0;
  int operations = 0;
  final writes = <String>[];

  @override
  int get accountSessionGeneration => generation;

  @override
  String getHttpEndpoint() => 'https://auth.example.com';

  @override
  bool isEnteProduction() => false;

  @override
  Future<T> withAccountOperation<T>(Future<T> Function() operation) {
    operations++;
    return operation();
  }

  @override
  Future<void> setUserID(int id) async => writes.add('userId');

  @override
  Future<void> setToken(String token) async => writes.add('token');
}

class _TestHomePage extends BaseHomePage {
  const _TestHomePage();

  @override
  State<_TestHomePage> createState() => _TestHomePageState();
}

class _TestHomePageState extends State<_TestHomePage> {
  @override
  Widget build(BuildContext context) => const Scaffold(body: Text('Home'));
}

const _accounts = [
  SavedAccount(
    id: 'legacy',
    userId: 1,
    email: 'personal@example.com',
    endpoint: 'https://api.ente.io',
  ),
  SavedAccount(
    id: 'work',
    userId: 1,
    email: 'work@example.com',
    endpoint: 'https://auth.example.com',
  ),
];

Future<void> _pumpAccounts(
  WidgetTester tester, {
  bool isBusy = false,
  Locale locale = const Locale('en'),
  List<SavedAccount> accounts = _accounts,
  required Future<void> Function(String) onSwitch,
  required Future<void> Function() onAdd,
}) async {
  ComponentTheme.configure(app: ComponentApp.auth);
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      home: AccountSwitcherContent(
        accounts: accounts,
        activeAccountId: 'legacy',
        isBusy: isBusy,
        canAddAccount: true,
        onSwitch: onSwitch,
        onAdd: onAdd,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => AppThemeConfig.initialize(EnteApp.auth));

  testWidgets('active account shortcut fits and identifies its server', (
    tester,
  ) async {
    var opened = 0;
    ComponentTheme.configure(app: ComponentApp.auth);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 220,
            child: ActiveAccountButton(
              email: 'long.email.address.for.an.account@example.com',
              endpoint: 'https://auth.example.com',
              onPressed: () => opened++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
    expect(tooltip.message, contains('https://auth.example.com'));
    await tester.tap(find.byType(TextButton));
    expect(opened, 1);
  });

  testWidgets('distinguishes accounts by server and disables current account', (
    tester,
  ) async {
    final selected = <String>[];
    var additions = 0;
    await _pumpAccounts(
      tester,
      onSwitch: (id) async => selected.add(id),
      onAdd: () async => additions++,
    );

    expect(find.text('personal@example.com'), findsOneWidget);
    expect(find.text('https://api.ente.io'), findsOneWidget);
    expect(find.text('work@example.com'), findsOneWidget);
    expect(find.text('https://auth.example.com'), findsOneWidget);

    await tester.tap(find.text('personal@example.com'));
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    await tester.tap(find.text('work@example.com'));
    await tester.pumpAndSettle();
    expect(selected, ['work']);
    await tester.tap(find.text('Add account'));
    await tester.pumpAndSettle();
    expect(additions, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('blocks account changes and additions while switching', (
    tester,
  ) async {
    var calls = 0;
    await _pumpAccounts(
      tester,
      isBusy: true,
      onSwitch: (_) async => calls++,
      onAdd: () async => calls++,
    );
    await tester.tap(find.text('work@example.com'));
    await tester.tap(find.text('Add account'));
    await tester.pumpAndSettle();
    expect(calls, 0);
  });

  testWidgets('French account list fits narrow screens and long identities', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pumpAccounts(
      tester,
      locale: const Locale('fr'),
      accounts: const [
        SavedAccount(
          id: 'legacy',
          userId: 1,
          email: 'very.long.email.address.for.an.account@example.com',
          endpoint: 'https://authentication.long.organization.example.com',
        ),
      ],
      onSwitch: (_) async {},
      onAdd: () async {},
    );
    expect(find.text('Changer de compte'), findsOneWidget);
    expect(find.text('Ajouter un compte'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'add opens login without a back arrow and keeps cancel on all routes',
    (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      final cancellation = Completer<void>();
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          builder: (context, child) => AccountTransitionView(
            isSwitching: false,
            hasPendingAccount: true,
            onCancel: () {
              calls++;
              return cancellation.future;
            },
            child: child!,
          ),
          home: LoginPage(_LoginConfiguration(), showBackButton: false),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(TextFormField), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back), findsNothing);
      expect(find.text('Adding an account'), findsOneWidget);
      unawaited(
        navigator.currentState!.pushAndRemoveUntil<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('Verify password')),
          ),
          (_) => false,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Verify password'), findsOneWidget);
      expect(find.text('Adding an account'), findsOneWidget);
      final cancel = find.byKey(const ValueKey('auth_cancel_add_account'));
      await tester.tap(cancel);
      await tester.pump();
      await tester.tap(cancel);
      await tester.pump();
      expect(calls, 1);
      cancellation.complete();
      await tester.pumpAndSettle();
    },
  );

  testWidgets('existing login pages keep their back button by default', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: LoginPage(_LoginConfiguration()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('switching hides previous codes and blocks their actions', (
    tester,
  ) async {
    var copied = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: AccountTransitionView(
          isSwitching: true,
          hasPendingAccount: false,
          onCancel: () async {},
          child: Scaffold(
            body: TextButton(
              onPressed: () => copied++,
              child: const Text('Previous account code'),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Previous account code'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tapAt(const Offset(20, 20));
    expect(copied, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed cancellation can be retried', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: AccountTransitionView(
          isSwitching: false,
          hasPendingAccount: true,
          onCancel: () async {
            calls++;
            throw StateError('Storage unavailable');
          },
          child: const Scaffold(body: Text('Login')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final cancel = find.byKey(const ValueKey('auth_cancel_add_account'));
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    final strings = StringsLocalizations.of(
      tester.element(find.byType(AccountTransitionView)),
    );
    expect(find.text(strings.somethingWentWrongMessage), findsOneWidget);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a switch error stays visible outside the replaced routes', (
    tester,
  ) async {
    var dismissed = false;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: AccountTransitionView(
          isSwitching: false,
          hasPendingAccount: false,
          hasAccountError: true,
          onCancel: () async {},
          onDismissError: () => dismissed = true,
          child: const Scaffold(body: Text('Restored account')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final strings = StringsLocalizations.of(
      tester.element(find.byType(AccountTransitionView)),
    );
    expect(find.text('Restored account'), findsOneWidget);
    expect(find.text(strings.somethingWentWrongMessage), findsOneWidget);
    expect(find.byKey(const ValueKey('auth_cancel_add_account')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('auth_dismiss_account_error')));
    expect(dismissed, isTrue);
  });

  testWidgets(
    'a passkey result cannot write after switching during progress show',
    (tester) async {
      final config = _SessionConfiguration();
      SharedPreferences.setMockInitialValues({});
      PackageInfo.setMockInitialValues(
        appName: 'Ente Auth',
        packageName: 'io.ente.auth',
        version: '1',
        buildNumber: '1',
        buildSignature: '',
      );
      await Network.instance.init(config);
      await UserService.instance.init(
        config,
        const _TestHomePage(),
        createAccountsClient: ({required config}) => throw UnimplementedError(),
      );
      addTearDown(UserService.instance.emailValueNotifier.dispose);
      late BuildContext loginContext;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: Builder(
            builder: (context) {
              loginContext = context;
              return const Scaffold(body: Text('Pending login'));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final verification = UserService.instance.onPassKeyVerified(
        loginContext,
        {'id': 42, 'token': 'fixture-token'},
      );
      // ProgressDialog.show waits for its first frame before the service obtains
      // its account lease. Cancellation can restore another profile in this gap.
      config.generation++;
      await tester.pumpAndSettle();
      await verification;

      expect(config.operations, 0);
      expect(config.writes, isEmpty);
      expect(find.text('Pending login'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

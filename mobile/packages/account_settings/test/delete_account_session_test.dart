import 'dart:async';

import 'package:ente_account_settings/account_settings.dart';
import 'package:ente_account_settings/src/ui/delete_account_reason_step.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final _strings = lookupStringsLocalizations(const Locale('en'));

class _Host extends Fake implements AccountSettingsHost {
  final challenge = Completer<String>();
  final deletion = Completer<void>();
  int deleteCalls = 0;
  int logoutCalls = 0;

  @override
  Future<AccountDeletionSummary?> getDeletionSummary() async => null;
  @override
  Future<String> getDeleteChallenge() => challenge.future;
  @override
  Future<void> deleteAccount({
    required String encryptedChallenge,
    required String reason,
    String? feedback,
  }) {
    deleteCalls++;
    return deletion.future;
  }

  @override
  Future<void> logoutLocally() async {
    logoutCalls++;
  }
}

Future<void> _startDeletion(
  WidgetTester tester,
  _Host host,
  bool Function() isCurrent,
) async {
  AccountSettings.instance.init(host: host);
  await tester.pumpWidget(
    MaterialApp(
      theme: ComponentTheme.lightTheme(),
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      home: DeleteAccountPage(isCurrentAccount: isCurrent),
    ),
  );
  tester
      .widget<DeleteAccountReasonStep>(find.byType(DeleteAccountReasonStep))
      .onReasonChanged(DeleteAccountReason.notListed);
  await tester.pump();
  await tester.tap(find.text(_strings.continueLabel));
  await tester.pumpAndSettle();
  await tester.ensureVisible(
    find.text(_strings.confirmDeleteAccountAcrossApps),
  );
  await tester.tap(find.text(_strings.confirmDeleteAccountAcrossApps));
  await tester.pump();
  await tester.tap(find.text(_strings.deleteEnteAccount));
  await tester.pump();
}

void main() {
  testWidgets(
    'a late challenge never starts deletion for a different account',
    (tester) async {
      final host = _Host();
      var current = true;
      await _startDeletion(tester, host, () => current);
      current = false;
      host.challenge.complete('challenge-for-first-account');
      await tester.pumpAndSettle();
      expect(host.deleteCalls, 0);
      expect(host.logoutCalls, 0);
    },
  );

  testWidgets(
    'a completed old deletion cannot log out the newly selected account',
    (tester) async {
      final host = _Host();
      var current = true;
      await _startDeletion(tester, host, () => current);
      host.challenge.complete('challenge-for-first-account');
      await tester.pump();
      expect(host.deleteCalls, 1);
      current = false;
      host.deletion.complete();
      await tester.pumpAndSettle();
      expect(host.logoutCalls, 0);
    },
  );
}

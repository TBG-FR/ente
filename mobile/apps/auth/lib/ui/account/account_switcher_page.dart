import 'package:ente_auth/services/accounts/account_service.dart';
import 'package:ente_auth/services/accounts/account_store.dart';
import 'package:ente_auth/ui/settings/components/auth_settings_page_scaffold.dart';
import 'package:ente_auth/utils/dialog_util.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';

class AccountSwitcherPage extends StatefulWidget {
  const AccountSwitcherPage({super.key});

  @override
  State<AccountSwitcherPage> createState() => _AccountSwitcherPageState();
}

class ActiveAccountButton extends StatelessWidget {
  const ActiveAccountButton({
    super.key,
    required this.email,
    required this.endpoint,
    required this.onPressed,
  });

  final String email;
  final String endpoint;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '${context.strings.authSwitchAccount}\n$email\n$endpoint',
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          foregroundColor: context.componentColors.textLight,
          minimumSize: const Size(0, 40),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                email,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.expand_more, size: 18),
          ],
        ),
      ),
    );
  }
}

class _AccountSwitcherPageState extends State<AccountSwitcherPage> {
  bool _isBusy = false;

  Future<void> _run(Future<void> Function() action) async {
    if (_isBusy || AccountService.instance.isSwitching) return;
    setState(() => _isBusy = true);
    try {
      await action();
      // The app replaces its navigator after activating an account.
    } catch (error) {
      if (mounted) {
        await showGenericErrorDialog(context: context, error: error);
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AccountService.instance,
      builder: (context, _) {
        final store = AccountStore.instance;
        return AccountSwitcherContent(
          accounts: store.accounts,
          activeAccountId: store.activeAccountId,
          isBusy: _isBusy || AccountService.instance.isSwitching,
          canAddAccount: !store.hasPendingAccount,
          onSwitch: (id) =>
              _run(() => AccountService.instance.switchAccount(id)),
          onAdd: () => _run(AccountService.instance.beginAddAccount),
        );
      },
    );
  }
}

/// Keeps the account list independent from account activation and navigation.
class AccountSwitcherContent extends StatelessWidget {
  const AccountSwitcherContent({
    super.key,
    required this.accounts,
    required this.activeAccountId,
    required this.isBusy,
    required this.canAddAccount,
    required this.onSwitch,
    required this.onAdd,
  });

  final List<SavedAccount> accounts;
  final String activeAccountId;
  final bool isBusy;
  final bool canAddAccount;
  final Future<void> Function(String id) onSwitch;
  final Future<void> Function() onAdd;

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    return AuthSettingsPageScaffold(
      title: l10n.authSwitchAccount,
      children: [
        Text(l10n.authAccountsDescription),
        const SizedBox(height: Spacing.lg),
        for (final account in accounts) ...[
          Semantics(
            selected: account.id == activeAccountId,
            child: SettingsItem(
              key: ValueKey(account.id),
              title: account.email,
              subtitle: account.endpoint,
              subtitleMaxLines: 2,
              icon: HugeIcons.strokeRoundedUser,
              semanticsIdentifier: 'auth_saved_account_${account.id}',
              trailing: account.id == activeAccountId
                  ? Icon(
                      Icons.check,
                      semanticLabel: l10n.authCurrentAccount,
                      color: context.componentColors.primaryDark,
                    )
                  : null,
              showChevron: false,
              onTap: isBusy || account.id == activeAccountId
                  ? null
                  : () => onSwitch(account.id),
            ),
          ),
          const SizedBox(height: Spacing.sm),
        ],
        const SizedBox(height: Spacing.sm),
        Semantics(
          identifier: 'auth_add_account',
          child: ButtonComponent(
            label: l10n.authAddAccount,
            leading: const Icon(Icons.person_add_outlined),
            isDisabled: isBusy || !canAddAccount,
            shouldShowSuccessState: false,
            onTap: onAdd,
          ),
        ),
      ],
    );
  }
}

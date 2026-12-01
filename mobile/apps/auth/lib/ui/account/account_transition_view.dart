import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';

/// Keeps cancellation reachable even when login replaces the route stack.
class AccountTransitionView extends StatefulWidget {
  const AccountTransitionView({
    super.key,
    required this.isSwitching,
    required this.hasPendingAccount,
    required this.onCancel,
    required this.child,
    this.hasAccountError = false,
    this.onDismissError,
  });

  final bool isSwitching;
  final bool hasPendingAccount;
  final Future<void> Function() onCancel;
  final Widget child;
  final bool hasAccountError;
  final VoidCallback? onDismissError;

  @override
  State<AccountTransitionView> createState() => _AccountTransitionViewState();
}

class _AccountTransitionViewState extends State<AccountTransitionView> {
  bool _isCancelling = false;
  bool _cancelFailed = false;

  Future<void> _cancel() async {
    if (_isCancelling || widget.isSwitching) return;
    setState(() {
      _isCancelling = true;
      _cancelFailed = false;
    });
    try {
      await widget.onCancel();
    } catch (_) {
      if (mounted) setState(() => _cancelFailed = true);
    } finally {
      if (mounted) setState(() => _isCancelling = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    final showError = _cancelFailed || widget.hasAccountError;
    final content = widget.hasPendingAccount || showError
        ? Column(
            children: [
              Material(
                color: Theme.of(context).colorScheme.surface,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      children: [
                        if (widget.hasPendingAccount)
                          Row(
                            children: [
                              Expanded(child: Text(l10n.authAddingAccount)),
                              TextButton(
                                key: const ValueKey('auth_cancel_add_account'),
                                onPressed: _isCancelling ? null : _cancel,
                                child: Text(l10n.cancel),
                              ),
                            ],
                          ),
                        if (showError)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      l10n.somethingWentWrongMessage,
                                      style: TextStyle(
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.error,
                                      ),
                                    ),
                                  ),
                                ),
                                TextButton(
                                  key: const ValueKey(
                                    'auth_dismiss_account_error',
                                  ),
                                  onPressed: () {
                                    setState(() => _cancelFailed = false);
                                    widget.onDismissError?.call();
                                  },
                                  child: Text(l10n.ok),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              Expanded(
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: true,
                  child: widget.child,
                ),
              ),
            ],
          )
        : widget.child;

    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: widget.isSwitching,
          child: Offstage(offstage: widget.isSwitching, child: content),
        ),
        if (widget.isSwitching)
          Material(
            color: Theme.of(context).colorScheme.surface,
            child: Center(
              child: Semantics(
                liveRegion: true,
                label: l10n.pleaseWait,
                child: const CircularProgressIndicator(),
              ),
            ),
          ),
      ],
    );
  }
}

import 'dart:async';
import 'dart:convert';

import 'package:ente_auth/models/code.dart';
import 'package:ente_auth/services/account_operation_gate.dart';
import 'package:ente_auth/services/authenticator_service.dart';
import 'package:ente_auth/store/code_store.dart';
import 'package:ente_auth/ui/settings/data/import/import_instruction_sheet.dart';
import 'package:ente_auth/ui/settings/data/import/import_success.dart';
import 'package:ente_auth/utils/dialog_util.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:ente_ui/components/buttons/button_widget.dart';
import 'package:ente_ui/components/progress_dialog.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';

final _importAccountGeneration = Object();

typedef ImportFileProcessor =
    Future<int?> Function(String path, ProgressDialog progressDialog);

class ImportEntryParseException implements Exception {
  final Object? entry;
  final Object error;

  const ImportEntryParseException({required this.entry, required this.error});

  String get errorText => error.toString();

  String get entryText {
    final failedEntry = entry;
    if (failedEntry is String) return failedEntry;
    try {
      return const JsonEncoder.withIndent('  ').convert(failedEntry);
    } catch (_) {
      return failedEntry.toString();
    }
  }

  String get details => 'Error: $errorText\n\nEntry:\n$entryText';

  @override
  String toString() => 'Could not parse import entry: $errorText';
}

Future<void> showFileImportInstruction({
  required BuildContext context,
  required String title,
  required String actionLabel,
  required String semanticsIdentifier,
  required Future<void> Function() onImport,
  String? body,
  Widget? content,
}) async {
  final generation = AccountOperationGate.instance.generation;
  final result = await showImportInstructionSheet(
    context: context,
    title: title,
    body: body,
    content: content,
    cancelLabel: context.strings.cancel,
    semanticsIdentifier: semanticsIdentifier,
    actions: [
      ImportInstructionAction(
        label: actionLabel,
        result: ImportInstructionResult.primary,
      ),
    ],
  );
  if (result != ImportInstructionResult.primary ||
      !context.mounted ||
      generation != AccountOperationGate.instance.generation) {
    return;
  }
  await onImport();
}

Future<void> pickAndProcessImportFile({
  required BuildContext context,
  required Logger logger,
  required String logMessage,
  required ImportFileProcessor process,
  String? dialogTitle,
  FileType type = FileType.any,
  List<String>? allowedExtensions,
  bool showProgressBeforeProcessing = true,
  String Function(BuildContext context, Object error)? errorMessage,
}) async {
  final gate = AccountOperationGate.instance;
  final generation = gate.generation;
  final result = await FilePicker.pickFiles(
    dialogTitle: dialogTitle,
    allowMultiple: false,
    type: type,
    allowedExtensions: allowedExtensions,
  );
  if (result == null || !context.mounted || generation != gate.generation) {
    return;
  }

  final progressDialog = createProgressDialog(
    context,
    context.strings.pleaseWait,
  );
  try {
    if (showProgressBeforeProcessing) {
      await progressDialog.show();
    }
    if (!context.mounted) return;
    final count = await runZoned(
      () => process(result.files.single.path!, progressDialog),
      zoneValues: {_importAccountGeneration: generation},
    );
    await progressDialog.hide();
    if (count != null && context.mounted) {
      await importSuccessDialog(context, count);
    }
  } catch (error, stackTrace) {
    logger.severe(logMessage, error, stackTrace);
    await progressDialog.hide();
    if (!context.mounted) return;
    final message =
        errorMessage?.call(context, error) ??
        '${context.strings.importFailureDesc}\n Error: $error';
    if (error is ImportEntryParseException) {
      await _showImportEntryParseError(context, error, message);
    } else {
      await showErrorDialog(context, context.strings.sorry, message);
    }
  }
}

Future<void> _showImportEntryParseError(
  BuildContext context,
  ImportEntryParseException error,
  String message,
) async {
  final result = await showChoiceDialog(
    context,
    title: context.strings.sorry,
    body: message,
    firstButtonLabel: 'View entry',
    secondButtonLabel: context.strings.ok,
  );
  if (result?.action != ButtonAction.first || !context.mounted) return;

  await showErrorDialog(
    context,
    'Failed import entry',
    error.details,
    showContactSupport: false,
  );
}

Future<String?> promptForImportPassword(
  BuildContext context, {
  required String title,
}) async {
  String? password;
  await showTextInputDialog(
    context,
    title: title,
    submitButtonLabel: context.strings.submit,
    isPasswordInput: true,
    onSubmit: (value) async {
      password = value;
    },
  );
  return password;
}

Future<int> saveImportedCodes(Iterable<Code> codes) async {
  final gate = AccountOperationGate.instance;
  final generation = Zone.current[_importAccountGeneration] as int?;
  if (generation != null && generation != gate.generation) {
    throw StateError('The account changed during the import.');
  }
  return gate.run(() async {
    final importedCodes = codes.toList(growable: false);
    for (final code in importedCodes) {
      await CodeStore.instance.addCode(code, shouldSync: false);
    }
    unawaited(AuthenticatorService.instance.onlineSync());
    return importedCodes.length;
  });
}

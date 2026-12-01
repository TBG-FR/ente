import 'dart:convert';

import 'package:ente_configuration/base_configuration.dart';
import 'package:ente_configuration/constants.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

/// A device-local index. Credentials stay in the platform secure storage.
/// The legacy account deliberately keeps its original keys and database.
class AccountStore {
  AccountStore._();

  static final instance = AccountStore._();
  static const legacyAccountId = 'legacy';
  static const registryKey = 'auth.accounts.v1';

  SharedPreferences? _preferences;
  List<String> _ids = [legacyAccountId];
  String _activeId = legacyAccountId;
  String? _pendingPreviousId;

  String get activeAccountId => _activeId;
  String? get pendingPreviousAccountId => _pendingPreviousId;
  bool get hasPendingAccount => _pendingPreviousId != null;

  static String storageKeyFor(String accountId, String key) =>
      accountId == legacyAccountId ? key : 'account.$accountId.$key';

  Future<void> init() async {
    final preferences = await SharedPreferences.getInstance();
    final raw = preferences.getString(registryKey);
    var ids = [legacyAccountId];
    var activeId = legacyAccountId;
    String? pendingPreviousId;
    if (raw != null) {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      ids = (data['ids'] as List).cast<String>();
      activeId = data['active'] as String;
      pendingPreviousId = data['previous'] as String?;
      final validId = RegExp(
        r'^(legacy|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$',
      );
      if (ids.isEmpty ||
          ids.toSet().length != ids.length ||
          ids.any((id) => !validId.hasMatch(id)) ||
          !ids.contains(activeId) ||
          (pendingPreviousId != null &&
              (!ids.contains(pendingPreviousId) ||
                  pendingPreviousId == activeId))) {
        throw const FormatException('Invalid account registry');
      }
    }
    _preferences = preferences;
    _ids = ids;
    _activeId = activeId;
    _pendingPreviousId = pendingPreviousId;
  }

  List<SavedAccount> get accounts {
    final preferences = _preferences;
    if (preferences == null) return const [];
    return [for (final id in _ids) ?_account(preferences, id)];
  }

  SavedAccount? _account(SharedPreferences preferences, String id) {
    String key(String value) => storageKeyFor(id, value);
    final userId = preferences.getInt(key(BaseConfiguration.userIDKey));
    final email = preferences.getString(key(BaseConfiguration.emailKey));
    final hasToken =
        preferences.getBool(key(BaseConfiguration.hasSecureTokenKey)) == true ||
        preferences.containsKey(key(BaseConfiguration.tokenKey));
    if (!hasToken || userId == null || email == null) return null;
    var endpoint =
        preferences.getString(key(BaseConfiguration.endPointKey)) ??
        BaseConfiguration.endpoint;
    if (endpoint == kLegacyProductionEndpoint) {
      endpoint = kDefaultProductionEndpoint;
    }
    return SavedAccount(
      id: id,
      email: email,
      endpoint: endpoint,
      userId: userId,
    );
  }

  Future<String> beginAdd(String endpoint) async {
    if (hasPendingAccount) {
      throw StateError('An account is already being added');
    }
    final id = const Uuid().v4();
    final preferences = _preferences!;
    if (!await preferences.setString(
      storageKeyFor(id, BaseConfiguration.endPointKey),
      endpoint,
    )) {
      throw StateError('Could not save account endpoint');
    }
    await _save([..._ids, id], id, _activeId);
    return id;
  }

  Future<void> activate(String id, {bool finishAdding = false}) async {
    if (!_ids.contains(id)) throw StateError('Unknown account');
    await _save(_ids, id, finishAdding ? null : _pendingPreviousId);
  }

  Future<void> completeAdd() => _save(_ids, _activeId, null);

  Future<void> remove(String id) async {
    if (id == _activeId || id == _pendingPreviousId) {
      throw StateError('Cannot remove an active account');
    }
    await _save(
      _ids.where((entry) => entry != id).toList(),
      _activeId,
      _pendingPreviousId,
    );
  }

  Future<void> restoreSelection(String id, String? previous) =>
      _save(_ids, id, previous);

  Future<void> _save(List<String> ids, String active, String? previous) async {
    if (!await _preferences!.setString(
      registryKey,
      jsonEncode({'ids': ids, 'active': active, 'previous': previous}),
    )) {
      throw StateError('Could not save account selection');
    }
    _ids = List.of(ids);
    _activeId = active;
    _pendingPreviousId = previous;
  }
}

class SavedAccount {
  const SavedAccount({
    required this.id,
    required this.email,
    required this.endpoint,
    required this.userId,
  });

  final String id;
  final String email;
  final String endpoint;
  final int userId;
}

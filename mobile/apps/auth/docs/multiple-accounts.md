# Multiple accounts in Ente Auth

Branch: `feat/multiple-accounts-in-app`

Base: `1f69f699adad788d948cd495baa2c8eee6759bee`

## Scope and implementation plan

The Android and iOS apps share the Flutter app in `mobile/apps/auth`. Existing
configuration, stores and services assume one active account. In particular,
ordinary logout clears account keys and local data; using logout to switch would
lose unsynced codes. The implementation therefore keeps that single-active-account
contract and adds a small coordinator around it.

1. **Isolate storage.** Keep the existing account's keys and database filenames;
   give additional accounts opaque UUID namespaces. Persist the selected account
   and an unfinished login's return account together in one registry record.
2. **Make transitions safe.** Drain in-flight account work, clear the watch and
   in-memory caches, close the old databases, load the selected profile, then
   rebuild navigation. Restore the previous selection if activation fails.
3. **Expose account switching.** Add a settings selector, an active-account
   shortcut when several accounts exist, and a persistent cancel action during
   additional-account login. Reuse the existing login/password/passkey flows.
4. **Verify regressions and failure paths.** Run the original suite on the exact
   base commit, add storage/concurrency/widget tests, run static analysis, and
   compile Android/iOS debug targets in the dedicated CI workflow.

## Storage boundaries

| Data | Ownership |
| --- | --- |
| Master key, secret key, authentication token, Auth data key | Platform secure storage, per account |
| Encrypted codes and unsynced changes | Separate SQLite file per account |
| Offline key and offline codes | Separate storage per profile; the existing offline flow is retained |
| Email, user ID, server, encrypted token, key attributes, user details, email MFA | Per account |
| Sync cursor, tag order, selected tag, server time offset | Per account |
| Automatic backup destination, bookmark, password and last backup date | Per account |
| Backup filenames and retention/deletion matching | Per account; legacy filenames remain valid |
| App PIN/biometrics, language, theme, general display preferences | Device-wide |
| Account registry | Local preferences; IDs and selection only, no credentials |

`legacy` maps to the original unprefixed storage keys and filenames. Additional
profiles use `account.<uuid>.<key>`. There is no bulk copying or re-encryption of
the existing vault. The server API, encryption formats and OTP algorithms are
unchanged.

The shared `BaseConfiguration` has opt-in key/operation hooks whose defaults are
the original single-account behavior. Auth supplies the namespace and operation
gate. Shared login flows use these hooks to keep a network response and its
credential writes in the same session; other apps retain passthrough behavior.

## Transition rules

- Exactly one account is active and eligible for synchronization.
- Switching does not revoke a token or call the server logout endpoint. Cached
  accounts can be selected without a network connection.
- `AccountOperationGate` counts reads, writes, syncs, imports, backups and login
  mutations. It blocks new work during a transition and waits for existing work,
  including nested/unawaited child work, to finish before changing the profile.
- A generation check rejects delayed UI actions and stale authentication
  callbacks. The old navigator is hidden during the transition and recreated
  only after it completes. `AppLock` stays mounted above it.
- The saved-account picker displays the email and server. An account is identified
  by its local profile, and duplicate login detection uses server plus user ID.
- Reauthenticating an already saved identity refreshes its credentials while
  retaining its local database, Auth key, cursor and unsynced edits.
- Cancelling an additional login restores its previous profile and removes only
  the abandoned candidate. A persisted pending login can be cancelled after an
  app restart.
- A failed target key read does not call destructive logout. Activation rolls
  back to the previous account; the target's local data is retained.
- Logout/account deletion applies only to the active profile. Other saved
  profiles, their backups and the device lock remain available. A late deletion
  response cannot log out a subsequently selected account.
- Watch snapshots are cleared at the boundary, and their scope includes the
  server and user ID. Backups never share a retention prefix between profiles.

## Deliberate limits

Inactive accounts are retained locally but do not synchronize in the background.
There is no combined code list, cross-account code transfer or new password
manager. All saved accounts share the app's existing device lock.

Additional logins inherit the currently selected server. This change does not add
a custom-server picker; the saved identity and storage boundaries still include
the server so accounts on different endpoints cannot be treated as duplicates.

The normal single-profile offline mode and its first-login import remain
available. Additional-account onboarding does not offer a new offline vault,
and the offline choice is hidden while another saved cloud account exists. This
avoids creating an offline profile that the cloud-account selector cannot show.

## Automated verification

Use the repository-pinned Flutter SDK and the locked dependencies:

```sh
cd mobile
flutter pub get --enforce-lockfile
cd ../rust
cargo codegen frb auth
cargo build -p ente-auth-frb --features flutter --locked
cd ../mobile/packages/strings
flutter gen-l10n
cd ../../apps/auth
ENTE_AUTH_FRB_LIBRARY="$(git rev-parse --show-toplevel)/rust/target/debug/libente_auth_frb.so" \
  flutter test --no-pub --concurrency=1
```

On macOS, use `libente_auth_frb.dylib`. The Linux SQLite tests also require the
system SQLite shared library. Run the shared account-settings widget tests from
`mobile/packages/account_settings` with `flutter test --no-pub`.

Coverage added for:

- Legacy compatibility, registry restart/recovery and invalid registry rejection.
- Physical online/offline database separation, including identical row IDs.
- Blocking, nested operations, delayed callbacks and transition failure.
- Late sync responses, unauthorized responses and authentication-key fetches.
- Offline switching, independent cursors and retained unsynced codes.
- Secure storage failures and missing master keys without target data deletion.
- Secondary-account restart/logout while preserving the original vault and PIN.
- Cancel during an in-flight login and duplicate login with a refreshed token.
- Authentication responses resumed after an account change while a progress
  dialog was opening.
- Backup retention separation.
- Active identity, disabled repeated taps, narrow French layouts, persistent
  cancel across route replacement, hidden previous codes and error recovery.
- Stale account-deletion challenges and responses.

Local verification with the repository-pinned Flutter SDK and the real Rust
bridge:

| Suite | Result |
| --- | --- |
| Unmodified base commit, Auth | 108 / 108 passed |
| Feature branch, Auth | 145 / 145 passed |
| Shared account settings | 5 / 5 passed |
| Scoped Dart analysis with `--fatal-infos` | No issues found |

The feature adds 37 Auth tests and two shared account-settings tests. No existing
test is skipped or removed. The dedicated `Auth multiple accounts` workflow also
defines Android debug APK and unsigned iOS simulator builds. See the pull request
and actual CI runs for native build results; those builds and the physical-device
checks below were not performed locally.

## Interface previews

These are Flutter widget renders with fixture identities, not device screenshots:

| View | Preview |
| --- | --- |
| Account picker in English | [account-switcher-en.png](multiple-accounts/account-switcher-en.png) |
| Account picker in French with a long email | [account-switcher-fr.png](multiple-accounts/account-switcher-fr.png) |
| Additional-account login with persistent cancellation | [add-account-login.png](multiple-accounts/add-account-login.png) |

## Android/iOS device acceptance

Debug builds and host-side tests do not replace device testing of Keychain,
Android secure storage, biometric prompts and OS lifecycle interruptions. Before
shipping, run these checks with two disposable Ente accounts on each platform:

1. Upgrade a populated single-account install; confirm its codes and PIN still
   work without signing in again.
2. Add a second account, including email/password, email MFA and passkey flows;
   cancel each flow once and verify the first account is intact.
3. Give both accounts codes with the same issuer/account label, different secrets,
   tags and order. Switch repeatedly and verify the active email and codes.
4. Go offline, edit both vaults between switches, kill/reopen the app, then
   reconnect and verify each edit synchronizes to its own account.
5. Switch during a slow sync and immediately lock/background the device. Unlock
   and verify only the selected account's codes appear, including on the watch.
6. Configure separate backup passwords/destinations; also test a shared directory
   and confirm one account's retention never removes the other's files.
7. Revoke one session remotely, then reauthenticate it without losing pending
   local edits. Log out one profile and confirm the other remains usable.
8. Interrupt additional-account login by killing the app. Relaunch and cancel;
   verify the previous account and app lock remain intact.

No account deletion or login against a real user's vault is performed by the
automated tests; their credentials and code records are fixtures.

import 'package:ente_auth/services/local_backup_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('legacy backup recognition cannot prune another account backups', () {
    expect(
      isAccountBackup('ente-auth-daily-backup-2026-01-01.json', 'legacy'),
      true,
    );
    expect(
      isAccountBackup('ente-auth-manual-backup-2026-01-01.json', 'legacy'),
      true,
    );
    expect(
      isAccountBackup('ente-auth-auto-backup-2026-01-01.json', 'legacy'),
      true,
    );
    expect(
      isAccountBackup(
        'ente-auth-second-daily-backup-2026-01-01.json',
        'legacy',
      ),
      false,
    );
  });

  test('each additional account prunes only its own backup prefix', () {
    expect(
      isAccountBackup(
        'ente-auth-second-daily-backup-2026-01-01.json',
        'second',
      ),
      true,
    );
    expect(
      isAccountBackup('ente-auth-first-daily-backup-2026-01-01.json', 'second'),
      false,
    );
    expect(
      isAccountBackup('ente-auth-daily-backup-2026-01-01.json', 'second'),
      false,
    );
    expect(isAccountBackup('other.json', 'second'), false);
  });
}

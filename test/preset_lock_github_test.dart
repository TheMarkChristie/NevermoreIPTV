import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nevermore_iptv/core/github_sync.dart';
import 'package:nevermore_iptv/core/preset_lock.dart';

void main() {
  test('the GitHub picks library rides in the lock with the login', () {
    const setup = GitHubSetup(repo: 'owner/picks', token: 'github_pat_x', path: 'tv/picks.json');
    final lock = lockPreset(
      '12345678',
      const PresetLogin('u', 'p', github: setup),
      salt: Uint8List(16),
      nonce: Uint8List(12),
      n: 1024,
    );
    final login = unlockPresetSync(lock, '12345678')!;
    expect(login.username, 'u');
    expect(login.github!.repo, 'owner/picks');
    expect(login.github!.token, 'github_pat_x');
    expect(login.github!.path, 'tv/picks.json');
    final plain = lockPreset(
      '12345678',
      const PresetLogin('u', 'p'),
      salt: Uint8List(16),
      nonce: Uint8List(12),
      n: 1024,
    );
    expect(unlockPresetSync(plain, '12345678')!.github, isNull);
  });
}

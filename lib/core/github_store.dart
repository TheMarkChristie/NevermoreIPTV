/// The GitHub picks library's setup (github_sync.dart) kept on the TV, in the encrypted store with the logins: the
/// token is a secret.
library;

import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'github_sync.dart';

/// The setup kept on the TV, in the encrypted store with the logins (the token is a secret).
class GitHubStore {
  GitHubStore({FlutterSecureStorage? storage}) : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'github';
  final FlutterSecureStorage _storage;

  Future<GitHubSetup?> load() async {
    try {
      final text = await _storage.read(key: _key);
      return text == null || text.isEmpty ? null : GitHubSetup.fromJson(jsonDecode(text));
    } catch (_) {
      return null;
    }
  }

  Future<void> save(GitHubSetup? setup) =>
      setup == null ? _storage.delete(key: _key) : _storage.write(key: _key, value: jsonEncode(setup.toJson()));
}

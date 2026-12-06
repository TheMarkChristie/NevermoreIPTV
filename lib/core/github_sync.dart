/// The picks library: this TV's picks file (picks.dart) kept in a private GitHub repository, saved there and loaded
/// from it by any TV of the household (Mark, 6 Dec 2026: "add in a sync channels to and from GitHub option").
///
/// The repository ("owner/name") and a fine-grained token for it (that one repository, Contents: read and write) come
/// with the house code - they ride in the preset's lock with the logins (preset_lock.dart) - or in a picks file from
/// a TV that has them; nothing is typed on the TV, and the public app carries no token. The file is read and written
/// with GitHub's contents API: one file, each save a commit.
///
/// Settings > GitHub has Save (this TV's picks become the file) and Load (the file replaces this TV's sources and
/// picks). At start the TV asks GitHub for the file and [syncState] says what to do: the file changed since this TV
/// last saved or loaded and this TV's own picks did not - the file is loaded and said; both changed - the card is
/// pointed to, Save or Load decides; never saved or loaded on this TV - the file is only announced.
///
/// Plain Dart (http only), so a probe can run it outside Flutter; the setup's store on the TV is github_store.dart.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

/// The repository and the token, as the lock or a picks file carries them:
/// {"repo": "owner/name", "token": "...", "path": "nevermore-picks.json"}.
class GitHubSetup {
  const GitHubSetup({required this.repo, required this.token, this.path = defaultPath});

  static const defaultPath = 'nevermore-picks.json';

  /// "owner/name".
  final String repo;
  final String token;

  /// The file's path in the repository.
  final String path;

  /// Null for anything but a repository of the "owner/name" shape with a token.
  static GitHubSetup? fromJson(Object? j) {
    if (j is! Map) return null;
    final repo = '${j['repo'] ?? ''}'.trim();
    final token = '${j['token'] ?? ''}'.trim();
    final path = '${j['path'] ?? ''}'.trim().replaceAll(RegExp(r'^/+'), '');
    if (!_repoShape.hasMatch(repo) || token.isEmpty) return null;
    return GitHubSetup(repo: repo, token: token, path: path.isEmpty ? defaultPath : path);
  }

  Map<String, String> toJson() => {'repo': repo, 'token': token, 'path': path};

  /// "owner/name/nevermore-picks.json", for the screen.
  String get label => '$repo/$path';

  /// The same repository and file (the token aside): what this TV remembers of the last save or load still holds.
  bool sameFile(GitHubSetup other) => repo == other.repo && path == other.path;
}

final _repoShape = RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?/[A-Za-z0-9._-]+$');

/// The file in the repository: its blob sha (a save over it must name it) and its text.
class GitHubFile {
  const GitHubFile(this.sha, this.text);

  final String sha;
  final String text;
}

/// Why GitHub did not do it, in words for the screen.
class GitHubError implements Exception {
  GitHubError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Reads and writes the one file with GitHub's contents API.
class GitHubClient {
  GitHubClient(this.setup, {http.Client? client, this.userAgent = 'NevermoreIPTV'}) : _client = client ?? http.Client();

  final GitHubSetup setup;
  final http.Client _client;
  final String userAgent;

  static const _timeout = Duration(seconds: 30);

  Uri _api(List<String> segments) => Uri(scheme: 'https', host: 'api.github.com', pathSegments: segments);

  List<String> get _repoSegments => ['repos', ...setup.repo.split('/')];

  Uri get _fileUrl => _api([..._repoSegments, 'contents', ...setup.path.split('/')]);

  Map<String, String> get _headers => {
    'Authorization': 'Bearer ${setup.token}',
    'Accept': 'application/vnd.github+json',
    'X-GitHub-Api-Version': '2022-11-28',
    'User-Agent': userAgent,
  };

  /// The file, or null when the repository has none yet.
  Future<GitHubFile?> fetch() async {
    final resp = await _client.get(_fileUrl, headers: _headers).timeout(_timeout);
    if (resp.statusCode == 404) {
      // no such file, or no way into the repository: GitHub says 404 for both, so the repository itself is asked
      final repo = await _client.get(_api(_repoSegments), headers: _headers).timeout(_timeout);
      if (repo.statusCode == 200) return null;
      throw GitHubError(_why(repo.statusCode, 'the repository ${setup.repo}'));
    }
    if (resp.statusCode != 200) throw GitHubError(_why(resp.statusCode, setup.label));
    final j = _json(resp.body);
    final sha = j['sha'];
    final content = j['content'];
    if (sha is! String || content is! String || j['encoding'] != 'base64') {
      throw GitHubError('${setup.label} is not a file GitHub hands over whole');
    }
    return GitHubFile(sha, utf8.decode(base64Decode(content.replaceAll(RegExp(r'\s'), ''))));
  }

  /// Writes [text] as the file - a new one, or over the one whose [sha] fetch gave - and returns the new sha.
  Future<String> put(String text, {String? sha, required String message}) async {
    final body = jsonEncode({'message': message, 'content': base64Encode(utf8.encode(text)), 'sha': ?sha});
    final resp = await _client
        .put(_fileUrl, headers: {..._headers, 'Content-Type': 'application/json'}, body: body)
        .timeout(_timeout);
    if (resp.statusCode != 200 && resp.statusCode != 201) throw GitHubError(_why(resp.statusCode, setup.label));
    final content = _json(resp.body)['content'];
    final newSha = content is Map ? content['sha'] : null;
    if (newSha is! String) throw GitHubError('GitHub did not say what it saved');
    return newSha;
  }

  static Map _json(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map) return j;
    } on FormatException {
      // below
    }
    throw GitHubError('GitHub answered with something other than JSON');
  }

  static String _why(int status, String what) => switch (status) {
    401 => 'GitHub refused the token',
    403 => 'the token may not do that to $what (it needs Contents: read and write on that repository)',
    404 => '$what is not there, or the token cannot see it',
    409 => '$what changed meanwhile: try again',
    422 => 'GitHub refused the save: the file changed since it was read, load first',
    _ => 'GitHub answered HTTP $status for $what',
  };
}

/// What this TV and the file have done since they last agreed.
enum SyncState {
  /// The repository has no file yet: a Save makes it.
  noFile,

  /// The file is there, and this TV never saved or loaded: nothing is taken unasked.
  neverSynced,

  /// This TV's picks and the file are as they were at the last save or load.
  same,

  /// This TV's picks changed since; the file did not.
  localChanged,

  /// The file changed since; this TV's picks did not: it may be loaded.
  remoteChanged,

  /// Both changed: a Save or a Load decides.
  bothChanged,
}

/// The state from what GitHub holds ([remoteSha], null for no file) and what this TV remembers of its last save or load
/// ([lastSha], [lastHash]) against its picks now ([localHash]).
SyncState syncState({
  required String? remoteSha,
  required String? lastSha,
  required String? lastHash,
  required String localHash,
}) {
  if (remoteSha == null) return SyncState.noFile;
  if (lastSha == null) return SyncState.neverSynced;
  final remote = remoteSha != lastSha;
  final local = localHash != lastHash;
  if (remote && local) return SyncState.bothChanged;
  if (remote) return SyncState.remoteChanged;
  if (local) return SyncState.localChanged;
  return SyncState.same;
}

/// The line the GitHub card shows for a state.
String syncLine(SyncState state) => switch (state) {
  SyncState.noFile => 'GitHub has no picks file yet: Save to GitHub puts this TV\'s there.',
  SyncState.neverSynced => 'GitHub has a picks file this TV has not loaded: Load from GitHub takes it.',
  SyncState.same => 'The same as GitHub.',
  SyncState.localChanged => 'This TV has changes GitHub does not: Save to GitHub keeps them.',
  SyncState.remoteChanged => 'GitHub has newer picks: Load from GitHub takes them.',
  SyncState.bothChanged =>
    'GitHub changed and so did this TV: Save to GitHub keeps this TV\'s, Load from GitHub takes GitHub\'s.',
};

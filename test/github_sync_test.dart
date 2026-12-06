import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nevermore_iptv/core/github_sync.dart';

const setup = GitHubSetup(repo: 'owner/picks', token: 'tok');

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  test('the setup is read from JSON: a repository of the owner/name shape with a token, the default path', () {
    final s = GitHubSetup.fromJson({'repo': ' owner/picks ', 'token': 'tok'})!;
    expect(s.repo, 'owner/picks');
    expect(s.path, 'nevermore-picks.json');
    expect(s.label, 'owner/picks/nevermore-picks.json');
    expect(
      GitHubSetup.fromJson({'repo': 'owner/picks', 'token': 'tok', 'path': '/tv/picks.json'})!.path,
      'tv/picks.json',
    );
    expect(GitHubSetup.fromJson({'repo': 'owner', 'token': 'tok'}), isNull);
    expect(GitHubSetup.fromJson({'repo': 'owner/picks', 'token': ''}), isNull);
    expect(GitHubSetup.fromJson({'repo': 'https://github.com/owner/picks', 'token': 'tok'}), isNull);
    expect(GitHubSetup.fromJson('text'), isNull);
    expect(setup.sameFile(const GitHubSetup(repo: 'owner/picks', token: 'other')), isTrue);
    expect(setup.sameFile(const GitHubSetup(repo: 'owner/other', token: 'tok')), isFalse);
  });

  test('fetch reads the file with the token: its sha and its text, base64 as GitHub wraps it', () async {
    late http.Request seen;
    final client = MockClient((req) async {
      seen = req;
      return _json({
        'sha': 'abc',
        'encoding': 'base64',
        'content': '${base64Encode(utf8.encode('{"nevermore_picks": 1,\n "sources": []}'))}\n',
      });
    });
    final file = await GitHubClient(setup, client: client).fetch();
    expect(file!.sha, 'abc');
    expect(file.text, '{"nevermore_picks": 1,\n "sources": []}');
    expect(seen.url.toString(), 'https://api.github.com/repos/owner/picks/contents/nevermore-picks.json');
    expect(seen.headers['Authorization'], 'Bearer tok');
    expect(seen.headers['Accept'], 'application/vnd.github+json');
    expect(seen.headers['X-GitHub-Api-Version'], '2022-11-28');
  });

  test('a 404 with the repository there is no file yet; a 404 for the repository too names it', () async {
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/contents/nevermore-picks.json')) return _json({'message': 'Not Found'}, 404);
      return _json({'id': 1});
    });
    expect(await GitHubClient(setup, client: client).fetch(), isNull);
    final gone = MockClient((req) async => _json({'message': 'Not Found'}, 404));
    expect(
      () => GitHubClient(setup, client: gone).fetch(),
      throwsA(isA<GitHubError>().having((e) => e.message, 'message', contains('the repository owner/picks'))),
    );
    final refused = MockClient((req) async => _json({'message': 'Bad credentials'}, 401));
    expect(
      () => GitHubClient(setup, client: refused).fetch(),
      throwsA(isA<GitHubError>().having((e) => e.message, 'message', 'GitHub refused the token')),
    );
  });

  test('put sends the text base64 with the sha it writes over and returns the new sha', () async {
    late http.Request seen;
    final client = MockClient((req) async {
      seen = req;
      return _json({
        'content': {'sha': 'new'},
        'commit': {'sha': 'c1'},
      }, 201);
    });
    final sha = await GitHubClient(setup, client: client).put('{"a": 1}', sha: 'old', message: 'Picks');
    expect(sha, 'new');
    expect(seen.method, 'PUT');
    final body = jsonDecode(seen.body) as Map;
    expect(body['sha'], 'old');
    expect(body['message'], 'Picks');
    expect(utf8.decode(base64Decode(body['content'] as String)), '{"a": 1}');
    final stale = MockClient((req) async => _json({'message': 'sha mismatch'}, 422));
    expect(
      () => GitHubClient(setup, client: stale).put('x', sha: 'old', message: 'Picks'),
      throwsA(isA<GitHubError>().having((e) => e.message, 'message', contains('load first'))),
    );
  });

  test('the state at start: what GitHub holds against what this TV remembers', () {
    SyncState at({String? remote, String? lastSha, String? lastHash, String local = 'h1'}) =>
        syncState(remoteSha: remote, lastSha: lastSha, lastHash: lastHash, localHash: local);
    expect(at(), SyncState.noFile);
    expect(at(remote: 's1'), SyncState.neverSynced);
    expect(at(remote: 's1', lastSha: 's1', lastHash: 'h1'), SyncState.same);
    expect(at(remote: 's1', lastSha: 's1', lastHash: 'h0'), SyncState.localChanged);
    expect(at(remote: 's2', lastSha: 's1', lastHash: 'h1'), SyncState.remoteChanged);
    expect(at(remote: 's2', lastSha: 's1', lastHash: 'h0'), SyncState.bothChanged);
    expect(syncLine(SyncState.remoteChanged), contains('Load from GitHub'));
    expect(syncLine(SyncState.bothChanged), contains('Save to GitHub'));
  });
}

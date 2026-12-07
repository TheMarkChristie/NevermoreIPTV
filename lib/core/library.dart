/// Everything this TV knows about its sources: the sources themselves, each one's channel list (kept on the TV and read
/// again twice a day), what is ticked, renamed and moved, the categories the watch screen shows, and the guide. One
/// instance: [library].
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:pointycastle/digests/sha256.dart';

import 'defaults.dart';
import 'github_store.dart';
import 'github_sync.dart';
import 'guide.dart';
import 'model.dart';
import 'picks.dart';
import 'offthread.dart';
import 'reasons.dart';
import 'show_search.dart';
import 'sources.dart';
import 'web.dart';
import 'xtream.dart';

const userAgent = 'Mozilla/5.0';
const catalogMaxAge = Duration(hours: 12);
const accountMaxAge = Duration(minutes: 15);

final library = Library();

/// A channel ready to show and play: its source, its catalogue entry and the name and category it shows under.
class PlayableChannel {
  PlayableChannel(this.source, this.channel, this.name, this.category);

  final Source source;
  final Channel channel;
  final String name;
  final String category;

  String get uid => '${source.id}:${channel.key}';

  /// Free-TV's Ⓖ: plays only from the channel's own country.
  bool get geoBlocked => channel.name.contains('Ⓖ');
}

/// Groups with the same shown name, from any source, are one category.
class Category {
  Category(this.name, this.channels, this.members);

  final String name;
  final List<PlayableChannel> channels;

  /// The groups in it: (source id, group id).
  final List<(String, String)> members;
}

int nowSeconds() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

/// Raised whenever matching changes, so a guide cached by the old rules is read again (2: epgshare01's "(NO,NO)" and
/// "[CODE]" names, 0.5.0; 5: its "(NO,nb-NO)" names, 0.99.10006).
const guideMatcherVersion = 5;

class StreamAddress {
  const StreamAddress(this.url, {required this.hls, required this.headers});

  final String url;
  final bool hls;
  final Map<String, String> headers;
}

class SourceStatus {
  XtreamAccount? account;
  DateTime? accountAt;
  DateTime? readAt;
  String? error;
  bool busy = false;
}

class CheckResult {
  const CheckResult(this.summary, {this.account, this.catalog});

  final String summary;
  final XtreamAccount? account;
  final Catalog? catalog;
}

String formatDate(DateTime d) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day} ${months[d.month - 1]} ${d.year}';
}

String formatTime(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

String formatCount(int n) => n.toString().replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');

String accountLine(XtreamAccount a) {
  final until = a.expires == null ? 'no end date' : 'until ${formatDate(a.expires!)}';
  return '${a.status} $until - ${a.active} of ${a.max} connections in use';
}

class Library extends ChangeNotifier {
  /// [folder]: where this TV's files live (tests give a temporary one; the app its support folder).
  Library({Directory? folder}) : _dir = folder;

  final _store = SourceStore();
  List<Source> sources = [];
  final Map<String, Catalog> catalogs = {};
  final Map<String, Selection> selections = {};
  final Map<String, SourceStatus> status = {};

  /// The categories' order across sources: `<source id>:<group id>`. Groups not in it follow in each source's order.
  List<String> groupOrder = [];

  /// The channel last watched on this TV (`<source id>:<channel key>`).
  String? lastChannel;
  final Map<String, XtreamClient> _clients = {};

  /// Sources saved while their list was being read: read again with the new login once that read ends.
  final Set<String> _refreshAgain = {};

  /// Waiting for a source's first list (the preset code, typed before the list is in).
  final Map<String, Completer<void>> _listRead = {};

  /// One write at a time per file, each through its own temporary name: two writes in flight (a held tick, or the
  /// radio mark and the last channel after play()) no longer share a .part file and tear it (review, 24 Oct 2026).
  final Map<String, Future<void>> _writes = {};
  int _writeSeq = 0;
  final http.Client _http = http.Client();
  Directory? _dir;
  List<Category>? _categories;
  Timer? _tick;

  // the guide
  /// epgshare01 country files ticked in Settings > Guide.
  Set<String> epg = {...defaultEpgCountries};
  List<GuideFile> guideFiles = [];

  // the picks library on GitHub (github_sync.dart)
  /// The repository and token, from the house code or a picks file; null until then.
  GitHubSetup? github;
  final GitHubStore _githubStore = GitHubStore();

  /// The file's sha and this TV's picks fingerprint at the last save or load, and when; null before any.
  String? githubSha;
  String? githubHash;
  DateTime? githubAt;

  /// The card's line about the last check, save or load.
  String? githubNote;

  /// The guide's Web category's sites (set by the watch page) and the guide the house file names for them, read like
  /// any other guide file after the rest (21 Nov 2026).
  List<Channel> webChannels = const [];
  String webGuideUrl = '';

  /// Channel uid -> (index into [_matchLabels], guide channel id, how).
  Map<String, (int, String, String)> guideMatches = {};
  List<String> _matchLabels = [];

  /// Channel uid -> its programmes, three hours back to 36 hours ahead of [guideBuiltAt].
  Map<String, List<Programme>> programmes = {};
  DateTime? guideBuiltAt;
  bool guideBusy = false;

  /// Guide file label -> its channels (id -> display names), for Change guide.
  Map<String, Map<String, List<String>>> _guideNames = {};
  Timer? _rebuildTimer;
  bool _guideAgain = false;

  /// The strongest download asked for while a refresh was running (true: all, null: missing or stale, false: none).
  bool? _againDownload = false;

  Future<Directory> get _folder async => _dir ??= await getApplicationSupportDirectory();

  Future<File> _file(String name) async => File('${(await _folder).path}${Platform.pathSeparator}$name');

  Future<Object?> _readJson(String name) async {
    final f = await _file(name);
    if (!await f.exists()) return null;
    try {
      return await decodeJson(await f.readAsString());
    } on FormatException {
      // not JSON: set aside for a look rather than silently read as nothing
      try {
        await f.rename('${f.path}.bad');
      } catch (_) {
        // left where it is
      }
      debugPrint('$name is not JSON: set aside as $name.bad');
      return null;
    }
  }

  Future<void> _writeJson(String name, Object data) {
    final run = (_writes[name] ?? Future.value()).then((_) async {
      final f = await _file(name);
      final text = await encodeJson(data);
      final part = File('${f.path}.${_writeSeq++}.part');
      await part.writeAsString(text, flush: true);
      await part.rename(f.path);
    });
    _writes[name] = run.then((_) {}, onError: (_) {});
    return run;
  }

  SourceStatus statusOf(String id) => status.putIfAbsent(id, SourceStatus.new);

  Selection selectionOf(String id) => selections.putIfAbsent(id, Selection.new);

  Source? sourceById(String id) => sources.where((s) => s.id == id).firstOrNull;

  XtreamClient clientFor(Source s) =>
      _clients.putIfAbsent(s.id, () => XtreamClient(s.url, s.username, s.password, userAgent: userAgent));

  XtreamClient? firstXtreamClient() {
    final s = sources.where((s) => s.isXtream).firstOrNull;
    return s == null ? null : clientFor(s);
  }

  /// Error text with the source's secrets taken out: a login's username and password in any encoding, and the values
  /// a playlist address carries in its query (get.php?username=...&password=...) or before its host.
  String scrub(Source s, String text) {
    var out = redactSecrets(text);
    if (s.isXtream) return clientFor(s).scrub(out);
    for (final address in [s.url, s.guideUrl]) {
      final uri = Uri.tryParse(address);
      if (uri == null) continue;
      final secret = RegExp(r'user|pass|token|key|secret', caseSensitive: false);
      for (final v in [
        for (final e in uri.queryParameters.entries)
          if (secret.hasMatch(e.key)) e.value,
        uri.userInfo,
      ]) {
        if (v.length >= 3) out = out.replaceAll(v, '***');
      }
    }
    return out;
  }

  @override
  void notifyListeners() {
    _categories = null;
    super.notifyListeners();
  }

  // ---- loading and saving ----

  Future<void> load() async {
    sources = await _store.load();
    for (final s in sources) {
      final cached = await _readJson('catalog-${s.id}.json');
      if (cached is Map) {
        try {
          catalogs[s.id] = Catalog.fromJson(Map<String, dynamic>.from(cached['catalog'] as Map));
          final readAt = int.tryParse('${cached['read_at']}');
          if (readAt != null) statusOf(s.id).readAt = DateTime.fromMillisecondsSinceEpoch(readAt);
        } catch (_) {
          // an unreadable cache is read again from the source below
        }
      }
      selections[s.id] = Selection.fromJson(await _readJson('selection-${s.id}.json'));
    }
    final layout = await _readJson('layout.json');
    if (layout is Map && layout['group_order'] is List) {
      groupOrder = [for (final x in layout['group_order'] as List) '$x'];
    }
    final device = await _readJson('device.json');
    if (device is Map) {
      lastChannel = device['last'] as String?;
      radio = {for (final uid in (device['radio'] is List ? device['radio'] as List : const [])) '$uid'};
      pictureFill = device['fill'] == true;
      siteIcons = {
        for (final e in (device['icons'] is Map ? device['icons'] as Map : const {}).entries) '${e.key}': '${e.value}',
      };
      sitePages = {
        for (final e in (device['pages'] is Map ? device['pages'] as Map : const {}).entries) '${e.key}': '${e.value}',
      };
    }
    final settings = await _readJson('settings.json');
    if (settings is Map && settings['epg'] is List) epg = {for (final c in settings['epg'] as List) '$c'};
    _freeTvAdded = settings is Map && settings['free_tv_added'] == true;
    github = await _githubStore.load();
    if (settings is Map) {
      githubSha = settings['github_sha'] as String?;
      githubHash = settings['github_hash'] as String?;
      final at = int.tryParse('${settings['github_at']}');
      githubAt = at == null ? null : DateTime.fromMillisecondsSinceEpoch(at);
    }
    await _loadGuideCache();
    // every install starts with the free channels (Mark, 19 Oct 2026); once added, a removal is respected
    if (needsFreeTv(addedBefore: _freeTvAdded, sourceUrls: [for (final s in sources) s.url])) {
      await addFreeTv();
    } else if (!_freeTvAdded) {
      _freeTvAdded = true;
      await _saveSettings();
    }
    notifyListeners();
  }

  /// Begins the reading that goes on while the app is open: stale lists now, then lists twice a day, guide files once a
  /// day, the guide read again as its window moves on. Called after a login handed in at start is saved, so the first
  /// read uses it (review, 24 Oct 2026).
  void startRefreshing() {
    unawaited(refreshStale().then((_) => refreshGuide()));
    _tick ??= Timer.periodic(const Duration(minutes: 30), (_) => refreshStale().then((_) => refreshGuide()));
  }

  /// Reads again every source whose list is missing or over 12 hours old, one source at a time.
  Future<void> refreshStale() async {
    for (final id in [for (final s in sources) s.id]) {
      // the source as it is now: one saved or removed meanwhile is not read with its old login
      final s = sourceById(id);
      if (s == null) continue;
      final readAt = statusOf(s.id).readAt;
      if (catalogs[s.id] == null || readAt == null || DateTime.now().difference(readAt) > catalogMaxAge) {
        await refresh(s);
      }
    }
  }

  /// Done when the source's list has been read (or its read has failed); at once when it has one.
  Future<void> whenListRead(String id) {
    if (catalogs[id] != null) return Future.value();
    return (_listRead[id] ??= Completer<void>()).future;
  }

  /// Checks a source before it is saved: a login's account, or a playlist read and counted.
  Future<CheckResult> check(Source s) async {
    if (s.isXtream) {
      final client = XtreamClient(s.url, s.username, s.password, userAgent: userAgent);
      final account = await client.account();
      return CheckResult(accountLine(account), account: account);
    }
    try {
      final catalog = await _readPlaylist(s);
      return CheckResult(
        '${formatCount(catalog.channels.length)} channels in ${catalog.groups.length} groups'
        '${catalog.skipped > 0 ? ', ${formatCount(catalog.skipped)} skipped as unplayable' : ''}',
        catalog: catalog,
      );
    } on XtreamError {
      rethrow;
    } catch (err) {
      // a network error names the address, which can carry the login
      throw XtreamError(scrub(s, '$err'));
    }
  }

  Future<Catalog> _readPlaylist(Source s) async {
    final resp = await _http
        .get(Uri.parse(s.url), headers: {'User-Agent': userAgent})
        .timeout(const Duration(seconds: 60));
    if (resp.statusCode >= 400) throw XtreamError('the playlist address answered HTTP ${resp.statusCode}');
    try {
      return await playlistCatalog(resp.bodyBytes);
    } on FormatException catch (err) {
      throw XtreamError(err.message);
    }
  }

  Future<void> saveSource(Source s, {Catalog? catalog, XtreamAccount? account}) async {
    final i = sources.indexWhere((x) => x.id == s.id);
    if (i >= 0) {
      sources[i] = s;
    } else {
      sources.add(s);
    }
    _clients.remove(s.id);
    // a read of the old login in flight: its result is dropped and the list read again with this one
    if (statusOf(s.id).busy) _refreshAgain.add(s.id);
    await _store.save(sources);
    if (account != null) {
      statusOf(s.id)
        ..account = account
        ..accountAt = DateTime.now();
    }
    if (catalog != null) {
      await _storeCatalog(s, catalog);
    } else {
      notifyListeners();
      unawaited(refresh(s));
    }
  }

  Future<void> removeSource(String id) async {
    final guidesBefore = await _currentGuideFiles();
    sources.removeWhere((s) => s.id == id);
    catalogs.remove(id);
    selections.remove(id);
    status.remove(id);
    _clients.remove(id);
    groupOrder.removeWhere((x) => x.startsWith('$id:'));
    await _store.save(sources);
    for (final name in ['catalog-$id.json', 'selection-$id.json']) {
      final f = await _file(name);
      if (await f.exists()) await f.delete();
    }
    await _writeJson('layout.json', {'group_order': groupOrder});
    // the login's own guide download goes with it
    final keep = {for (final f in await _currentGuideFiles()) f.url};
    for (final f in guidesBefore.where((f) => !keep.contains(f.url))) {
      final file = File(f.path);
      if (await file.exists()) await file.delete();
    }
    guideFiles = [
      for (final f in guideFiles)
        if (keep.contains(f.url)) f,
    ];
    _listRead.remove(id)?.complete();
    notifyListeners();
    scheduleGuideRebuild();
  }

  /// True while [s] is the copy of its source the library holds; a save or a removal during a read makes it false.
  bool _still(Source s) => identical(sourceById(s.id), s);

  Future<void> _storeCatalog(Source s, Catalog catalog) async {
    if (!_still(s)) return;
    final now = DateTime.now();
    catalogs[s.id] = catalog;
    statusOf(s.id)
      ..readAt = now
      ..error = null;
    _listRead.remove(s.id)?.complete();
    notifyListeners();
    await _writeJson('catalog-${s.id}.json', {'read_at': now.millisecondsSinceEpoch, 'catalog': catalog.toJson()});
    scheduleGuideRebuild();
  }

  /// Reads a source's list again (and a login's account). A source saved or removed while its read is in flight has
  /// that read's result dropped (and, if saved, is read again with the new login).
  Future<void> refresh(Source s) async {
    final st = statusOf(s.id);
    if (st.busy) return;
    st
      ..busy = true
      ..error = null;
    notifyListeners();
    try {
      if (s.isXtream) {
        final client = clientFor(s);
        final account = await client.account();
        if (!_still(s)) return;
        st
          ..account = account
          ..accountAt = DateTime.now();
        final groups = await client.liveCategories();
        final streams = await client.liveStreams();
        if (!_still(s)) return;
        await _storeCatalog(s, catalogFromXtream(groups, streams));
      } else {
        final catalog = await _readPlaylist(s);
        if (!_still(s)) return;
        await _storeCatalog(s, catalog);
      }
    } catch (err) {
      if (_still(s)) st.error = scrub(s, err is XtreamError ? err.message : '$err');
    } finally {
      st.busy = false;
      _listRead.remove(s.id)?.complete();
      notifyListeners();
      if (_refreshAgain.remove(s.id)) {
        final current = sourceById(s.id);
        if (current != null) unawaited(refresh(current));
      }
    }
  }

  /// A login's account, read again when it is over 15 minutes old (or [force]).
  Future<XtreamAccount?> account(Source s, {bool force = false}) async {
    if (!s.isXtream) return null;
    final st = statusOf(s.id);
    final at = st.accountAt;
    if (!force && st.account != null && at != null && DateTime.now().difference(at) < accountMaxAge) {
      return st.account;
    }
    try {
      st
        ..account = await clientFor(s).account()
        ..accountAt = DateTime.now();
      notifyListeners();
    } on XtreamError catch (err) {
      st.error = err.message;
    }
    return st.account;
  }

  // ---- Manage channels ----

  /// The Manage screens' changes to one source's selection (see [applyChanges]), saved, and the guide read again for
  /// the new channels once the changes settle.
  Future<void> change(String sourceId, List<Map<String, Object?>> changes) async {
    selections[sourceId] = applyChanges(selectionOf(sourceId), changes);
    notifyListeners();
    await _writeJson('selection-$sourceId.json', selections[sourceId]!.toJson());
    scheduleGuideRebuild();
  }

  /// A source's whole selection replaced (a preset), saved, and the guide read again for it.
  Future<void> setSelection(String sourceId, Selection sel) async {
    selections[sourceId] = sel;
    notifyListeners();
    await _writeJson('selection-$sourceId.json', sel.toJson());
    scheduleGuideRebuild();
  }

  Future<void> setGroup(String sourceId, String groupId, bool on) => change(sourceId, [
    {'group': groupId, 'on': on},
  ]);

  /// Renames every group in a category ("" gives the providers' names back). A name another category has merges them.
  Future<void> renameCategory(Category category, String name) async {
    for (final (sourceId, groupId) in category.members) {
      await change(sourceId, [
        {'group': groupId, 'name': name},
      ]);
    }
  }

  /// Everything this TV was set up with, for a picks file (picks.dart; Mark, 6 Nov 2026: "export and restore the
  /// picks"): the sources with their logins (his choice), each source's picks, the category order, the guide files
  /// ticked, Fit / Fill, the sites' last pages, the radio marks and the GitHub picks library's setup (its token too:
  /// the file is the household's). Not the lists, the guide caches or the house file.
  Map<String, Object?> exportPicks() => {
    'nevermore_picks': picksFormat,
    'exported': DateTime.now().toUtc().toIso8601String(),
    'sources': [for (final s in sources) s.toJson()],
    'selections': {for (final s in sources) s.id: (selections[s.id] ?? Selection()).toJson()},
    'group_order': groupOrder,
    'epg': epg.toList(),
    'fill': pictureFill,
    'pages': sitePages,
    'radio': radio.toList(),
    if (github != null) 'github': github!.toJson(),
  };

  /// This TV made a copy of [data] (another TV's exportPicks, checked with picksProblem first): its sources replaced
  /// by the file's (their lists read again), the picks, the order, the guide files, Fit / Fill, the pages and the
  /// radio marks set. Returns the line for the screen.
  Future<String> restorePicks(Map<String, Object?> data) async {
    final problem = picksProblem(data);
    if (problem != null) throw ArgumentError(problem);
    final incoming = [for (final s in data['sources'] as List) Source.fromJson(Map<String, dynamic>.from(s as Map))];
    for (final s in List.of(sources)) {
      if (!incoming.any((x) => x.id == s.id)) await removeSource(s.id);
    }
    final sels = data['selections'] is Map ? data['selections'] as Map : const {};
    for (final s in incoming) {
      selections[s.id] = Selection.fromJson(sels[s.id]);
      await _writeJson('selection-${s.id}.json', selections[s.id]!.toJson());
      await saveSource(s);
    }
    groupOrder = [for (final x in (data['group_order'] as List? ?? const [])) '$x'];
    await _writeJson('layout.json', {'group_order': groupOrder});
    epg = {
      for (final c in (data['epg'] as List? ?? const []))
        if (epgFiles.containsKey('$c')) '$c',
    };
    // the free-TV start is not wanted over a restored set-up
    _freeTvAdded = true;
    await _saveSettings();
    pictureFill = data['fill'] == true;
    sitePages = {
      for (final e in (data['pages'] is Map ? data['pages'] as Map : const {}).entries) '${e.key}': '${e.value}',
    };
    radio = {for (final uid in (data['radio'] as List? ?? const [])) '$uid'};
    await _saveDevice();
    // the GitHub picks library the file names, when it names one (a file from a TV without it changes nothing)
    final gh = GitHubSetup.fromJson(data['github']);
    if (gh != null) await setGitHub(gh);
    notifyListeners();
    scheduleGuideRebuild();
    unawaited(refreshGuide());
    return 'Restored ${incoming.length} source${incoming.length == 1 ? '' : 's'} with their picks, '
        '${epg.length} guide file${epg.length == 1 ? '' : 's'}; the lists are being read';
  }

  /// The categories' order on the TV, as given.
  Future<void> saveCategoryOrder(List<Category> ordered) async {
    groupOrder = [
      for (final c in ordered)
        for (final (sourceId, groupId) in c.members) '$sourceId:$groupId',
    ];
    notifyListeners();
    await _writeJson('layout.json', {'group_order': groupOrder});
  }

  /// A source's channels whose name, renamed name or number has every word of [query].
  List<Channel> searchChannels(String sourceId, String query, {int limit = 200}) {
    final cat = catalogs[sourceId];
    if (cat == null) return const [];
    final sel = selectionOf(sourceId);
    final words = [
      for (final w in query.toLowerCase().split(RegExp(r'\s+')))
        if (w.isNotEmpty) w,
    ];
    if (words.isEmpty) return const [];
    final out = <Channel>[];
    for (final c in cat.channels) {
      final hay = '${displayName(c, sel)} ${c.name} ${c.number ?? ''}'.toLowerCase();
      if (words.every(hay.contains)) {
        out.add(c);
        if (out.length >= limit) break;
      }
    }
    return out;
  }

  // ---- what the watch screen shows ----

  List<Category> categories() => _categories ??= _buildCategories();

  List<Category> _buildCategories() {
    final entries = <(String, String, List<PlayableChannel>)>[];
    for (final s in sources) {
      final cat = catalogs[s.id];
      if (cat == null) continue;
      final sel = selectionOf(s.id);
      final byGroup = <String, List<Channel>>{};
      for (final c in shownChannels(cat, sel)) {
        byGroup.putIfAbsent(c.group, () => []).add(c);
      }
      for (final g in orderedGroups(cat, sel)) {
        final list = byGroup[g.id];
        if (list == null) continue;
        final name = withoutMarks(groupName(g, sel));
        entries.add((
          '${s.id}:${g.id}',
          name,
          [for (final c in list) PlayableChannel(s, c, withoutMarks(displayName(c, sel)), name)],
        ));
      }
    }
    final pos = {for (var i = 0; i < groupOrder.length; i++) groupOrder[i]: i};
    final indexed = [for (var i = 0; i < entries.length; i++) (i, entries[i])];
    indexed.sort((a, b) {
      final pa = pos[a.$2.$1];
      final pb = pos[b.$2.$1];
      if (pa != null && pb != null) return pa - pb;
      if (pa != null) return -1;
      if (pb != null) return 1;
      return a.$1 - b.$1;
    });
    final merged = <String, Category>{};
    for (final (_, (uid, name, channels)) in indexed) {
      final c = merged.putIfAbsent(name.toLowerCase(), () => Category(name, [], []));
      c.channels.addAll(channels);
      final bar = uid.indexOf(':');
      c.members.add((uid.substring(0, bar), uid.substring(bar + 1)));
    }
    return merged.values.toList();
  }

  int shownCount(String sourceId) {
    final cat = catalogs[sourceId];
    if (cat == null) return 0;
    final sel = selectionOf(sourceId);
    return cat.channels.where((c) => isShown(c, sel)).length;
  }

  // ---- playing ----

  Future<void> setLastChannel(String uid) async {
    if (lastChannel == uid) return;
    lastChannel = uid;
    await _saveDevice();
  }

  /// Channels that played with sound and no picture (Mark, 24 Oct 2026: "I also want to have radio icon if it's a
  /// radio channel"). Playlists do not say which are radio, and names do not either ("Radio Bremen" is television).
  Set<String> radio = {};

  bool isRadio(PlayableChannel ch) => ch.channel.radio || radio.contains(ch.uid);

  /// What playing a channel showed: sound only, or a picture.
  Future<void> markRadio(String uid, bool on) async {
    if (radio.contains(uid) == on) return;
    if (on) {
      radio.add(uid);
    } else {
      radio.remove(uid);
    }
    notifyListeners();
    await _saveDevice();
  }

  /// The picture filling the screen with its edges cut, instead of fitted whole with bars (Mark, 24 Oct 2026, on a
  /// phone: "does not seem to go full size in landscape or portrait mode").
  bool pictureFill = false;

  Future<void> setPictureFill(bool on) async {
    if (pictureFill == on) return;
    pictureFill = on;
    notifyListeners();
    await _saveDevice();
  }

  /// Web site address -> its icon address, found once and kept (every start is a cold one).
  Map<String, String> siteIcons = {};

  Future<void> setSiteIcons(Map<String, String> icons) async {
    siteIcons = Map.of(icons);
    await _saveDevice();
  }

  /// Web site address -> the page it was left on (one of its own, web.dart onSite), where the next open goes
  /// (Mark, 6 Nov 2026: "open a site where you left it"). A held OK on the site opens it from the start.
  Map<String, String> sitePages = {};

  Future<void> setSitePage(String site, String? page) async {
    if (sitePages[site] == page) return;
    if (page == null) {
      sitePages.remove(site);
    } else {
      sitePages[site] = page;
    }
    await _saveDevice();
  }

  Future<void> _saveDevice() => _writeJson('device.json', {
    'last': ?lastChannel,
    'radio': radio.toList(),
    'icons': siteIcons,
    'pages': sitePages,
    'fill': pictureFill,
  });

  Future<StreamAddress> streamFor(PlayableChannel ch) async {
    final s = ch.source;
    if (s.isXtream) {
      final client = clientFor(s);
      // the panel names its stream host in the account answer
      if (!client.knowsServer) await account(s, force: true);
      return StreamAddress(
        client.streamUrl(ch.channel.streamId ?? ch.channel.key, s.output),
        hls: s.output == 'm3u8',
        headers: const {'User-Agent': userAgent},
      );
    }
    final url = ch.channel.url ?? '';
    final path = url.toLowerCase().split('?').first;
    return StreamAddress(
      url,
      hls: path.endsWith('.m3u8') || path.endsWith('.m3u'),
      headers: {
        'User-Agent': ch.channel.userAgent ?? userAgent,
        if (ch.channel.referrer != null) 'Referer': ch.channel.referrer!,
      },
    );
  }

  /// Why a channel did not play, as a title and the detail under it.
  Future<(String, String)> explainFailure(PlayableChannel ch, String error) async {
    final reason = scrub(ch.source, error);
    if (ch.source.isXtream) {
      // the account answer explains a refused stream, but a dead network must not hold the card up for long
      final a = await account(ch.source, force: true).timeout(const Duration(seconds: 5), onTimeout: () => null);
      if (a != null && a.active >= a.max) {
        return ('Both connections are in use (${a.active} of ${a.max})', 'Stop watching on another TV and try again.');
      }
    }
    if (ch.geoBlocked && RegExp(r'403|BAD_HTTP_STATUS|Source error').hasMatch(reason)) {
      return ('Blocked outside its own country', 'This channel only plays in the country it comes from.');
    }
    return ('This channel did not play', '${friendlyReason(reason)}\n${rawReason(reason)}');
  }

  /// Shows on the channels shown here, matching [query] (see [searchShows]), with their channels.
  List<(PlayableChannel, ShowHit)> findShows(String query) {
    final byUid = {
      for (final c in categories())
        for (final ch in c.channels) ch.uid: ch,
    };
    return [
      for (final hit in searchShows(programmes, query, nowSeconds()))
        if (byUid[hit.uid] != null) (byUid[hit.uid]!, hit),
    ];
  }

  // ---- the guide ----

  String _scrubAll(String text) {
    var out = text;
    for (final s in sources.where((s) => s.isXtream)) {
      out = clientFor(s).scrub(out);
    }
    return out;
  }

  Future<List<GuideFile>> _currentGuideFiles() async {
    final folder = (await _folder).path;
    final out = <GuideFile>[];
    void add(String label, String url, {bool secret = false}) {
      if (url.isEmpty || out.any((f) => f.url == url)) return;
      out.add(
        guideFiles.where((f) => f.url == url).firstOrNull ??
            GuideFile(
              label: label,
              url: url,
              path: '$folder${Platform.pathSeparator}guide-${fileKey(url)}.dat',
              secret: secret,
            ),
      );
    }

    for (final s in sources.where((s) => s.isXtream)) {
      add('${s.name} guide', clientFor(s).guideUrl(), secret: true);
    }
    for (final s in sources.where((s) => !s.isXtream)) {
      if (s.guideUrl.isNotEmpty) add(guideLabelFor(s.guideUrl), s.guideUrl);
      for (final u in usableHeaderGuides(catalogs[s.id]?.guideUrls ?? const [])) {
        add(guideLabelFor(u), u);
      }
    }
    for (final code in epgCountries.keys) {
      if (epg.contains(code)) add('epgshare01 ${epgFileFor(code)}', epgshareUrl(code));
    }
    if (webChannels.isNotEmpty) add('Web guide', webGuideUrl);
    for (final f in out) {
      if (f.downloadedAt != null) continue;
      final file = File(f.path);
      if (await file.exists()) {
        final st = await file.stat();
        f
          ..downloadedAt = st.modified
          ..size = st.size;
      }
    }
    return out;
  }

  /// Fetches the guide files ([download] true: all; null: missing or a day old; false: none), then reads them for the
  /// channels shown when anything changed or the last read is over six hours old.
  Future<void> refreshGuide({bool? download}) async {
    if (guideBusy) {
      // asked again while busy (a change settled during a download, a file ticked): once more afterwards, with the
      // strongest download asked for meanwhile (a file ticked during a read was never fetched before, 24 Oct 2026)
      _guideAgain = true;
      if (download == true || (download == null && _againDownload == false)) _againDownload = download;
      return;
    }
    guideBusy = true;
    notifyListeners();
    try {
      // a file the channels showing call for is ticked here, and fetched now when this was only a rebuild
      if (await _followPicks() && download == false) download = null;
      guideFiles = await _currentGuideFiles();
      // the counts from the last read until the files are read again (a cold start showed "0 channels" in Settings)
      for (final f in guideFiles) {
        if (f.channels == 0) f.channels = _builtCounts[fileKey(f.url)] ?? 0;
      }
      var changed = download == false;
      for (final f in guideFiles) {
        if (download == true || (download == null && f.stale)) {
          f.busy = true;
          notifyListeners();
          try {
            await downloadGuideFile(f, userAgent: userAgent);
            changed = true;
          } catch (err) {
            f.error = _scrubAll(err is HttpException ? err.message : '$err');
          }
          f.busy = false;
          notifyListeners();
        }
      }
      // the files on hand against the ones the cached guide was built from (kept in the cache, so a cold start with a
      // fresh cache reads nothing again: every start is a cold one since 0.7.1)
      final onHand = [
        for (final f in guideFiles)
          if (f.downloadedAt != null && File(f.path).existsSync()) fileKey(f.url),
      ];
      if (!_sameList(onHand, _builtFiles)) changed = true;
      final built = guideBuiltAt;
      if (changed || built == null || DateTime.now().difference(built) > const Duration(hours: 6)) {
        await _rebuildGuide();
      }
    } catch (err) {
      debugPrint('guide: ${_scrubAll('$err')}');
    } finally {
      guideBusy = false;
      notifyListeners();
      if (_guideAgain) {
        _guideAgain = false;
        final again = _againDownload;
        _againDownload = false;
        if (again == false) {
          scheduleGuideRebuild();
        } else {
          unawaited(refreshGuide(download: again));
        }
      }
    }
  }

  /// The Web category's sites and their guide (the house file's "web_guide"): fetched and read with the rest when
  /// either changes.
  void setWebGuide(List<Channel> channels, String url) {
    String sig(List<Channel> list) => [for (final c in list) '${c.key}|${c.name}|${c.guideId}'].join('\n');
    if (url == webGuideUrl && sig(channels) == sig(webChannels)) return;
    webChannels = channels;
    webGuideUrl = url;
    unawaited(refreshGuide());
  }

  /// After the selection changes: read the guide again for the new channels, once the changes settle.
  void scheduleGuideRebuild() {
    _rebuildTimer?.cancel();
    _rebuildTimer = Timer(const Duration(seconds: 15), () => refreshGuide(download: false));
  }

  Future<void> _rebuildGuide() async {
    final files = [
      for (final f in guideFiles)
        if (f.downloadedAt != null && File(f.path).existsSync()) f,
    ];
    final input = [
      for (final s in sources)
        if (catalogs[s.id] != null)
          GuideChannels(s.id, shownChannels(catalogs[s.id]!, selectionOf(s.id)), selectionOf(s.id)),
      if (webChannels.isNotEmpty) GuideChannels(webSourceId, webChannels, Selection()),
    ];
    final build = await buildGuide([for (final f in files) (f.label, f.path)], input, nowSeconds());
    for (var i = 0; i < files.length; i++) {
      final kept = files[i].error?.startsWith('unreadable') == true ? null : files[i].error;
      files[i]
        ..channels = build.names[i].length
        // a file with bytes and no channels is a page (a login notice, a challenge) saved as a guide
        ..error =
            build.errors[i] ?? (files[i].size > 0 && build.names[i].isEmpty ? 'no channels in it: not a guide?' : kept);
    }
    _matchLabels = [for (final f in files) f.label];
    _guideNames = {for (var i = 0; i < files.length; i++) files[i].label: build.names[i]};
    guideMatches = build.matches;
    programmes = build.programmes;
    guideBuiltAt = DateTime.fromMillisecondsSinceEpoch(build.builtAt * 1000);
    _builtFiles = [for (final f in files) fileKey(f.url)];
    _builtCounts = {for (final f in files) fileKey(f.url): f.channels};
    notifyListeners();
    await _writeJson('guide-cache.json', {
      'built_at': build.builtAt,
      'matcher': guideMatcherVersion,
      'files': _builtFiles,
      'counts': _builtCounts,
      'labels': _matchLabels,
      'matches': {
        for (final e in guideMatches.entries) e.key: [e.value.$1, e.value.$2, e.value.$3],
      },
      'programmes': {
        for (final e in programmes.entries)
          e.key: [
            for (final p in e.value) [p.start, p.stop, p.title, p.sub, p.desc, p.category],
          ],
      },
    });
  }

  Future<void> _loadGuideCache() async {
    final cache = await _readJson('guide-cache.json');
    if (cache is! Map) return;
    try {
      _matchLabels = [for (final l in (cache['labels'] as List? ?? const [])) '$l'];
      guideMatches = {
        for (final e in (cache['matches'] as Map? ?? const {}).entries)
          '${e.key}': ((e.value as List)[0] as int, '${(e.value as List)[1]}', '${(e.value as List)[2]}'),
      };
      programmes = {
        for (final e in (cache['programmes'] as Map? ?? const {}).entries)
          '${e.key}': [
            for (final p in e.value as List)
              Programme((p as List)[0] as int, p[1] as int, '${p[2]}', '${p[3]}', '${p[4]}', '${p[5]}'),
          ],
      };
      final built = cache['built_at'];
      // a guide matched by an older matcher is shown, but read again at once (guideBuiltAt left empty)
      if (built is int && cache['matcher'] == guideMatcherVersion) {
        guideBuiltAt = DateTime.fromMillisecondsSinceEpoch(built * 1000);
        _builtFiles = [for (final k in (cache['files'] is List ? cache['files'] as List : const [])) '$k'];
        _builtCounts = {
          for (final e in (cache['counts'] is Map ? cache['counts'] as Map : const {}).entries)
            '${e.key}': e.value is num ? (e.value as num).toInt() : 0,
        };
      }
    } catch (_) {
      programmes = {};
      guideMatches = {};
    }
  }

  /// The guide files (by [fileKey]) the guide on hand was built from, and the channels each held.
  List<String> _builtFiles = [];
  Map<String, int> _builtCounts = {};

  static bool _sameList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// The epgshare01 files the channels showing call for: one per country the channels say they belong to (the picks
  /// page's rule too, server.py needed_epg).
  Set<String> neededEpg() {
    final out = <String>{};
    for (final s in sources) {
      final cat = catalogs[s.id];
      if (cat == null) continue;
      final sel = selectionOf(s.id);
      for (final c in cat.channels) {
        final code = epgCodeForCountry(c.country);
        if (code != null && !out.contains(code) && isShown(c, sel)) out.add(code);
      }
    }
    return out;
  }

  /// The files the picks call for, ticked (Mark, 7 Dec 2026: "if the channels are selected that it auto gets the EPG
  /// for it"); a file ticked by hand stays. True when one was added. A file added this way is not an own change for
  /// the GitHub check: the file's picks call for it, so a TV in step with the file stays in step.
  Future<bool> _followPicks() async {
    final needed = neededEpg().difference(epg);
    if (needed.isEmpty) return false;
    final inStep = githubHash != null && githubHash == picksHash();
    epg.addAll(needed);
    if (inStep) githubHash = picksHash();
    await _saveSettings();
    notifyListeners();
    return true;
  }

  Future<void> setEpg(String code, bool on) async {
    if (on) {
      epg.add(code);
    } else {
      epg.remove(code);
    }
    notifyListeners();
    await _saveSettings();
    unawaited(refreshGuide());
  }

  bool _freeTvAdded = false;

  Future<void> _saveSettings() => _writeJson('settings.json', {
    'epg': epg.toList(),
    'free_tv_added': _freeTvAdded,
    'github_sha': ?githubSha,
    'github_hash': ?githubHash,
    'github_at': ?githubAt?.millisecondsSinceEpoch,
  });

  // ---- the picks library on GitHub (github_sync.dart) -------------------------------------------------------------

  /// The repository and token this TV uses; a different repository or file forgets the last save or load.
  Future<void> setGitHub(GitHubSetup? setup) async {
    final before = github;
    github = setup;
    await _githubStore.save(setup);
    if (setup == null || before == null || !before.sameFile(setup)) {
      githubSha = githubHash = null;
      githubAt = null;
      githubNote = null;
    }
    notifyListeners();
    await _saveSettings();
  }

  /// This TV's picks as the file GitHub gets: the picks file, laid out.
  String picksText() => const JsonEncoder.withIndent(' ').convert(exportPicks());

  /// This TV's picks as a fingerprint: the picks file without its export time and the sites' last pages, which change
  /// without the picks changing.
  String picksHash() {
    final m = exportPicks()
      ..remove('exported')
      ..remove('pages');
    final digest = SHA256Digest().process(Uint8List.fromList(utf8.encode(jsonEncode(m))));
    return [for (final b in digest) b.toRadixString(16).padLeft(2, '0')].join();
  }

  GitHubClient _githubClient(GitHubSetup setup) => GitHubClient(setup, client: _http, userAgent: 'NevermoreIPTV');

  /// Settings > GitHub > Save: this TV's picks become the file, over the one there. The line for the screen.
  Future<String> saveToGitHub() async {
    final setup = github;
    if (setup == null) throw GitHubError('No GitHub repository is set up on this TV');
    final client = _githubClient(setup);
    final current = await client.fetch();
    githubSha = await client.put(picksText(), sha: current?.sha, message: 'Picks saved from the TV');
    githubHash = picksHash();
    githubAt = DateTime.now();
    githubNote = syncLine(SyncState.same);
    notifyListeners();
    await _saveSettings();
    return 'Saved to ${setup.label}.';
  }

  /// Settings > GitHub > Load: the file replaces this TV's sources and picks. The line for the screen.
  Future<String> loadFromGitHub() async {
    final setup = github;
    if (setup == null) throw GitHubError('No GitHub repository is set up on this TV');
    final file = await _githubClient(setup).fetch();
    if (file == null) {
      throw GitHubError('${setup.label} is not there yet: Save to GitHub on the TV whose picks are right');
    }
    return _takeGitHubFile(file);
  }

  Future<String> _takeGitHubFile(GitHubFile file) async {
    Object? data;
    try {
      data = jsonDecode(file.text);
    } on FormatException {
      throw GitHubError('The file on GitHub is not JSON');
    }
    final problem = picksProblem(data);
    if (problem != null) throw GitHubError('The file on GitHub is not a picks file: $problem');
    final line = await restorePicks(Map<String, Object?>.from(data as Map));
    githubSha = file.sha;
    githubHash = picksHash();
    githubAt = DateTime.now();
    githubNote = syncLine(SyncState.same);
    notifyListeners();
    await _saveSettings();
    return line;
  }

  /// At start: the file on GitHub against this TV (syncState). Loads it when only GitHub changed; returns the line
  /// for the notice, or null when there is nothing to say. Never throws: a failure goes on the card.
  Future<String?> checkGitHub() async {
    final setup = github;
    if (setup == null) return null;
    try {
      final file = await _githubClient(setup).fetch();
      final state = syncState(remoteSha: file?.sha, lastSha: githubSha, lastHash: githubHash, localHash: picksHash());
      githubNote = syncLine(state);
      switch (state) {
        case SyncState.remoteChanged:
          final line = await _takeGitHubFile(file!);
          return 'Picks loaded from GitHub: $line';
        case SyncState.neverSynced:
          return 'GitHub has picks this TV has not loaded: Settings > GitHub';
        case SyncState.bothChanged:
          return 'GitHub has other picks and this TV has its own changes: Settings > GitHub';
        case SyncState.noFile:
        case SyncState.same:
        case SyncState.localChanged:
          return null;
      }
    } on GitHubError catch (err) {
      githubNote = err.message;
    } catch (err) {
      githubNote = 'GitHub could not be reached: $err';
    } finally {
      notifyListeners();
    }
    return null;
  }

  bool get hasFreeTv => sources.any((s) => s.url.trim() == freeTvUrl);

  /// The free channels: the Free-TV playlist, its usual groups ticked (and this TV's country's), read in the background.
  Future<void> addFreeTv() async {
    if (hasFreeTv) return;
    final source = Source(id: Source.newId(), kind: SourceKind.m3u, name: freeTvName, url: freeTvUrl);
    // an M3U group's id is its name, so the ticks can be set before the list is read
    selections[source.id] = applyChanges(Selection(), [
      for (final g in defaultFreeTvGroups(Platform.localeName)) {'group': g, 'on': true},
    ]);
    await _writeJson('selection-${source.id}.json', selections[source.id]!.toJson());
    await saveSource(source);
    // marked only once the source is saved: a process ended between the two (Home at the first start) must not leave a
    // TV that never gets its channels
    _freeTvAdded = true;
    await _saveSettings();
  }

  List<Programme> programmesFor(String uid) => programmes[uid] ?? const [];

  (Programme?, Programme?) nowNextFor(String uid) => nowNext(programmes[uid], nowSeconds());

  /// "BBCOneScotland.uk - My provider guide - by guide id", or null when the channel has no guide.
  String? guideMatchText(String uid) {
    final m = guideMatches[uid];
    if (m == null) return null;
    final (src, id, how) = m;
    final label = src < _matchLabels.length ? _matchLabels[src] : '?';
    final by = switch (how) {
      'manual' => 'picked by hand',
      'id' => 'by guide id',
      _ => 'by name',
    };
    return '$id - $label - $by';
  }

  /// Guide channels for Change guide, across every guide file (the provider's first).
  Future<List<({String source, int sourceIndex, String id, String name})>> searchGuide(String query) async {
    if (_guideNames.isEmpty) {
      final files = [
        for (final f in guideFiles)
          if (f.downloadedAt != null && File(f.path).existsSync()) f,
      ];
      final names = await readGuideNames([for (final f in files) f.path]);
      _guideNames = {for (var i = 0; i < files.length; i++) files[i].label: names[i]};
    }
    return searchGuideChannels([for (final e in _guideNames.entries) GuideSource(e.key, e.value)], query);
  }

  @override
  void dispose() {
    _tick?.cancel();
    _rebuildTimer?.cancel();
    super.dispose();
  }

  // ---- from the install script ----

  /// A source handed over by tools\install.ps1: replaces the source of the same name, else adds one.
  Future<Source?> applySetup(Map<Object?, Object?> setup) async {
    final kind = setup['kind'] == 'm3u' ? SourceKind.m3u : SourceKind.xtream;
    final url = normalAddress('${setup['url'] ?? ''}');
    if (url.isEmpty) return null;
    final name = '${setup['name'] ?? ''}'.trim().isEmpty
        ? (kind == SourceKind.m3u ? 'Playlist' : 'My provider')
        : '${setup['name']}'.trim();
    final existing = sources.where((s) => s.name == name).firstOrNull;
    final source = Source(
      id: existing?.id ?? Source.newId(),
      kind: kind,
      name: name,
      url: url,
      username: '${setup['username'] ?? ''}',
      password: '${setup['password'] ?? ''}',
      guideUrl: '${setup['guide'] ?? ''}',
      output: existing?.output ?? 'ts',
    );
    await saveSource(source);
    return source;
  }
}

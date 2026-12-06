/// Settings: Sources (what each holds; Manage channels, Refresh now, Edit, Remove; Add a source), Categories on the TV,
/// and the Guide (what each guide file holds, the free country files, Refresh guide now). A preset code typed here with
/// the number keys sets a source's channels (presets.dart).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/github_sync.dart';
import '../core/guide.dart';
import '../core/library.dart';
import '../core/preset_lock.dart';
import '../core/presets.dart';
import '../core/site_logins.dart';
import '../core/sources.dart';
import '../core/updates.dart';
import '../core/xtream.dart';
import 'add_source_page.dart';
import 'categories_page.dart';
import 'manage_source_page.dart';
import 'phone_page.dart';
import 'tv.dart';
import 'vpn_card.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  /// The number keys pressed on this page, for a preset's code; shown as dots for a few seconds, so a press that went
  /// nowhere can be told from one that did.
  String _typed = '';
  Timer? _typedTimer;
  bool _noSuchCode = false;

  /// Endings of the typed digits already tried against a locked preset (an unlock takes a second).
  final _tried = <String>{};

  /// Whether this copy has presets at all (the house file): the Enter a code button shows only then.
  bool _hasPresets = false;

  @override
  void initState() {
    super.initState();
    unawaited(
      loadPresets().then((p) {
        if (mounted) setState(() => _hasPresets = p.isNotEmpty);
      }),
    );
    unawaited(updater.checkIfDue());
  }

  @override
  void dispose() {
    _typedTimer?.cancel();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    // the remote's number keys (or a keyboard's): "1", or "Numpad 1" without a character
    final key = event.character ?? event.logicalKey.keyLabel.replaceFirst('Numpad ', '');
    if (event is! KeyDownEvent || !RegExp(r'^\d$').hasMatch(key)) return KeyEventResult.ignored;
    _typed = '$_typed$key';
    if (_typed.length > 16) _typed = _typed.substring(_typed.length - 16);
    _typedTimer?.cancel();
    _typedTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(_clearTyped);
    });
    setState(() => _noSuchCode = false);
    unawaited(_tryCode(_typed));
    return KeyEventResult.handled;
  }

  void _clearTyped() {
    _typed = '';
    _noSuchCode = false;
    _tried.clear();
  }

  Future<void> _tryCode(String typed) async {
    final presets = await loadPresets();
    if (!mounted) return;
    // every preset the digits open, in file order (several share one code when the house has a second provider,
    // 0.99.10005): a plain code by the last digits; a locked preset tried with the last digits, as many as its code
    // has, once they are there and once only - per preset, as two locks may be the same length
    final found = <(Preset, PresetLogin?)>[];
    for (final p in presets) {
      if (p.code != null) {
        if (typed.endsWith(p.code!)) found.add((p, null));
        continue;
      }
      final lock = p.lock;
      if (lock == null || typed.length < lock.length) continue;
      final tail = typed.substring(typed.length - lock.length);
      if (!_tried.add('${p.name}:$tail')) continue;
      final login = await unlockPreset(lock, tail);
      if (!mounted) return;
      if (login != null) found.add((p, login));
    }
    if (found.isEmpty) {
      // eight digits or more and nothing matches: say so (a slip of the finger, or a copy built without presets)
      if (typed.length >= 8) setState(() => _noSuchCode = true);
      return;
    }
    _typedTimer?.cancel();
    setState(_clearTyped);
    for (final (p, login) in found) {
      await _applyPreset(p, login: login);
      if (!mounted) return;
    }
  }

  /// The code typed on the TV keyboard: most remotes have no number keys (Mark, 24 Oct 2026: "the hidden code doesn
  /// really work as most devices do not have a number pad").
  Future<void> _askCode() async {
    final code = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => const TextEntryPage(
          label: 'Code',
          initial: '',
          keyboard: TextInputType.number,
          hint: 'The code for this TV\'s channel picks',
        ),
      ),
    );
    if (code == null || code.trim().isEmpty || !mounted) return;
    var found = <(Preset, PresetLogin?)>[];
    final presets = await loadPresets();
    if (!mounted) return;
    // a locked preset takes a second or more to open; every preset the code opens is applied, one after the other
    final ok = await _waitFor('Checking the code...', presetsForCode(presets, code).then((f) => found = f));
    if (!mounted) return;
    if (!ok || found.isEmpty) {
      await _tell('No preset has that code', 'Check the code and try again.');
      return;
    }
    for (final (p, login) in found) {
      await _applyPreset(p, login: login);
      if (!mounted) return;
    }
  }

  /// The preset's channels on its source; without that source yet, Add a source opens with its name and server, and
  /// the list is waited for once the login is saved. The viewer confirms before the ticks are replaced.
  Future<void> _applyPreset(Preset p, {PresetLogin? login}) async {
    // the Web sites' sign-ins that came with the code are kept first, whatever the provider says next
    if (login != null && login.sites.isNotEmpty) {
      await siteLogins.rememberHosts(login.sites);
      if (!mounted) return;
    }
    if (login?.github != null) {
      await library.setGitHub(login!.github);
      if (!mounted) return;
    }
    var source = presetSource(p, library.sources);
    if (source == null && login != null) {
      // the login came with the code: the source is added here, checked with the provider first
      Source? added;
      String? why;
      final ok = await _waitFor('Signing in to ${p.name}...', () async {
        try {
          added = await addPresetSource(library, p, login);
        } on XtreamError catch (err) {
          why = err.message;
        } catch (err) {
          why = '$err';
        }
      }());
      if (!mounted) return;
      if (!ok || added == null) {
        await _tell('${p.name} did not take the login', why ?? 'It did not answer in time.');
        return;
      }
      source = added;
    }
    if (source == null) {
      Source? added;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => AddSourcePage(
            template: Source(id: '', kind: SourceKind.xtream, name: p.name, url: p.server ?? ''),
            onSaved: (s) => added = s,
          ),
        ),
      );
      source = added;
      if (source == null || !mounted) return;
    }
    final id = source.id;
    if (p.groups.isEmpty) {
      // a connection only (no groups in the preset): the channels are picked on the source's card
      await tickPresetGuides(library, p);
      if (!mounted) return;
      await _tell('${source.name} is connected', 'Pick its channels with Manage channels on its card.');
      return;
    }
    if (library.catalogs[id] == null) {
      final read = await _waitFor('Reading the channel list of ${source.name}...', library.whenListRead(id));
      if (!mounted) return;
      if (!read || library.catalogs[id] == null) {
        final why = library.statusOf(id).error;
        await _tell(
          source.name,
          'Its channel list could not be read${why == null ? '' : ': $why'}. '
          'Press Refresh now on its card, then type the code again.',
        );
        return;
      }
    }
    final result = applyPreset(library.catalogs[id]!, p, previous: library.selectionOf(id));
    if (result.shown == 0) {
      await _tell(
        'Nothing matched',
        'The preset names ${result.missing.join(', ')}, which the provider does not have now. '
            'The channels are left as they were.',
      );
      return;
    }
    final sel = result.selection;
    final categories = {for (final g in sel.groupOrder) (sel.groupNames[g] ?? g).toLowerCase()}.length;
    final yes = await _ask(
      'Set ${source.name} to the ${p.name} channels?',
      '${formatCount(result.shown)} channels in $categories categories replace the ticks on this login. '
          'Your own renames and guide picks are kept.'
          '${result.missing.isEmpty ? '' : '\n\nNot at the provider now: ${result.missing.join(', ')}.'}',
    );
    if (yes != true || !mounted) return;
    await library.setSelection(id, sel);
    await tickPresetGuides(library, p);
    if (!mounted) return;
    await _tell(
      '${source.name}: your channels are set',
      '${formatCount(result.shown)} channels in $categories categories.',
    );
  }

  /// A dialog with a spinner while [future] runs (up to 90 s); true when it finished in time.
  Future<bool> _waitFor(String message, Future<void> future) async {
    final nav = Navigator.of(context);
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => PopScope(
          canPop: false,
          child: AlertDialog(
            backgroundColor: tvSurface,
            content: Row(
              children: [
                const CircularProgressIndicator(),
                const SizedBox(width: 16),
                Expanded(child: Text(message)),
              ],
            ),
          ),
        ),
      ),
    );
    var done = true;
    try {
      await future.timeout(const Duration(seconds: 90));
    } on TimeoutException {
      done = false;
    }
    if (mounted) nav.pop();
    return done;
  }

  Future<bool?> _ask(String title, String body) => showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: tvSurface,
      title: Text(title),
      content: Text(body),
      actions: [
        TvButton(label: 'Cancel', autofocus: true, onPressed: () => Navigator.of(context).pop(false)),
        TvButton(label: 'Set them', onPressed: () => Navigator.of(context).pop(true)),
      ],
    ),
  );

  Future<void> _tell(String title, String body) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: tvSurface,
      title: Text(title),
      content: Text(body),
      actions: [TvButton(label: 'OK', autofocus: true, onPressed: () => Navigator.of(context).pop())],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final margin = overscanOf(context);
    return KeepAwake(
      child: ListenableBuilder(
        listenable: library,
        builder: (context, _) => Scaffold(
          backgroundColor: tvBackground,
          body: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _onKey,
            child: Stack(
              children: [
                Padding(
                  padding: margin,
                  child: ListView(
                    children: [
                      Row(
                        children: [
                          Expanded(child: Text('Settings', style: text.headlineSmall)),
                          TvButton(
                            label: 'Back to TV',
                            autofocus: library.sources.isEmpty,
                            onPressed: () => Navigator.of(context).pop(),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text('Sources', style: text.titleMedium),
                      const SizedBox(height: 6),
                      for (final (i, s) in library.sources.indexed) _SourceCard(source: s, first: i == 0),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          TvButton(
                            label: 'Add a source',
                            onPressed: () =>
                                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddSourcePage())),
                          ),
                          TvButton(
                            label: 'Categories on the TV',
                            onPressed: () =>
                                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CategoriesPage())),
                          ),
                          // the free channels every install starts with, back after a removal
                          if (!library.hasFreeTv)
                            TvButton(label: 'Add the free channels (Free-TV)', onPressed: library.addFreeTv),
                          if (_hasPresets)
                            TvButton(
                              onPressed: _askCode,
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [Icon(Icons.key, size: 18), SizedBox(width: 6), Text('Enter a code')],
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      const _GuideCard(),
                      const SizedBox(height: 12),
                      const _PictureCard(),
                      const SizedBox(height: 12),
                      const _PhoneCard(),
                      const SizedBox(height: 12),
                      const _GitHubCard(),
                      const SizedBox(height: 12),
                      const VpnCard(),
                      const SizedBox(height: 12),
                      const _UpdateCard(),
                    ],
                  ),
                ),
                if (_typed.isNotEmpty)
                  Positioned(
                    right: margin.right,
                    bottom: margin.bottom,
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        decoration: BoxDecoration(color: tvSurface, borderRadius: BorderRadius.circular(10)),
                        child: Text(
                          _noSuchCode ? '${'•' * _typed.length}   no preset has that code' : '•' * _typed.length,
                          style: text.bodyMedium,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GuideCard extends StatelessWidget {
  const _GuideCard();

  // its own listener: a const card is not rebuilt with the page, so a tick did not show (Mark, 24 Oct 2026: "I cannot
  // tick or untick the guides")
  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: library, builder: (context, _) => _card(context));

  Widget _card(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final built = library.guideBuiltAt;
    final withGuide = library.programmes.values.where((p) => p.isNotEmpty).length;
    final shown = library.sources.fold<int>(0, (n, s) => n + library.shownCount(s.id));
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: tvSurface, borderRadius: BorderRadius.circular(10)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Guide', style: text.titleMedium),
          const SizedBox(height: 4),
          Text(
            library.guideBusy
                ? 'Reading the guide...'
                : built == null
                ? 'Not read yet'
                : 'Read ${formatDate(built)} at ${formatTime(built)}: '
                      '${formatCount(withGuide)} of ${formatCount(shown)} shown channels have programmes',
            style: text.bodyMedium?.copyWith(color: tvMuted),
          ),
          const SizedBox(height: 6),
          for (final f in library.guideFiles)
            Text(
              '${f.label}: ${f.busy
                  ? 'downloading...'
                  : f.downloadedAt == null
                  ? 'not downloaded'
                  : '${(f.size / 1048576).toStringAsFixed(1)} MB, '
                        '${formatCount(f.channels)} channels, fetched ${formatDate(f.downloadedAt!)} ${formatTime(f.downloadedAt!)}'}'
              '${f.error == null ? '' : '  -  ${f.error}'}',
              style: (f.error == null ? text.bodySmall : text.bodyMedium)?.copyWith(
                color: f.error == null ? tvMuted : tvAlert,
              ),
            ),
          const SizedBox(height: 10),
          Text('Free guides from epgshare01 (they fill the gaps in a provider\'s guide):', style: text.bodySmall),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final e in epgCountries.entries)
                TvButton(
                  selected: library.epg.contains(e.key),
                  onPressed: () => library.setEpg(e.key, !library.epg.contains(e.key)),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(library.epg.contains(e.key) ? Icons.check_box : Icons.check_box_outline_blank, size: 18),
                      const SizedBox(width: 6),
                      Text(e.value),
                    ],
                  ),
                ),
              // stays enabled while reading: a button that disables itself drops the focus to the top of the page
              TvButton(
                label: library.guideBusy ? 'Reading...' : 'Refresh guide now',
                onPressed: () {
                  if (!library.guideBusy) unawaited(library.refreshGuide(download: true));
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({required this.source, this.first = false});

  final Source source;

  /// The first card's Manage channels takes the focus when Settings opens.
  final bool first;

  List<String> _lines() {
    final st = library.statusOf(source.id);
    final cat = library.catalogs[source.id];
    final sel = library.selectionOf(source.id);
    final lines = <String>[];
    if (cat != null) {
      final ticked = cat.groups.where((g) => sel.groups[g.id] ?? false).length;
      lines.add(
        '${formatCount(library.shownCount(source.id))} of ${formatCount(cat.channels.length)} channels shown, '
        '$ticked of ${cat.groups.length} groups ticked'
        '${cat.skipped > 0 ? ', ${formatCount(cat.skipped)} skipped as unplayable' : ''}',
      );
    }
    final account = st.account;
    if (account != null) lines.add(accountLine(account));
    if (st.busy) {
      lines.add('Reading the channel list...');
    } else if (st.readAt != null) {
      lines.add(
        'List read ${formatDate(st.readAt!)} at ${formatTime(st.readAt!)}'
        '${source.isXtream ? ' - streams as ${source.output == 'ts' ? 'TS' : 'HLS'}' : ''}',
      );
    }
    if (st.error != null) lines.add('Last read failed: ${st.error}');
    return lines;
  }

  Future<void> _remove(BuildContext context) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: tvSurface,
        title: Text('Remove ${source.name}?'),
        content: const Text('Its login, channel list, guide download and ticks are removed from this TV.'),
        actions: [
          TvButton(label: 'Cancel', autofocus: true, onPressed: () => Navigator.of(context).pop(false)),
          TvButton(label: 'Remove', onPressed: () => Navigator.of(context).pop(true)),
        ],
      ),
    );
    if (yes == true) await library.removeSource(source.id);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: tvSurface, borderRadius: BorderRadius.circular(10)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${source.name}  -  ${source.isXtream ? 'Xtream Codes login' : 'M3U link'}', style: text.titleMedium),
          const SizedBox(height: 4),
          // 14sp, not 12: these lines are read from the sofa
          for (final line in _lines())
            Text(
              line,
              style: text.bodyMedium?.copyWith(color: line.startsWith('Last read failed') ? tvAlert : tvMuted),
            ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              TvButton(
                label: 'Manage channels',
                autofocus: first,
                onPressed: () =>
                    Navigator.of(context)
                        .push(MaterialPageRoute(builder: (_) => ManageSourcePage(sourceId: source.id))),
              ),
              TvButton(label: 'Refresh now', onPressed: () => library.refresh(source)),
              TvButton(
                label: 'Edit',
                onPressed: () =>
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => AddSourcePage(existing: source))),
              ),
              TvButton(label: 'Remove', onPressed: () => _remove(context)),
            ],
          ),
        ],
      ),
    );
  }
}

/// Settings > Update: this version, the latest release on GitHub and the way to it.
class _UpdateCard extends StatelessWidget {
  const _UpdateCard();

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: updater, builder: (context, _) => _card(context));

  Widget _card(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final u = updater;
    final latest = u.latest;
    String mb(int bytes) => (bytes / 1048576).toStringAsFixed(0);
    final String line;
    switch (u.state) {
      case UpdateState.idle:
        line = 'Not checked yet';
      case UpdateState.checking:
        line = 'Checking GitHub for a newer version...';
      case UpdateState.upToDate:
        line = latest == null
            ? 'No release on GitHub yet'
            : 'Up to date${u.checkedAt == null ? '' : ' (checked ${formatDate(u.checkedAt!)} ${formatTime(u.checkedAt!)})'}';
      case UpdateState.available:
        line = '${latest!.version} is available${latest.apkSize > 0 ? ' (${mb(latest.apkSize)} MB)' : ''}';
      case UpdateState.downloading:
        line = 'Fetching ${latest!.version}: ${mb(u.got)}${u.total > 0 ? ' of ${mb(u.total)}' : ''} MB...';
      case UpdateState.downloaded:
        line = 'Fetched ${latest!.version}; opening the installer...';
      case UpdateState.installing:
        line =
            'Android is installing ${latest!.version}. The app closes and comes back as the new version; open it again '
            'if the TV returns to its Home screen.';
      case UpdateState.needsPermission:
        line =
            'The TV first wants IPTV allowed to install apps: switch it on in the page that opened, come back, '
            'then press Install.';
      case UpdateState.failed:
        line = u.error ?? 'Something went wrong';
    }
    final failed = u.state == UpdateState.failed;
    final fetched = u.file != null && !failed;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: tvSurface, borderRadius: BorderRadius.circular(10)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Update', style: text.titleMedium),
          const SizedBox(height: 4),
          Text('IPTV $appVersion', style: text.bodyMedium?.copyWith(color: tvMuted)),
          Text(line, style: (failed ? text.bodyMedium : text.bodySmall)?.copyWith(color: failed ? tvAlert : tvMuted)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (u.newer && !u.busy)
                TvButton(
                  label: fetched ? 'Install ${latest!.version}' : 'Update to ${latest!.version}',
                  onPressed: () => unawaited(fetched ? u.install() : u.download()),
                ),
              // stays enabled while busy: a button that disables itself drops the focus to the top of the page
              TvButton(
                label: u.state == UpdateState.downloading
                    ? 'Fetching...'
                    : u.busy
                    ? 'Checking...'
                    : 'Check now',
                onPressed: () {
                  if (!u.busy) unawaited(u.check());
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Settings > Picture: the whole picture with bars where its shape does not match the screen, or the screen filled with
/// the edges cut (Mark, 24 Oct 2026, on a phone: "does not seem to go full size"). A double tap on the picture switches
/// too, on a touch screen.
/// Settings > Phone: this TV's picks down to a phone as a file, or a picks file up from it (6 Nov 2026).
class _PhoneCard extends StatelessWidget {
  const _PhoneCard();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: tvSurface, borderRadius: BorderRadius.circular(10)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Phone', style: text.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Your picks as a file on your phone: download this TV\'s to keep, or send a file to make this TV a copy '
            'of another. In the browser, a held OK opens the phone page for typing and signing in.',
            style: text.bodyMedium?.copyWith(color: tvMuted),
          ),
          const SizedBox(height: 10),
          TvButton(
            label: 'Your picks on a phone',
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PhonePage())),
          ),
        ],
      ),
    );
  }
}

/// Settings > GitHub: this TV's picks saved to the household's private repository, or loaded from it (Mark, 6 Dec
/// 2026: "add in a sync channels to and from GitHub option"). The repository and token come with the house code or a
/// picks file (github_sync.dart); without them the card says so.
class _GitHubCard extends StatefulWidget {
  const _GitHubCard();

  @override
  State<_GitHubCard> createState() => _GitHubCardState();
}

class _GitHubCardState extends State<_GitHubCard> {
  bool _busy = false;

  /// Runs [job] with the buttons held, then tells its line, or why not.
  Future<void> _run(String title, Future<String> Function() job) async {
    setState(() => _busy = true);
    String body;
    try {
      body = await job();
    } on GitHubError catch (err) {
      body = err.message;
    } catch (err) {
      body = 'GitHub could not be reached: $err';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: tvSurface,
        title: Text(title),
        content: Text(body),
        actions: [TvButton(label: 'OK', autofocus: true, onPressed: () => Navigator.of(context).pop())],
      ),
    );
  }

  Future<void> _load() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: tvSurface,
        title: const Text('Take the picks on GitHub?'),
        content: const Text('They replace this TV\'s sources and picks; the lists are read again.'),
        actions: [
          TvButton(label: 'Cancel', autofocus: true, onPressed: () => Navigator.of(context).pop(false)),
          TvButton(label: 'Load', onPressed: () => Navigator.of(context).pop(true)),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await _run('Load from GitHub', library.loadFromGitHub);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: library, builder: (context, _) => _card(context));

  Widget _card(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final setup = library.github;
    final at = library.githubAt;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: tvSurface, borderRadius: BorderRadius.circular(10)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('GitHub', style: text.titleMedium),
          const SizedBox(height: 4),
          if (setup == null)
            Text(
              'Your picks shared between TVs through a private GitHub repository. The house code sets it up (its '
              'GitHub section), or a picks file from a TV that has it.',
              style: text.bodyMedium?.copyWith(color: tvMuted),
            )
          else ...[
            Text(
              '${setup.label}  -  '
              '${at == null ? 'not saved or loaded yet' : 'last saved or loaded ${formatDate(at)} ${formatTime(at)}'}',
              style: text.bodyMedium?.copyWith(color: tvMuted),
            ),
            if (library.githubNote != null) ...[
              const SizedBox(height: 4),
              Text(library.githubNote!, style: text.bodyMedium?.copyWith(color: tvMuted)),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                TvButton(
                  label: _busy ? 'Working...' : 'Save to GitHub',
                  onPressed: _busy ? null : () => _run('Save to GitHub', library.saveToGitHub),
                ),
                TvButton(label: 'Load from GitHub', onPressed: _busy ? null : _load),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _PictureCard extends StatelessWidget {
  const _PictureCard();

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: library, builder: (context, _) => _card(context));

  Widget _card(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final fill = library.pictureFill;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: tvSurface, borderRadius: BorderRadius.circular(10)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Picture', style: text.titleMedium),
          const SizedBox(height: 4),
          Text(
            fill
                ? 'Fill: the picture covers the whole screen; what does not fit is cut at the edges.'
                : 'Fit: the whole picture, with black bars where its shape does not match the screen.',
            style: text.bodyMedium?.copyWith(color: tvMuted),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              for (final (on, label) in const [(false, 'Fit'), (true, 'Fill')])
                TvButton(selected: fill == on, label: label, onPressed: () => unawaited(library.setPictureFill(on))),
            ],
          ),
        ],
      ),
    );
  }
}

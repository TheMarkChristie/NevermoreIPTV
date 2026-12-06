/// Three screens (0.99.10009; Mark, 6 Dec 2026, a photo of the real TV in the four screens, "On the 4th selection":
/// two pictures drew, the third broke up into colour bands and the fourth stayed green - the TV has hardware for only
/// so many video surfaces at once, which no bitrate changes; "Lets go with 3 screen", then "One big, two small"): box
/// one at two thirds of the width on the left, boxes two and three stacked on the right at a third each, the three
/// frames the same height with their edges in line; the channel that was on in box one, the guide in the other two;
/// 1 to 3 pick a box, 3 then OK (or a held OK, or the bar's Three screens item) opens them. The story before:
/// The four screens again (0.99.10006; Mark, 6 Dec 2026: "can we go back to 4 screens, just make sure that we use a
/// lesser bitrate when showing them"): the two-by-two grid in the 0.99.10004 frames, the channel that was on in
/// box one and the guide in the other three, every box on the smallest copy the provider has (copies.dart now reads
/// a provider's superscript marks, which had the Nordic boxes on the RAW feed) and an adaptive stream's lowest
/// rendition. The two screens (0.99.10003 to 0.99.10005; "The quad box doesn't stream very well so let's just do
/// double screen") were two boxes side by side, everything else the same. Their story:
/// the four screens (0.8.0). Mark, 6 Nov 2026: "on the 4 screens at once whichever section is highlighted needs to be
/// the audio. When switching the 4 play it also needs to put the channel that was on in one then have the epg in the
/// other 3, and I need to be able to use and change the epg like normal in each box and because they won't fit
/// perfectly on the screen it is ok to have a background image under it for formatting with a number 4 and the word
/// okay underneath it in the middle". His answers of 7 Nov: the "4 / OK" mark is the way in (4 on the remote, then
/// OK, while watching); a held OK on a box offers Full screen and Guide here; the boxes play the smaller copies
/// (copies.dart smallerCopy: SD, else HD, else FHD) and a provider's stream limit keeps a box on the guide; the raven
/// backdrop (tools/make_backdrop.py) under the grid.
/// The frames (0.99.10004; Mark: "Do we need to have a frame around the rest of them? if so make it look like the
/// cmhjem player"): each box in the CMHjem player's panel blue with a soft shadow and rounded corners, a bar below
/// the picture with the box's number on red and the name on white (Montserrat, the player's font), the picked box
/// lifted with an ice border and a glow. An unpicked box used to vanish into the backdrop when its picture went dark.
///
/// Keys: 1 to 3 (1 to 4 in the four screens, 1 or 2 from 0.99.10003 to 0.99.10005) highlight a box (its sound comes on, the others go quiet); without number
/// keys (Mark, 7 Nov 2026: "Not many remotes have numbers on them") the arrows do: on a picture box they move the
/// highlight, and in a guide box Up from the bar, Left past All or Right past Settings move it on (the guide's edges).
/// In a guide box the other keys are the guide's as ever; OK on a channel plays it in that box. On a picture box OK (or
/// a held OK) offers Full screen and Guide here, Back puts its guide back. Back with every box on the guide leaves, to
/// the channel from before.
/// By touch (0.8.2): a long press on the picture opens the four screens, a tap on a box picks it, a tap on the picked
/// picture box (or a long press) opens its menu; an upright screen stacks the four boxes in a column that scrolls.
/// Also 0.8.2 (Mark: "auto go to lowest bitrate ... always use as much space as we can, you can remove the number 4
/// ... the window with the active sound needs a light border"): the grid runs edge to edge with a thin gap and no
/// badge, the picked box has a light border with a glow, and a box's stream is kept to its lowest bitrate (the
/// smallest copy, and an adaptive stream's lowest rendition through the plug-in's patch 5).
/// The provider's stream limit (0.8.3; Mark: "The boxes played; the first one stopped"): the stream that was playing
/// is handed to box one as it is, never reconnected; before a provider box starts, the account is asked afresh and
/// the box stays on the guide when the boxes here or the provider's own count would pass the limit; a stream the
/// provider cuts says so in its box, with Play again in the menu. "Box N" at the top when the highlight moves.
/// Sites in boxes (0.9.0; Mark, 7 Nov 2026: "Does it also allow me the web streams as well" - yes, multi site): OK
/// on a site in a guide box's Web category opens it in that box, in a WebView of its own (as many boxes as he likes),
/// with the pointer (web_page.dart SiteSession / SiteView); Back gives the keys to the boxes again (a page back
/// first, when there is one), OK on the box brings the pointer back, a held OK (or a tap on the name) opens the
/// menu: the pointer, Full screen (the browser, at the page it is on), From your phone, Guide here. The sound
/// follows the highlight as a stream's does: a box without it has the page's video and audio muted. No stream limit
/// applies to a site.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../core/copies.dart';
import '../core/library.dart';
import '../core/model.dart';
import '../core/player_state.dart';
import '../core/stream_facts.dart';
import '../core/web.dart';
import 'guide_view.dart';
import 'tv.dart';
import 'web_page.dart';

/// The CMHjem player's colours (MyTeamsTV's src/index.html; Mark: "the 2 blues and the red"), for the frames.
const _cmhDeep = Color(0xFF001628);
const _cmhPanel = Color(0xFF0B2740);
const _cmhPanelOn = Color(0xFF123A5C);
const _cmhIce = Color(0xFF99D9D9);
const _cmhLine = Color(0xFF355464);
const _cmhRed = Color(0xFFE9072B);

/// A frame's measures: the border, the room round the picture, the corners (the player's 18 px on its 1920 px canvas
/// is 9 here, its 12 px 6), the bar below the picture. _frameExtra is a frame's height beyond its picture.
const _frameBorder = 2.0;
const _framePad = 6.0;
const _frameRadius = 9.0;
const _pictureRadius = 6.0;
const _barGap = 4.0;
const _barHeight = 26.0;
const _frameSide = 2 * (_frameBorder + _framePad);
const _frameExtra = _frameSide + _barGap + _barHeight;

/// How the four screens were left: the channel for the full screen (null: the one from before), or a page to open.
class QuadLeave {
  const QuadLeave({this.channel, this.settings = false, this.manage, this.site});

  final PlayableChannel? channel;
  final bool settings;
  final PlayableChannel? manage;
  final PlayableChannel? site;
}

class QuadPage extends StatefulWidget {
  const QuadPage({
    super.key,
    required this.categories,
    required this.all,
    this.start,
    this.startPlayer,
    this.startCopy,
  });

  final List<Category> categories;
  final List<PlayableChannel> all;

  /// The channel playing before: the first box starts with it.
  final PlayableChannel? start;

  /// Its player, handed over as it is (the page owns it from here), and the copy it plays.
  final VideoPlayerController? startPlayer;
  final Channel? startCopy;

  @override
  State<QuadPage> createState() => _QuadPageState();
}

class _Box {
  PlayableChannel? channel;

  /// The smaller copy playing in the channel's place, when the provider has one.
  Channel? copy;
  VideoPlayerController? player;
  bool starting = false;
  String? problem;
  int token = 0;

  /// Watches the stream for its end (the provider cutting it).
  VoidCallback? listener;

  /// A site in the box (0.9.0): its session; [channel] is then the site's entry in the Web category.
  SiteSession? site;

  /// The site's pointer has the keys (else the arrows move between the boxes and OK brings the pointer back).
  bool browsing = false;

  bool get guide => channel == null;
  bool get isSite => site != null;
  bool get picture => channel != null && site == null;
}

class _QuadPageState extends State<QuadPage> {
  /// Three since 0.99.10009 (four from 0.99.10006, two from 0.99.10003 to 0.99.10005).
  final _boxes = List.generate(3, (_) => _Box());
  int _highlight = 0;

  /// The small box the highlight was last on: Left or Right from the big box goes back there.
  int _lastSmall = 1;
  final _keys = FocusNode(debugLabel: 'quad');
  bool _selectHeld = false;
  bool _longDone = false;
  String? _note;
  Timer? _noteTimer;

  @override
  void initState() {
    super.initState();
    final start = widget.start;
    final handed = widget.startPlayer;
    if (start != null && handed != null) {
      final box = _boxes[0]
        ..channel = start
        ..copy = widget.startCopy
        ..player = handed;
      _watch(0, box, handed);
      // ignore: invalid_use_of_visible_for_testing_member
      unawaited(forceLowestBitrate(handed.playerId, true));
      unawaited(handed.setVolume(1).catchError((_) {}));
    } else if (start != null) {
      unawaited(_startBox(0, start));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusHighlight();
      _say('Arrows past the edge of a box move to another  -  OK on a picture: Full screen  -  1 to 3 pick a box');
    });
  }

  @override
  void dispose() {
    _noteTimer?.cancel();
    for (final box in _boxes) {
      box.token++;
      unawaited(box.player?.dispose());
      box.player = null;
      box.site?.dispose();
      box.site = null;
    }
    _keys.dispose();
    super.dispose();
  }

  /// A line at the top for a few seconds.
  void _say(String what, {int seconds = 4}) {
    _noteTimer?.cancel();
    setState(() => _note = what);
    _noteTimer = Timer(Duration(seconds: seconds), () {
      if (mounted) setState(() => _note = null);
    });
  }

  /// The highlighted box has the keys: a picture box (or a site box without the pointer) through this page's node,
  /// a guide box through its guide, a browsed site box through its pointer.
  void _focusHighlight() {
    if (!mounted) return;
    final box = _boxes[_highlight];
    if (box.guide || (box.isSite && box.browsing)) return;
    _keys.requestFocus();
  }

  void _setHighlight(int i) {
    if (i < 0 || i >= _boxes.length) return;
    if (i != _highlight) _say('Box ${i + 1}', seconds: 2);
    setState(() {
      _highlight = i;
      if (i > 0) _lastSmall = i;
      // a site box left behind gives its pointer up, so the arrows pass through it next time
      for (final (j, box) in _boxes.indexed) {
        if (j != i && box.isSite) box.browsing = false;
      }
    });
    for (final (j, box) in _boxes.indexed) {
      unawaited(box.player?.setVolume(j == i ? 1 : 0).catchError((_) {}));
      unawaited(box.site?.setMuted(j != i));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusHighlight());
  }

  Future<void> _stopBox(_Box box) async {
    final site = box.site;
    box.site = null;
    box.browsing = false;
    site?.dispose();
    final p = box.player;
    box.player = null;
    if (p != null) {
      if (box.listener != null) p.removeListener(box.listener!);
      box.listener = null;
      await p.dispose();
    }
  }

  /// The stream watched for its end: the provider cutting it (one too many for its limit) shows in the box, and
  /// the menu offers Play again.
  void _watch(int i, _Box box, VideoPlayerController player) {
    void onValue() {
      final v = player.value;
      if (!streamEnded(
        hasError: v.hasError,
        completed: v.isCompleted,
        playing: v.isPlaying,
        buffering: v.isBuffering,
      )) {
        return;
      }
      unawaited(_boxStopped(i, box, v.errorDescription));
    }

    box.listener = onValue;
    player.addListener(onValue);
  }

  Future<void> _boxStopped(int i, _Box box, String? error) async {
    final ch = box.channel;
    if (ch == null || box.player == null) return;
    await _stopBox(box);
    if (!mounted) return;
    final max = ch.source.isXtream ? (library.statusOf(ch.source.id).account?.max ?? 0) : 0;
    setState(() {
      box.problem = max > 0
          ? 'The stream stopped. Your provider allows $max stream${max == 1 ? '' : 's'} at once and may have cut this '
                'one; OK, then Play again.'
          : 'The stream stopped${error == null ? '' : ': $error'}. OK, then Play again.';
    });
  }

  /// Why [ch] cannot start in box [i] now: the provider's streams-at-once limit, against the other boxes here and
  /// the provider's own count (asked afresh: it includes a stream just left, which it keeps on its books for a
  /// while, and any other device on the login).
  Future<String?> _limitProblem(int i, PlayableChannel ch) async {
    if (!ch.source.isXtream) return null;
    final account = await library.account(ch.source, force: true);
    final max = account?.max ?? 0;
    if (account == null || max <= 0) return null;
    var used = 0;
    for (final (j, box) in _boxes.indexed) {
      if (j != i && box.channel?.source.id == ch.source.id && (box.player != null || box.starting)) used++;
    }
    final streams = '$max stream${max == 1 ? '' : 's'} at once';
    if (used >= max) return 'Your provider allows $streams: this box stays on the guide';
    if (account.active >= max) {
      return 'Your provider counts $streams already (one just left, or another device): try again in a moment';
    }
    return null;
  }

  /// [ch] in box [i], as its smaller copy where the provider has one.
  Future<void> _startBox(int i, PlayableChannel ch) async {
    final box = _boxes[i];
    final limit = await _limitProblem(i, ch);
    if (!mounted) return;
    if (limit != null) {
      _say(limit, seconds: 6);
      return;
    }
    final token = ++box.token;
    await _stopBox(box);
    if (!mounted || token != box.token) return;
    if (_highlight != i) _setHighlight(i);
    final catalog = library.catalogs[ch.source.id];
    final copy = catalog == null ? ch.channel : smallerCopy(catalog, ch.channel);
    setState(() {
      box.channel = ch;
      box.copy = copy.key == ch.channel.key ? null : copy;
      box.starting = true;
      box.problem = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusHighlight());
    try {
      final address = await library.streamFor(PlayableChannel(ch.source, copy, ch.name, ch.category));
      if (token != box.token) return;
      // no Android audio focus (mixWithOthers; 0.9.2): a player that takes it pauses every other player that
      // handles it, which is how box one stopped the moment a second box started (Mark, 7 Nov 2026: "it stops
      // playing the channel before when I select what I want to watch"). The sound is the app's own volumes
      final player = VideoPlayerController.networkUrl(
        Uri.parse(address.url),
        formatHint: address.hls ? VideoFormat.hls : null,
        httpHeaders: address.headers,
        viewType: VideoViewType.platformView,
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
      );
      box.player = player;
      await player.initialize().timeout(const Duration(seconds: 20));
      if (token != box.token) {
        await player.dispose();
        return;
      }
      await player.setVolume(i == _highlight ? 1 : 0);
      // the lowest rendition of an adaptive stream: a quarter of the screen needs no more
      // ignore: invalid_use_of_visible_for_testing_member
      await forceLowestBitrate(player.playerId, true);
      await player.play();
      _watch(i, box, player);
      if (mounted) setState(() => box.starting = false);
    } catch (err) {
      if (token != box.token) return;
      await _stopBox(box);
      // the usual words for a failure (library.explainFailure), not the player's own
      final (title, detail) = await library.explainFailure(ch, '$err');
      if (mounted && token == box.token) {
        setState(() {
          box.starting = false;
          box.problem = detail.isEmpty ? title : '$title\n$detail';
        });
      }
    }
  }

  /// The site [ch] in box [i] (0.9.0), at the page it was left on, with the pointer; the sound follows the
  /// highlight as a stream's does. No stream limit applies: the page is the club's own player, not the provider's.
  Future<void> _startSite(int i, PlayableChannel ch, {bool fromStart = false}) async {
    final box = _boxes[i];
    box.token++;
    await _stopBox(box);
    if (!mounted) return;
    final url = ch.channel.url ?? '';
    final session = SiteSession(name: ch.name, site: url, url: fromStart ? url : library.sitePages[url] ?? url);
    setState(() {
      box.channel = ch;
      box.copy = null;
      box.starting = false;
      box.problem = null;
      box.site = session;
      box.browsing = true;
    });
    if (_highlight != i) _setHighlight(i);
    _say('The pointer is in the box  -  Back: the boxes again  -  hold OK: the box menu', seconds: 6);
  }

  /// The site box's pointer takes the keys.
  void _browse(int i) {
    setState(() => _boxes[i].browsing = true);
  }

  /// The keys are the boxes' again; the site plays on.
  void _stopBrowsing(int i) {
    setState(() => _boxes[i].browsing = false);
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusHighlight());
    _say('The boxes  -  OK: the pointer again', seconds: 3);
  }

  /// Back in a browsed site box: ends typing, else goes back a page, else (or a second Back within two seconds)
  /// gives the keys to the boxes again.
  Future<void> _siteBack(int i, _Box box) async {
    final session = box.site;
    if (session == null) return;
    if (session.typing.value) {
      session.typing.value = false;
      return;
    }
    final r = await session.back(forGood: false);
    if (!mounted || box.site != session) return;
    if (r == SiteBack.page) {
      _say('Back again: the boxes', seconds: 2);
      return;
    }
    _stopBrowsing(i);
  }

  /// Box [i] shows the guide again.
  Future<void> _guideBack(int i) async {
    final box = _boxes[i];
    box.token++;
    await _stopBox(box);
    if (!mounted) return;
    setState(() {
      box.channel = null;
      box.copy = null;
      box.starting = false;
      box.problem = null;
    });
  }

  /// Leaving is under way: a second Back while the boxes stop would pop the TV screen as well (0.99.9999).
  bool _leaving = false;

  Future<void> _leave(QuadLeave how) async {
    if (_leaving) return;
    _leaving = true;
    for (final box in _boxes) {
      box.token++;
      await _stopBox(box);
    }
    if (mounted && ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).pop(how);
  }

  /// A picture box's choices, or a site box's: the pointer, Full screen (the browser, at the page it is on), From
  /// your phone, Guide here.
  Future<void> _boxMenu(int i) async {
    final box = _boxes[i];
    final ch = box.channel;
    if (ch == null) return;
    final site = box.site;
    final choices = <(String, VoidCallback)>[
      if (site == null && box.problem != null) ('Play again', () => unawaited(_startBox(i, ch))),
      if (site != null && !box.browsing) ('The pointer', () => _browse(i)),
      ('Full screen', () => unawaited(_leave(site == null ? QuadLeave(channel: ch) : QuadLeave(site: ch)))),
      if (site != null) ('From your phone', () => unawaited(phoneDialog(context, site).then((_) => _focusHighlight()))),
      ('Guide here', () => unawaited(_guideBack(i))),
    ];
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: tvSurface,
        title: Text(ch.name),
        actions: [
          for (final (n, (label, act)) in choices.indexed)
            TvButton(
              label: label,
              autofocus: n == 0,
              onPressed: () {
                Navigator.of(context).pop();
                act();
              },
            ),
          TvButton(label: 'Close', onPressed: () => Navigator.of(context).pop()),
        ],
      ),
    );
    _focusHighlight();
  }

  void _onBack() {
    final box = _boxes[_highlight];
    if (box.isSite && box.browsing) {
      unawaited(_siteBack(_highlight, box));
      return;
    }
    if (!box.guide) {
      unawaited(_guideBack(_highlight));
      return;
    }
    if (_boxes.every((b) => b.guide)) {
      unawaited(_leave(const QuadLeave()));
      return;
    }
    _say('Arrows past the edge of a box move on  -  OK on a picture: Full screen  -  Back with three guides leaves');
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final k = event.logicalKey;
    final digit = event.character ?? k.keyLabel.replaceFirst('Numpad ', '');
    // 1 to 3: that box, from anywhere (a guide's keys leave the digits alone)
    if (event is KeyDownEvent && RegExp(r'^[1-3]$').hasMatch(digit)) {
      _setHighlight(int.parse(digit) - 1);
      return KeyEventResult.handled;
    }
    // arrows reach here from a picture box, or from a guide box's edge (Up from its bar, Left past All, Right past
    // Settings): the highlight moves to the box beside or above / below, round the ring
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      // one big, two small: Left and Right cross between the big box and the small box the highlight was last on
      // (the top one at first); Up and Down from the big box go to the top or the bottom small box, and between
      // the small boxes they swap (round the ring)
      final big = _highlight == 0;
      final next = switch (k) {
        LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowRight => big ? _lastSmall : 0,
        LogicalKeyboardKey.arrowUp => big ? 1 : 3 - _highlight,
        LogicalKeyboardKey.arrowDown => big ? 2 : 3 - _highlight,
        _ => -1,
      };
      if (next >= 0) {
        _setHighlight(next);
        return KeyEventResult.handled;
      }
    }
    // the rest is for a picture box, or a site box without the pointer (a guide box's keys are the guide's, a
    // browsed site's are its pointer's)
    final box = _boxes[_highlight];
    if (box.guide || (box.isSite && box.browsing)) return KeyEventResult.ignored;
    final select =
        k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.gameButtonA;
    if (select) {
      // on the way up, so a held OK (its repeats) acts once, as a short OK does: the menu on a picture box; on a
      // site box a short OK brings the pointer and a held OK the menu
      if (event is KeyDownEvent) {
        _selectHeld = true;
        _longDone = false;
      } else if (event is KeyRepeatEvent && _selectHeld) {
        _longDone = true;
      } else if (event is KeyUpEvent && _selectHeld) {
        final held = _longDone;
        _selectHeld = false;
        _longDone = false;
        if (box.isSite && !held) {
          _browse(_highlight);
        } else {
          unawaited(_boxMenu(_highlight));
        }
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    const gap = 10.0;
    final upright = isUpright(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: KeepAwake(
        child: Scaffold(
          backgroundColor: tvBackground,
          body: Focus(
            focusNode: _keys,
            onKeyEvent: _onKey,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image.asset('assets/brand/backdrop.png', fit: BoxFit.cover),
                // nearly edge to edge: the frames take all the screen there is but a gap
                upright
                    ? Padding(padding: overscanOf(context), child: _column(text, gap))
                    : Padding(
                        padding: const EdgeInsets.symmetric(horizontal: gap),
                        child: _grid(text, gap),
                      ),
                if (_note != null)
                  Positioned(
                    top: overscanOf(context).top,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                        decoration: BoxDecoration(color: tvSurface, borderRadius: BorderRadius.circular(20)),
                        child: Text(_note!, style: text.bodyMedium),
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

  /// The TV, one big and two small (0.99.10009): box one at two thirds of the width on the left, boxes two and three
  /// stacked on the right at a third each, every picture 16:9, the three frames the same height with their edges in
  /// line (the big picture is as much wider as the small frames' bars and the gap make their column taller), the group
  /// as large as the screen allows and centred in it.
  Widget _grid(TextTheme text, double gap) => LayoutBuilder(
    builder: (context, c) {
      // the small picture's width: what the width allows (three of them across, the big one wider by the bars' share)
      // or what the height allows (two small frames and the gap)
      final barsShare = (_frameExtra + gap) * 16 / 9;
      final small = math.max(
        0.0,
        math.min((c.maxWidth - 2 * _frameSide - gap - barsShare) / 3, (c.maxHeight - 2 * _frameExtra - gap) * 8 / 9),
      );
      final smallHeight = small * 9 / 16 + _frameExtra;
      final column = 2 * smallHeight + gap;
      final big = (column - _frameExtra) * 16 / 9;
      return Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(width: big + _frameSide, height: column, child: _box(text, 0)),
            SizedBox(width: gap),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(width: small + _frameSide, height: smallHeight, child: _box(text, 1)),
                SizedBox(height: gap),
                SizedBox(width: small + _frameSide, height: smallHeight, child: _box(text, 2)),
              ],
            ),
          ],
        ),
      );
    },
  );

  /// An upright phone or tablet: the three boxes in a column that scrolls, a picture box 16:9, a guide box taller.
  Widget _column(TextTheme text, double gap) {
    final size = MediaQuery.sizeOf(context);
    final width = size.width - overscanOf(context).horizontal;
    return ListView(
      children: [
        for (var i = 0; i < _boxes.length; i++) ...[
          SizedBox(
            height: (_boxes[i].picture ? (width - _frameSide) * 9 / 16 : size.height * 0.62) + _frameExtra,
            child: _box(text, i),
          ),
          if (i < _boxes.length - 1) SizedBox(height: gap),
        ],
      ],
    );
  }

  /// A box in its frame, as the CMHjem player's: the panel blue with a soft shadow and rounded corners, the picture
  /// inside and the bar below; the picked box (the one with the sound) lifted, with an ice border and a glow, seen
  /// over any picture. A tap picks the box; the guide's own taps (a channel, the bar) come first.
  Widget _box(TextTheme text, int i) {
    final box = _boxes[i];
    final on = i == _highlight;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        if (!on) _setHighlight(i);
      },
      child: Container(
        padding: const EdgeInsets.all(_framePad),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [on ? _cmhPanelOn : _cmhPanel, _cmhDeep],
          ),
          borderRadius: BorderRadius.circular(_frameRadius),
          border: Border.all(color: on ? _cmhIce : _cmhLine, width: _frameBorder),
          boxShadow: [
            const BoxShadow(color: Color(0x59000000), blurRadius: 15, offset: Offset(0, 6)),
            if (on) BoxShadow(color: _cmhIce.withAlpha(120), blurRadius: 14, spreadRadius: 1),
          ],
        ),
        child: Column(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(_pictureRadius),
                child: ColoredBox(
                  color: Colors.black,
                  child: box.guide
                      ? _guide(i, on)
                      : box.isSite
                      ? _site(text, i, box, on)
                      : _picture(text, i, box, on),
                ),
              ),
            ),
            const SizedBox(height: _barGap),
            _bar(i, box, on),
          ],
        ),
      ),
    );
  }

  /// The bar under the picture, as the CMHjem player's lower bar: the box's number on red, the name on white and a
  /// note in a chip (the copy's quality, the pointer hint, the guide's OK). By touch it picks the box, and on the
  /// picked box opens its menu (a guide box has none).
  Widget _bar(int i, _Box box, bool on) {
    final name = box.guide ? 'Guide' : box.channel!.name;
    final String? note;
    if (box.guide) {
      note = on ? 'OK plays a channel here' : null;
    } else if (box.isSite) {
      note = on && !box.browsing ? 'OK: the pointer' : null;
    } else {
      note = box.copy == null ? null : '${qualityWord(box.copy!.name)} copy';
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (!on) {
          _setHighlight(i);
        } else if (!box.guide) {
          unawaited(_boxMenu(i));
        }
      },
      child: SizedBox(
        height: _barHeight,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(_pictureRadius),
          child: Row(
            children: [
              Container(
                width: 36,
                color: _cmhRed,
                alignment: Alignment.center,
                child: Text('${i + 1}', style: _barStyle(Colors.white)),
              ),
              Expanded(
                child: Container(
                  color: Colors.white,
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(name, style: _barStyle(_cmhPanel), maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      if (note != null)
                        Container(
                          margin: const EdgeInsets.only(left: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(color: _cmhPanel, borderRadius: BorderRadius.circular(3)),
                          child: Text(note, style: _barStyle(Colors.white, size: 10)),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The bar's lettering: the player's Montserrat, heavy (pubspec.yaml: assets/fonts).
  TextStyle _barStyle(Color color, {double size = 13}) =>
      TextStyle(fontFamily: 'Montserrat', fontWeight: FontWeight.w800, fontSize: size, color: color, height: 1.0);

  /// The full guide, scaled into the box; only the highlighted box's takes the keys.
  Widget _guide(int i, bool on) {
    final screen = MediaQuery.sizeOf(context);
    if (isUpright(context)) return _guideView(i, on);
    return FittedBox(
      fit: BoxFit.contain,
      alignment: Alignment.topLeft,
      child: SizedBox(width: screen.width, height: screen.height, child: _guideView(i, on)),
    );
  }

  Widget _guideView(int i, bool on) {
    return GuideView(
      categories: widget.categories,
      all: widget.all,
      category: 0,
      playing: null,
      active: on,
      inBox: true,
      video: const SizedBox.shrink(),
      // a Web entry is a site for the box (as the watch page tells them apart), a held OK opens it from the start
      onPlay: (ch, _) => unawaited(isWeb(ch) ? _startSite(i, ch) : _startBox(i, ch)),
      onClose: _onBack,
      onSettings: () => unawaited(_leave(const QuadLeave(settings: true))),
      onManage: (ch) => unawaited(_leave(QuadLeave(manage: ch))),
      onOpenSite: (ch) => unawaited(_startSite(i, ch, fromStart: true)),
    );
  }

  /// A site in its box (0.9.0): the page laid out at the box's size (it sees a small screen, as a phone's), the
  /// pointer over it while the box is browsed. The bar below opens the box's menu by touch (a tap on the page is
  /// the page's own).
  Widget _site(TextTheme text, int i, _Box box, bool on) {
    final session = box.site!;
    return Stack(
      fit: StackFit.expand,
      children: [
        SiteView(
          session: session,
          active: on && box.browsing,
          boxed: true,
          onLeave: () => _stopBrowsing(i),
          onPageBack: () => _say('Back again: the boxes', seconds: 2),
          onHold: () => unawaited(_boxMenu(i)),
        ),
      ],
    );
  }

  Widget _picture(TextTheme text, int i, _Box box, bool on) {
    final player = box.player;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (box.problem != null)
          Center(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                box.problem!,
                style: text.bodyMedium?.copyWith(color: tvAlert),
                textAlign: TextAlign.center,
              ),
            ),
          )
        else if (player == null || box.starting)
          const Center(child: CircularProgressIndicator())
        else
          ValueListenableBuilder<VideoPlayerValue>(
            valueListenable: player,
            builder: (context, v, _) {
              if (!v.isInitialized) return const Center(child: CircularProgressIndicator());
              if (v.size.width == 0) return const Center(child: Icon(Icons.radio, size: 40, color: tvMuted));
              return Center(
                child: AspectRatio(aspectRatio: v.aspectRatio, child: VideoPlayer(player)),
              );
            },
          ),
        // over the picture, not around it: the picture is an Android view and keeps the touches on it. A tap on the
        // picked box opens its menu (a tap on another box picks it, through the box's own detector)
        if (on)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => unawaited(_boxMenu(i)),
            onLongPress: () => unawaited(_boxMenu(i)),
            child: const SizedBox.expand(),
          ),
      ],
    );
  }
}

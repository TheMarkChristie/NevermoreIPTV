/// The provider's other copies of a channel, for the quality fallback (Mark, 6 Nov 2026, picked "quality fallback":
/// the house list keeps one copy of each Sky Sports channel, and when that copy fails the app should move to another
/// by itself). The provider carries the same channel several times, the name differing only by a quality word: "SKY
/// SPORTS MAIN EVENT 4K", "... HD", "... HEVC". Copies are the channels of the same source whose matching key
/// (`normName`, which already drops those words) is equal, ticked or not, ordered by their quality word: 4K / UHD,
/// then HEVC / H265, then FHD / 1080, then HD / 720, then SD, then none.
/// A provider's superscript marks (0.99.10006; the Nordic one writes "NRK1 ᴴᴰ", "NRK1 ᴿᴬᵂ", "V SPORT ᵁᴸᵀᴿᴬ ᵁᴴᴰ",
/// "TNT SPORT ᴴᴰ ʰᵉᵛᶜ") fold to plain letters first ([foldMarks]), as the words never matched them and the four
/// screens played the RAW feed: RAW and ULTRA are quality words too, RAW with HEVC (the source feed, the heaviest
/// below 4K), ULTRA with 4K.
library;

import 'model.dart';

final _words = [
  (RegExp(r'\b(?:4k|uhd|2160p?|3840p?|ultra)\b', caseSensitive: false), 0),
  (RegExp(r'\b(?:hevc|h265|raw)\b', caseSensitive: false), 1),
  (RegExp(r'\b(?:fhd|1080p?)\b', caseSensitive: false), 2),
  (RegExp(r'\b(?:hd|720p?)\b', caseSensitive: false), 3),
  (RegExp(r'\b(?:sd|480p?|576p?|low)\b', caseSensitive: false), 4),
];

/// The superscript, modifier and small-capital letters and digits a provider writes its marks in (ᴴᴰ, ᴿᴬᵂ, ʰᵉᵛᶜ,
/// ⁵⁰ᶠᵖˢ, ʜᴅ), each to its plain letter; generated from the Unicode names (NFKD and "SMALL CAPITAL").
const _marks = <String, String>{
  '⁽': '(',
  '⁾': ')',
  '⁰': '0',
  '₀': '0',
  '⓪': '0',
  '¹': '1',
  '₁': '1',
  '①': '1',
  '²': '2',
  '₂': '2',
  '②': '2',
  '³': '3',
  '₃': '3',
  '③': '3',
  '⁴': '4',
  '₄': '4',
  '④': '4',
  '⁵': '5',
  '₅': '5',
  '⑤': '5',
  '⁶': '6',
  '₆': '6',
  '⑥': '6',
  '⁷': '7',
  '₇': '7',
  '⑦': '7',
  '⁸': '8',
  '₈': '8',
  '⑧': '8',
  '⁹': '9',
  '₉': '9',
  '⑨': '9',
  'ª': 'a',
  'ᴀ': 'a',
  'ᴬ': 'a',
  'ᵃ': 'a',
  'ₐ': 'a',
  'ʙ': 'b',
  'ᴮ': 'b',
  'ᵇ': 'b',
  'ℬ': 'b',
  'ᴄ': 'c',
  'ᶜ': 'c',
  'ℂ': 'c',
  'ℭ': 'c',
  'ꟲ': 'c',
  'ᴅ': 'd',
  'ᴰ': 'd',
  'ᵈ': 'd',
  'ⅅ': 'd',
  'ⅆ': 'd',
  'ᴇ': 'e',
  'ᴱ': 'e',
  'ᵉ': 'e',
  'ₑ': 'e',
  'ℯ': 'e',
  'ℰ': 'e',
  'ⅇ': 'e',
  'ᶠ': 'f',
  'ℱ': 'f',
  'ꜰ': 'f',
  'ꟳ': 'f',
  'ɢ': 'g',
  'ᴳ': 'g',
  'ᵍ': 'g',
  'ᷛ': 'g',
  'ℊ': 'g',
  'ʜ': 'h',
  'ʰ': 'h',
  'ᴴ': 'h',
  'ₕ': 'h',
  'ℋ': 'h',
  'ℌ': 'h',
  'ℍ': 'h',
  'ℎ': 'h',
  'ɪ': 'i',
  'ᴵ': 'i',
  'ᵢ': 'i',
  'ᶦ': 'i',
  'ⁱ': 'i',
  'ℐ': 'i',
  'ℑ': 'i',
  'ℹ': 'i',
  'ⅈ': 'i',
  'ʲ': 'j',
  'ᴊ': 'j',
  'ᴶ': 'j',
  'ⅉ': 'j',
  'ⱼ': 'j',
  'ᴋ': 'k',
  'ᴷ': 'k',
  'ᵏ': 'k',
  'ₖ': 'k',
  'K': 'k',
  'ʟ': 'l',
  'ˡ': 'l',
  'ᴸ': 'l',
  'ᶫ': 'l',
  'ᷞ': 'l',
  'ₗ': 'l',
  'ℒ': 'l',
  'ℓ': 'l',
  'ᴍ': 'm',
  'ᴹ': 'm',
  'ᵐ': 'm',
  'ᷟ': 'm',
  'ₘ': 'm',
  'ℳ': 'm',
  'ɴ': 'n',
  'ᴺ': 'n',
  'ᶰ': 'n',
  'ᷡ': 'n',
  'ⁿ': 'n',
  'ₙ': 'n',
  'ℕ': 'n',
  'º': 'o',
  'ᴏ': 'o',
  'ᴼ': 'o',
  'ᵒ': 'o',
  'ₒ': 'o',
  'ℴ': 'o',
  'ᴘ': 'p',
  'ᴾ': 'p',
  'ᵖ': 'p',
  'ₚ': 'p',
  'ℙ': 'p',
  'ℚ': 'q',
  'ꞯ': 'q',
  'ꟴ': 'q',
  'ʀ': 'r',
  'ʳ': 'r',
  'ᴿ': 'r',
  'ᵣ': 'r',
  'ᷢ': 'r',
  'ℛ': 'r',
  'ℜ': 'r',
  'ℝ': 'r',
  'ſ': 's',
  'ˢ': 's',
  'ₛ': 's',
  'ꜱ': 's',
  'ᴛ': 't',
  'ᵀ': 't',
  'ᵗ': 't',
  'ₜ': 't',
  'ᴜ': 'u',
  'ᵁ': 'u',
  'ᵘ': 'u',
  'ᵤ': 'u',
  'ᶸ': 'u',
  'ᴠ': 'v',
  'ᵛ': 'v',
  'ᵥ': 'v',
  'ⱽ': 'v',
  'ʷ': 'w',
  'ᴡ': 'w',
  'ᵂ': 'w',
  'ˣ': 'x',
  'ₓ': 'x',
  'ʏ': 'y',
  'ʸ': 'y',
  'ᴢ': 'z',
  'ᶻ': 'z',
  'ℤ': 'z',
  'ℨ': 'z',
};

/// [text] with every superscript, modifier or small-capital letter or digit as its plain letter: "NRK1 ᴴᴰ" is
/// "NRK1 hd". Everything else is left as it is.
String foldMarks(String text) {
  if (text.codeUnits.every((u) => u < 128)) return text;
  final out = StringBuffer();
  for (final rune in text.runes) {
    final ch = String.fromCharCode(rune);
    out.write(_marks[ch] ?? ch);
  }
  return out.toString();
}

/// 0 for the best quality word in [name] (4K), 4 for SD, 5 for none; a superscript mark counts as its word.
int qualityRank(String name) {
  final plain = foldMarks(name);
  for (final (re, rank) in _words) {
    if (re.hasMatch(plain)) return rank;
  }
  return 5;
}

/// The quality word that tells a copy apart, as the name has it ("4K", "HEVC", "HD"; a mark as its word); '' when
/// it has none.
String qualityWord(String name) {
  final plain = foldMarks(name);
  for (final (re, _) in _words) {
    final m = re.firstMatch(plain);
    if (m != null) return m.group(0)!.toUpperCase();
  }
  return '';
}

/// The other copies of [ch] in [catalog], best first; the channel itself is not among them.
List<Channel> copiesOf(Catalog catalog, Channel ch) {
  final key = normName(ch.name);
  if (key.isEmpty) return const [];
  final out = [
    for (final c in catalog.channels)
      if (c.key != ch.key && normName(c.name) == key) c,
  ];
  out.sort((a, b) => qualityRank(a.name).compareTo(qualityRank(b.name)));
  return out;
}

/// What to try after [failed] (the channel [ch] itself or one of its copies): the ring of the channel and its copies
/// in quality order, from the one after [failed] round to the one before it. Empty without copies.
List<Channel> copiesAfter(Catalog catalog, Channel ch, Channel failed) {
  final ring = [ch, ...copiesOf(catalog, ch)];
  if (ring.length < 2) return const [];
  // a stable sort: the channel itself stays ahead of a copy with the same word
  final indexed = [for (var i = 0; i < ring.length; i++) (i, ring[i])];
  indexed.sort((a, b) {
    final byRank = qualityRank(a.$2.name).compareTo(qualityRank(b.$2.name));
    return byRank != 0 ? byRank : a.$1.compareTo(b.$1);
  });
  final sorted = [for (final (_, c) in indexed) c];
  var at = sorted.indexWhere((c) => c.key == failed.key);
  if (at < 0) at = 0;
  return [for (var i = 1; i < sorted.length; i++) sorted[(at + i) % sorted.length]];
}

/// The copy for a small picture (the four screens, 0.8.0: four streams at once are heavy, and the box is a quarter of
/// the screen; Mark, 7 Nov 2026: "auto go to lowest bitrate"): the SD copy when there is one, else HD, else FHD,
/// else HEVC, else the channel itself (4K is left for the full screen).
Channel smallerCopy(Catalog catalog, Channel ch) {
  final all = [ch, ...copiesOf(catalog, ch)];
  for (final want in const [4, 3, 2, 1]) {
    final found = all.where((c) => qualityRank(c.name) == want).firstOrNull;
    if (found != null) return found;
  }
  return ch;
}

"""A source's channel catalogue, built as the TV builds it: the app's lib/core/m3u.dart and model.dart, ported line for
line, so a channel's key here is its key on the TV (the picks file names channels by key; a key that differed would
tick nothing). Pure Python, nothing of Home Assistant's; ha/tests/test_catalog.py holds the keys the Dart code gave
for the same sample lists.

    A group:   {"id", "name", "order"}
    A channel: {"key", "name", "group", "order", "logo"?, "number"?, "radio"?}      (no address: it can carry a login)

M3U: the key is "<group slug>/<name slug>" where the tidied name is the only one of its kind in its group, else
"<group slug>/<name slug>~<hash of the address>" (and "~" added while a key is taken). Xtream: the stream id.
"""
from __future__ import annotations

import array
import re

UNPLAYABLE_HOSTS = ("youtube.com", "youtu.be", "twitch.tv", "dailymotion.com", "facebook.com")

_ATTR = re.compile(r'([A-Za-z0-9_-]+)="([^"]*)"')
_PREFIX = re.compile(r"^\s*(?:[a-z]{2,3}(?:[-/][a-z0-9]{1,4})?|[a-z]{2,4}\s?\+?)\s*[:|]\s*", re.I)
_MARKS = re.compile("[Ⓐ-ⓩ]")  # Free-TV's marks (geo-blocked, not 24/7, YouTube, Twitch) in circled letters
_SPACES = re.compile(r"\s{2,}")
_NOT_SLUG = re.compile(r"[^a-z0-9]+")
_EDGE_DASHES = re.compile(r"^-+|-+$")
_INT = re.compile(r"^[+-]?\d+$")
_LINES = re.compile(r"\r?\n")

# accented letters as their plain ones (model.dart's _fold), anything else outside ASCII dropped
_FOLD = {
    "à": "a", "á": "a", "â": "a", "ã": "a", "ä": "a", "å": "a", "æ": "ae", "ç": "c", "è": "e", "é": "e", "ê": "e",
    "ë": "e", "ì": "i", "í": "i", "î": "i", "ï": "i", "ð": "d", "ñ": "n", "ò": "o", "ó": "o", "ô": "o", "õ": "o",
    "ö": "o", "ø": "o", "ù": "u", "ú": "u", "û": "u", "ü": "u", "ý": "y", "ÿ": "y", "þ": "th", "ß": "ss", "œ": "oe",
    "ł": "l", "ś": "s", "š": "s", "ž": "z", "ź": "z", "ż": "z", "č": "c", "ć": "c", "ř": "r", "ě": "e", "ů": "u",
}


def _blank(text) -> str | None:
    t = ("" if text is None else str(text)).strip()
    return t or None


def _int(text) -> int | None:
    t = ("" if text is None else str(text)).strip()
    return int(t) if _INT.match(t) else None


def without_marks(name: str) -> str:
    """The name without Free-TV's marks, for showing."""
    return _SPACES.sub(" ", _MARKS.sub("", name)).strip()


def tidy_name(name: str) -> str:
    """The name without a provider prefix ("UK: BBC 2" -> "BBC 2") or Free-TV's marks."""
    text = without_marks(name)
    stripped = _PREFIX.sub("", text, count=1).strip()
    return stripped or text


def fold_ascii(text: str) -> str:
    """Lower case, accented letters as their plain ones (å -> a, ø -> o), anything else outside ASCII dropped."""
    out = []
    for ch in text.lower():
        if ord(ch) < 128:
            out.append(ch)
        elif ch in _FOLD:
            out.append(_FOLD[ch])
    return "".join(out)


def slug(text: str) -> str:
    return _EDGE_DASHES.sub("", _NOT_SLUG.sub("-", fold_ascii(text)))


def stable_hash(text: str) -> str:
    """A short hash that is the same on every start (FNV-1a, 32 bits, as hex), over the text's UTF-16 units as Dart
    counts them."""
    h = 0x811C9DC5
    for unit in array.array("H", text.encode("utf-16-le")):
        h = ((h ^ unit) * 0x01000193) & 0xFFFFFFFF
    return format(h, "08x")


def playable_url(url: str) -> bool:
    low = url.lower()
    if not low.startswith("http://") and not low.startswith("https://"):
        return False
    parts = low.split("/")
    host = parts[2].split(":")[0] if len(parts) > 2 else ""
    if any(host == h or host.endswith("." + h) for h in UNPLAYABLE_HOSTS):
        return False
    return not low.split("?")[0].endswith(".mpd")  # DASH needs another player route; not in this version


def normal_address(text: str) -> str:
    """"provider.example:8080" -> "http://provider.example:8080": an address typed without its scheme."""
    t = text.strip()
    if not t:
        return t
    with_scheme = t if re.match(r"^[a-z][a-z0-9+.-]*://", t, re.I) else "http://" + t
    return re.sub(r"/+$", "", with_scheme)


# ---- M3U ---------------------------------------------------------------------------------------------------------------

def _attrs(text: str) -> dict[str, str]:
    return {m.group(1): m.group(2) for m in _ATTR.finditer(text)}


def _split_extinf(line: str) -> tuple[dict[str, str], str]:
    """'#EXTINF:-1 a="x, y" b="z",Name, with comma' -> ({a: 'x, y', b: 'z'}, 'Name, with comma'): the title starts at
    the first comma outside quotes."""
    body = line[len("#EXTINF:"):]
    quoted = False
    for i, ch in enumerate(body):
        if ch == '"':
            quoted = not quoted
        elif ch == "," and not quoted:
            return _attrs(body[:i]), body[i + 1:].strip()
    return _attrs(body), ""


def parse_m3u(text: str) -> list[dict]:
    """The playlist's entries: {"name", "url", "group", "tvg_id", "logo", "chno", "country"}."""
    entries: list[dict] = []
    attrs: dict[str, str] | None = None
    title = ""
    group_line: str | None = None
    for raw in _LINES.split(text):
        line = raw.strip()
        if line.startswith("﻿"):
            line = line[1:].strip()
        else:
            line = line.replace("﻿", "", 1)
        if not line:
            continue
        if line.startswith("#EXTINF:"):
            attrs, title = _split_extinf(line)
            group_line = None
        elif line.startswith("#EXTGRP:"):
            group_line = _blank(line[len("#EXTGRP:"):])
        elif line.startswith("#"):
            continue
        elif attrs is not None:
            a = attrs
            name = title if title else (_blank(a.get("tvg-name")) or line)
            entries.append({
                "name": name.strip(),
                "url": line,
                "group": _blank(a.get("group-title")) or group_line,
                "tvg_id": _blank(a.get("tvg-id")),
                "logo": _blank(a.get("tvg-logo")),
                "chno": _blank(a.get("tvg-chno")),
                "country": _blank(a.get("tvg-country")),
            })
            attrs = None
            title = ""
            group_line = None
    return entries


def catalog_from_m3u(entries: list[dict]) -> dict:
    groups: dict[str, dict] = {}
    channels: list[dict] = []
    # how many entries share each group + name: a name keys a channel only when it is the only one of its kind
    shared: dict[str, int] = {}
    for e in entries:
        if not playable_url(e["url"]):
            continue
        base = f"{slug(e['group'] or 'Other')}/{slug(tidy_name(e['name']))}"
        shared[base] = shared.get(base, 0) + 1
    used: set[str] = set()
    skipped = 0
    for i, e in enumerate(entries):
        if not playable_url(e["url"]):
            skipped += 1
            continue
        gname = e["group"] or "Other"
        if gname not in groups:
            groups[gname] = {"id": gname, "name": gname, "order": len(groups)}
        name_slug = slug(tidy_name(e["name"]))
        base = f"{slug(gname)}/{name_slug}"
        # the plain key where the name is the only one of its kind, so earlier ticks survive; a name that folds to
        # nothing, or one shared with another entry, is keyed by its address, which stays put when the playlist is
        # reordered
        key = base if name_slug and shared[base] == 1 else f"{slug(gname)}/{name_slug or 'x'}~{stable_hash(e['url'])}"
        while key in used:
            key += "~"
        used.add(key)
        channel = {"key": key, "name": e["name"], "group": gname, "order": i}
        country = country_hint(e["name"], e["country"], gname)
        if country:
            channel["country"] = country
        if e["logo"]:
            channel["logo"] = e["logo"]
        number = _int(e["chno"])
        if number is not None:
            channel["number"] = number
        channels.append(channel)
    return {"groups": list(groups.values()), "channels": channels, "skipped": skipped}


def playlist_catalog(text: str) -> dict:
    """A playlist's text as a catalogue; ValueError when it is not one."""
    head = text.lstrip()
    if head.startswith("﻿"):
        head = head[1:]
    if not head.startswith("#EXTM3U") and "#EXTINF" not in text:
        raise ValueError("that address is not an M3U playlist")
    return catalog_from_m3u(parse_m3u(text))


# ---- Xtream ------------------------------------------------------------------------------------------------------------

def _str(value) -> str:
    return "" if value is None else str(value)


def catalog_from_xtream(categories: list, streams: list) -> dict:
    """player_api.php's get_live_categories + get_live_streams."""
    groups: list[dict] = []
    for i, c in enumerate(categories):
        if not isinstance(c, dict):
            continue
        gid = _str(c.get("category_id"))
        groups.append({"id": gid, "name": _blank(c.get("category_name")) or gid, "order": i})
    known = {g["id"] for g in groups}
    names = {g["id"]: g["name"] for g in groups}
    channels: list[dict] = []
    for i, s in enumerate(streams):
        if not isinstance(s, dict):
            continue
        kind = _blank(s.get("stream_type")) or "live"
        if kind not in ("live", "created_live", "radio_streams"):
            continue
        sid = _str(s.get("stream_id")).strip()
        if not sid:
            continue
        gid = _str(s.get("category_id"))
        if gid not in known:
            gid = "_other"
        channel = {"key": sid, "name": _blank(s.get("name")) or sid, "group": gid, "order": i}
        country = country_hint(channel["name"], None, names.get(gid))
        if country:
            channel["country"] = country
        logo = _blank(s.get("stream_icon"))
        if logo:
            channel["logo"] = logo
        number = _int(s.get("num"))
        if number is not None:
            channel["number"] = number
        if kind == "radio_streams":
            channel["radio"] = True
        channels.append(channel)
    if any(c["group"] == "_other" for c in channels):
        groups.append({"id": "_other", "name": "Other", "order": len(groups)})
    return {"groups": groups, "channels": channels, "skipped": 0}


# ---- countries and guide files (lib/core/model.dart countryHint, lib/core/guide.dart) --------------------------------

_COUNTRY_NAMES = {
    "uk": "GB", "gb": "GB", "united kingdom": "GB", "great britain": "GB", "england": "GB", "scotland": "GB", "wales": "GB",
    "northern ireland": "GB",
    "ireland": "IE", "ie": "IE", "irl": "IE",
    "norway": "NO", "no": "NO", "sweden": "SE", "se": "SE", "denmark": "DK", "dk": "DK", "finland": "FI", "fi": "FI",
    "iceland": "IS", "is": "IS",
    "germany": "DE", "de": "DE", "austria": "AT", "at": "AT", "switzerland": "CH", "ch": "CH", "netherlands": "NL", "nl": "NL",
    "belgium": "BE", "be": "BE", "france": "FR", "fr": "FR", "spain": "ES", "es": "ES", "italy": "IT", "it": "IT",
    "portugal": "PT", "pt": "PT", "poland": "PL", "pl": "PL",
    "usa": "US", "us": "US", "united states": "US", "canada": "CA", "ca": "CA",
    "australia": "AU", "au": "AU", "new zealand": "NZ", "nz": "NZ",
}
_TAG_NOISE = re.compile(r"[:|\s+]")
_TAG_SPLIT = re.compile(r"[-/]")


def country_hint(name: str, tvg_country: str | None = None, group: str | None = None) -> str | None:
    """The country a channel belongs to, as the TV reads it: the playlist's tvg-country, a prefix on the name ("DK: TV3",
    "US-S: NHL NETWORK"), a prefix on its group ("NO| NORWAY"), else its group when that names a country ("Denmark")."""
    given = (tvg_country or "").strip().lower()
    if given:
        return _COUNTRY_NAMES.get(given) or (given.upper() if len(given) == 2 else None)
    for text in (name, group or ""):
        m = _PREFIX.match(without_marks(text))
        if not m:
            continue
        tag = _TAG_SPLIT.split(_TAG_NOISE.sub("", m.group(0)))[0].lower()
        code = _COUNTRY_NAMES.get(tag)
        if code:
            return code
    return _COUNTRY_NAMES.get((group or "").strip().lower())


# epgshare01's free country files the TVs offer in Settings > Guide: the app's codes in the app's order (lib/core/guide.dart
# epgFiles; change both together). The page ticks them; the file's "epg" list carries them to every TV.
GUIDE_FILES = (("UK", "UK"), ("NO", "Norway"), ("SE", "Sweden"), ("DK", "Denmark"), ("FI", "Finland"), ("IE", "Ireland"),
               ("US", "USA"), ("US_SPORTS", "US teams"), ("CA", "Canada"))
GUIDE_CODES = tuple(code for code, _ in GUIDE_FILES)


def epg_code_for(country: str | None) -> str | None:
    """The file a channel's country calls for ("GB" -> UK, "NO" -> NO); None for a country without a file here."""
    if not country:
        return None
    code = "UK" if country == "GB" else country
    return code if code in GUIDE_CODES else None

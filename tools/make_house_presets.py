"""Builds assets/house/presets.json (lib/core/presets.dart) from a household's channel list, and checks the list.

Usage:
    python tools/make_house_presets.py <list.md> --env <.env> [--sportsdb-env <.env>] [--check] [--out assets/house/presets.json]

The list (kept out of the repository) holds:
    Code: 12345678
    Source: My provider
    My Teams: <config.json>     the built-in My Teams channel (MyTeamsTV's config.json: teams, feeds, options), with
                                the TheSportsDB key from SPORTSDB_API_KEY in --env or --sportsdb-env
    My Teams address: <url>     a hosted copy opened first (e.g. a house's Home Assistant /myteams/); the built-in copy
                                when it does not answer
    ## Channels
    - GROUP: word; word         each channel of the provider group whose name holds one of the words
    - GROUP: all                the whole group
    - GROUP -> Name: ...        the group shown on the TV as Name
    Web guide: <url>            an XMLTV guide for the Web category's sites (matched by host or name), e.g. the one a
                                house's Home Assistant hosts at /myteams/guide.xml
    ## Channels: Name           a second provider (0.99.10005), a preset of its own opened by the same code; its
    Env: <.env>                 section names the .env with its IPTV_XTREAM_URL, _USERNAME and _PASSWORD,
    Guides: NO                  may name guide files of its own, and lists its groups as above - or none: the
    - GROUP -> Name: all        connection alone, its channels ticked on the TV (Mark, 6 Dec 2026)
    ## Web
    - Name: https://...         a site for the guide's Web category
    ## GitHub                   the picks library (0.99.10007, lib/core/github_sync.dart): a private repository
    - Repo: owner/name          the TVs save their picks file to and load it from, and a fine-grained token for
    - Token: <token>            that one repository (Contents: read and write), locked with the code; with no
    - Path: nevermore-picks.json  token the section is left out of the build, and said

The .env gives the Xtream server (IPTV_XTREAM_URL) written into the preset. With --check it also gives the login to
read the provider's groups and channels (list calls only, no stream) and shows what each line ticks. The login is never
written or printed.
"""
import argparse
import base64
import hashlib
import json
import os
import pathlib
import re
import sys
import urllib.parse
import urllib.request


def read_env(path):
    values = {}
    for line in pathlib.Path(path).read_text(encoding="utf-8").splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            key, value = line.split("=", 1)
            values[key.strip()] = value.strip().strip('"')
    return values


def read_list(path):
    """(code, source name, guides, groups, sites, (My Teams config path, My Teams address), Web guide, logins, more
    providers) from the list. Logins: the "## Logins" lines `- <Web site name>: <user> / <password>`, locked with
    the code. More providers: the `## Channels: Name` sections, {name: {"env", "guides", "groups"}}. GitHub: the
    `## GitHub` lines as {"repo", "token", "path"} (lower-case keys, whatever was given)."""
    code = source = myteams = myteams_url = web_guide = None
    guides = []
    groups, sites, logins = [], [], []
    extras = {}
    github = {}
    current = None  # the `## Channels: Name` provider whose section is being read
    section = None
    for raw in pathlib.Path(path).read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if line.startswith("## "):
            section = line[3:].strip().lower()
            current = None
            if section.startswith("channels:"):
                name = line[3:].split(":", 1)[1].strip()
                current = extras.setdefault(name, {"env": None, "guides": [], "groups": []})
                section = "channels"
            continue
        if line.lower().startswith("code:"):
            code = line.split(":", 1)[1].strip()
        elif line.lower().startswith("source:"):
            source = line.split(":", 1)[1].strip()
        elif line.lower().startswith("my teams address:"):
            myteams_url = line.split(":", 1)[1].strip()
        elif line.lower().startswith("web guide:"):
            web_guide = line.split(":", 1)[1].strip()
        elif line.lower().startswith("my teams:"):
            myteams = line.split(":", 1)[1].strip()
        elif line.lower().startswith("env:"):
            if current is None:
                sys.exit("an Env: line belongs in a `## Channels: Name` section")
            current["env"] = line.split(":", 1)[1].strip()
        elif line.lower().startswith("guides:"):
            # epgshare01 files ticked with the picks (lib/core/guide.dart epgFiles codes: UK, NO, US, US_SPORTS, CA...)
            found = [g.strip().upper() for g in line.split(":", 1)[1].split(",") if g.strip()]
            if current is None:
                guides = found
            else:
                current["guides"] = found
        elif not line.startswith("- ") or "`" in line:
            continue
        elif section == "channels":
            spec, _, picks = line[2:].partition(":")
            group, _, name = spec.partition("->")
            entry = {"group": group.strip()}
            if name.strip():
                entry["name"] = name.strip()
            if picks.strip().lower() == "all":
                entry["all"] = True
            else:
                entry["channels"] = [p.strip().lower() for p in picks.split(";") if p.strip()]
            (groups if current is None else current["groups"]).append(entry)
        elif section == "web":
            m = re.match(r"^- (.+?):\s+(https?://\S+)$", line)
            if m:
                sites.append({"name": m.group(1).strip(), "url": m.group(2)})
        elif section == "logins":
            # - Site name: user / password   (the first " / " divides them; a password may hold one itself)
            name, _, rest = line[2:].partition(":")
            user, sep, password = rest.strip().partition(" / ")
            if name.strip() and sep and user.strip() and password.strip():
                logins.append({"name": name.strip(), "user": user.strip(), "password": password.strip()})
            else:
                sys.exit(f"a login line needs `- Site name: user / password`: {line}")
        elif section == "github":
            # - Repo: owner/name, - Token: ..., - Path: the file in the repository (nevermore-picks.json when absent)
            key, _, value = line[2:].partition(":")
            github[key.strip().lower()] = value.strip()
    if not code or not source:
        sys.exit("the list needs a Code: and a Source: line")
    return code, source, guides, groups, sites, (myteams, myteams_url), web_guide, logins, extras, github


def provider_call(base, user, password, action):
    query = urllib.parse.urlencode({"username": user, "password": password, "action": action})
    req = urllib.request.Request(f"{base}/player_api.php?{query}", headers={"User-Agent": "NevermoreIPTV-check"})
    with urllib.request.urlopen(req, timeout=120) as resp:
        return json.loads(resp.read().decode("utf-8", "replace"))


def check(env, groups):
    """Prints what each line ticks at the provider now (as lib/core/presets.dart applies it)."""
    base = env["IPTV_XTREAM_URL"].rstrip("/")
    user, password = env["IPTV_XTREAM_USERNAME"], env["IPTV_XTREAM_PASSWORD"]
    categories = provider_call(base, user, password, "get_live_categories")
    streams = provider_call(base, user, password, "get_live_streams")
    by_name = {str(c.get("category_name", "")).strip().lower(): str(c.get("category_id")) for c in categories}
    total, problems = 0, 0
    for g in groups:
        gid = by_name.get(g["group"].lower())
        label = g["group"] + (f" -> {g['name']}" if "name" in g else "")
        if gid is None:
            print(f"  MISSING group {g['group']}")
            problems += 1
            continue
        members = [s for s in streams if str(s.get("category_id")) == gid]
        if g.get("all"):
            print(f"  {label}: all {len(members)}")
            total += len(members)
            continue
        ticked = []
        for word in g["channels"]:
            hits = [s["name"] for s in members if word in str(s.get("name", "")).lower()]
            if not hits:
                print(f"  MISSING in {g['group']}: {word}")
                problems += 1
            ticked += [h for h in hits if h not in ticked]
        print(f"  {label}: {len(ticked)} - {' | '.join(ticked)}")
        total += len(ticked)
    if not groups:
        # a connection only (no group lines): what the TV will offer to tick
        print(f"  no group lines: the connection alone, {len(streams)} channels in {len(categories)} groups to tick on the TV")
    print(f"{total} channels, {problems} line(s) to look at")


SCRYPT_N = 16384


def site_host(url):
    """The host a site's sign-in is kept under, as lib/core/site_logins.dart siteHost: lower case, "www." aside."""
    host = (urllib.parse.urlparse(url).hostname or "").lower()
    return host[4:] if host.startswith("www.") else host


def lock_login(code, username, password, sites=None, github=None):
    """The login locked with the code: scrypt for the key, AES-256-GCM for the text (lib/core/preset_lock.dart opens
    it). The code itself is not written down: the TV finds the preset by the code opening it. [sites]: the Web
    sites' own sign-ins by host ({host: {"user", "password"}}), locked with it (5 Dec 2026). [github]: the picks
    library's {"repo", "token", "path"}, locked with it too (6 Dec 2026)."""
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM

    salt, nonce = os.urandom(16), os.urandom(12)
    key = hashlib.scrypt(code.encode(), salt=salt, n=SCRYPT_N, r=8, p=1, dklen=32, maxmem=64 * 1024 * 1024)
    inside = {"username": username, "password": password}
    if sites:
        inside["sites"] = sites
    if github:
        inside["github"] = github
    data = AESGCM(key).encrypt(nonce, json.dumps(inside).encode(), None)
    b64 = lambda b: base64.b64encode(b).decode()
    return {"kdf": "scrypt", "n": SCRYPT_N, "r": 8, "p": 1, "len": len(code), "cipher": "aes-256-gcm",
            "salt": b64(salt), "nonce": b64(nonce), "data": b64(data)}


def main():
    args = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    args.add_argument("list")
    args.add_argument("--env", required=True)
    args.add_argument("--sportsdb-env", help="a .env holding SPORTSDB_API_KEY, for the My Teams channel")
    args.add_argument("--check", action="store_true")
    args.add_argument("--out", default=str(pathlib.Path(__file__).resolve().parent.parent / "assets/house/presets.json"))
    a = args.parse_args()
    code, source, guides, groups, sites, (myteams, myteams_url), web_guide, logins, extras, github = read_list(a.list)
    env = read_env(a.env)
    # no plain code in the file: the login is locked with it (Mark, 27 Oct 2026: "i want to ship it with this")
    preset = {"name": source, "server": env["IPTV_XTREAM_URL"], "groups": groups}
    if guides:
        preset["guides"] = guides
    # the Web sites' sign-ins ride in the same lock, by host (Mark, 5 Dec 2026: "store the passwords for the web
    # logins somewhere")
    site_logins = {}
    for login in logins:
        site = next((x for x in sites if x["name"].lower() == login["name"].lower()), None)
        if site is None:
            sys.exit(f"the login for {login['name']!r} names no site of the Web section")
        site_logins[site_host(site["url"])] = {"user": login["user"], "password": login["password"]}
    # the picks library on GitHub rides in the lock too (Mark, 6 Dec 2026: "a sync channels to and from GitHub
    # option"); a repository without a token is left out, with a word
    picks_library = None
    if github.get("repo"):
        if github.get("token"):
            picks_library = {"repo": github["repo"], "token": github["token"]}
            if github.get("path"):
                picks_library["path"] = github["path"]
        else:
            print(f"GitHub: {github['repo']} has no Token: line yet, so the picks library is left out of this build")
    preset["lock"] = lock_login(code, env["IPTV_XTREAM_USERNAME"], env["IPTV_XTREAM_PASSWORD"], site_logins,
                                picks_library)
    presets = [preset]
    # the other providers (0.99.10005): a preset each, its login from its own .env, locked with the same code; the
    # app applies every preset the code opens
    for name, extra in extras.items():
        if not extra["env"]:
            sys.exit(f"`## Channels: {name}` needs an Env: line naming its .env")
        more = read_env(extra["env"])
        other = {"name": name, "server": more["IPTV_XTREAM_URL"], "groups": extra["groups"]}
        if extra["guides"]:
            other["guides"] = extra["guides"]
        other["lock"] = lock_login(code, more["IPTV_XTREAM_USERNAME"], more["IPTV_XTREAM_PASSWORD"])
        presets.append(other)
    house = {"presets": presets, "sites": sites}
    if web_guide:
        house["web_guide"] = web_guide
    if myteams:
        # the key travels plain in the house file: Mark is the app's only user (15 Nov 2026: "im the only person to
        # use the app so it can carry"); lib/core/myteams_server.dart keeps it off the page itself
        key = env.get("SPORTSDB_API_KEY") or (read_env(a.sportsdb_env).get("SPORTSDB_API_KEY") if a.sportsdb_env else None)
        if not key:
            sys.exit("My Teams needs SPORTSDB_API_KEY: in --env, or pass --sportsdb-env <.env>")
        house["myteams"] = {"key": key, "config": json.loads(pathlib.Path(myteams).read_text(encoding="utf-8"))}
        if myteams_url:
            # the house's hosted copy (Home Assistant's myteams_tv), opened first; the built-in one when it does not answer
            house["myteams"]["url"] = myteams_url if myteams_url.endswith("/") else myteams_url + "/"
    out = pathlib.Path(a.out)
    out.write_text(json.dumps(house, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    teams = len(house.get("myteams", {}).get("config", {}).get("teams", []))
    print(f"wrote {out}: {len(groups)} groups, {len(sites)} sites" + (", their guide" if web_guide else "")
          + (f", {len(site_logins)} site sign-ins in the lock" if site_logins else "")
          + (f", GitHub {picks_library['repo']} in the lock" if picks_library else "")
          + (f", My Teams ({teams} teams)" if myteams else "")
          + (f", {len(extras)} more provider(s): {', '.join(extras)}" if extras else ""))
    if a.check:
        check(env, groups)
        for name, extra in extras.items():
            print(f"-- {name}")
            check(read_env(extra["env"]), extra["groups"])


main()

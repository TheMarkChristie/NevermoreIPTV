r"""Put the IPTV picks page on a house's Home Assistant, at https://<house address>/iptv-picks (an admin's login).

    python Z:\Personal\NevermoreIPTV\tools\deploy_ha.py --house scotland
    python Z:\Personal\NevermoreIPTV\tools\deploy_ha.py --house scotland --restart     may restart Home Assistant
                                                        where a reload will not do (check who is in first)

It never restarts Home Assistant without --restart.

1. runs the page in jsdom first (ha\tests\page_check.js) so a page that crashes on start never goes out;
2. writes every file of ha\custom_components\nevermore_picks through the house's File editor app
   (Z:\Personal\HomeAssistant\tools\ha_files.py: the old copy kept, the file read back after writing); files already
   the same are left alone;
3. takes the new code up. A house that has never run the integration needs one start of Home Assistant to read its
   folder (the list of integrations that can be set up says whether it has): with --restart the script restarts it,
   without it the files wait and the script says so (ask before restarting a lived-in house), and a run after the
   restart carries on from here. Where the house runs it already, the integration's entry is reloaded (no restart;
   the integration reads its modules again on a reload) unless __init__.py, manifest.json or config_flow.py changed,
   the parts Home Assistant itself holds: those wait for a restart too. A page-only change (www/picks.js) needs
   neither: the page is read from disk on each load;
4. adds the integration's entry when the house has none, with the repository, token and path from the house file's
   GitHub section (docs\House-Channels.md; the config flow checks the token sees the repository; nothing is printed);
5. reads the page's script and the integration's state back from the house's own address and prints the page's
   address.
"""
import argparse
import json
import os
import pathlib
import re
import subprocess
import sys
import time
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
PKG = ROOT / "ha" / "custom_components" / "nevermore_picks"
HA_TOOLS = pathlib.Path(r"Z:\Personal\HomeAssistant\tools")
REMOTE = "custom_components/nevermore_picks"
DOMAIN = "nevermore_picks"
HELD_BY_HA = ("__init__.py", "manifest.json", "config_flow.py")  # a reload does not read these again


def github_setup(house_file):
    """The house file's GitHub section: {"repo", "token", "path"} (the token is never printed)."""
    text = pathlib.Path(house_file).read_text(encoding="utf-8")
    parts = re.split(r"^## GitHub\s*$", text, maxsplit=1, flags=re.M)
    if len(parts) < 2:
        raise SystemExit(f"no '## GitHub' section in {house_file}")
    section = re.split(r"^## ", parts[1], maxsplit=1, flags=re.M)[0]
    found = {}
    for key in ("Repo", "Token", "Path"):
        m = re.search(rf"^-\s*{key}:\s*(.*?)\s*$", section, re.M)
        found[key.lower()] = (m.group(1) if m else "").strip()
    if not found["repo"] or not found["token"]:
        raise SystemExit(f"the GitHub section of {house_file} needs Repo and Token lines")
    return {"repo": found["repo"], "token": found["token"], "path": found["path"] or "nevermore-picks.json"}


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--house", required=True)
    ap.add_argument("--house-file", default=str(ROOT / "docs" / "House-Channels.md"),
                    help="the house file whose GitHub section sets the entry up (the first time only)")
    ap.add_argument("--skip-page-check", action="store_true", help="deploy without running the page in jsdom first")
    restart = ap.add_mutually_exclusive_group()
    restart.add_argument("--restart", action="store_true",
                         help="restart Home Assistant where a reload will not take the new code up (a lived-in house: "
                              "check who is in and ask first)")
    restart.add_argument("--no-restart", action="store_true",
                         help="never restart (what happens without --restart too): code that a reload cannot take up "
                              "goes live at the next restart")
    a = ap.parse_args()

    if not a.skip_page_check:
        check = ROOT / "ha" / "tests" / "page_check.js"
        if (ROOT / "ha" / "tests" / "node_modules" / "jsdom").exists():
            r = subprocess.run(["node", str(check)])
            if r.returncode != 0:
                raise SystemExit("the page failed its check (above): nothing deployed")
        else:
            print("page check skipped: run  npm install --prefix ha\\tests  once")

    os.environ["HA_HOUSE"] = a.house  # the house tools resolve it at import
    sys.path.insert(0, str(HA_TOOLS))
    import ha  # noqa: E402
    from ha_files import FileEditor  # noqa: E402
    from ha_ws import call  # noqa: E402

    # 2. the files
    fe = FileEditor()
    changed, code_changed, needs_restart = [], False, False
    for f in sorted(p for p in PKG.rglob("*") if p.is_file() and "__pycache__" not in p.parts):
        rel = f"{REMOTE}/{f.relative_to(PKG).as_posix()}"
        text = f.read_text(encoding="utf-8")
        if fe.exists(rel) and fe.read(rel) == text:
            continue
        fe.replace(rel, text)
        changed.append(rel)
        if f.suffix in (".py", ".json") and f.parent.name not in ("www", "translations"):
            code_changed = True
            if f.name in HELD_BY_HA:
                needs_restart = True
    names = ", ".join(pathlib.PurePosixPath(c).name for c in changed)
    print(f"{len(changed)} file(s) written" + (f": {names}" if changed else ""))

    base = ha.house.url.rstrip("/")

    def live():
        with urllib.request.urlopen(base + "/nevermore-picks/since", timeout=30) as r:
            return json.load(r)

    def known():
        """Whether Home Assistant has read the integration's folder: it is then among the integrations that can be set up."""
        return DOMAIN in (ha.house.rest("GET", "config/config_entries/flow_handlers") or [])

    def restart_now(why):
        print(f"restarting Home Assistant on {a.house} ({why})")
        subprocess.run([sys.executable, str(HA_TOOLS / "ha_restart.py"), "--house", a.house], check=True)

    later = (f"check who is in (ask first for a lived-in house), then  python {HA_TOOLS / 'ha_restart.py'} --house "
             f"{a.house}  and run this script again")

    # 3. take the code up
    if not known():
        if not a.restart:
            raise SystemExit("the files are written and nothing was restarted. Home Assistant has not taken the "
                             f"integration up yet (only a start reads a new integration's folder): {later}")
        restart_now("a new integration")
        if not known():
            raise SystemExit("Home Assistant is back but does not list the integration: see Settings > System > Logs")
    entries = call({"type": "config_entries/get", "domain": DOMAIN}) or []
    loaded = [e for e in entries if e.get("state") == "loaded"]
    if entries and (code_changed or a.restart):
        if code_changed and loaded and not needs_restart:
            try:
                since = live().get("since")
            except Exception as err:  # noqa: BLE001 - not answering: a reload cannot be confirmed
                raise SystemExit(f"a reload could not be confirmed: the house did not answer ({type(err).__name__}: {err}). "
                                 f"The files are written and nothing was restarted. Reload the entry in Home Assistant, "
                                 f"or {later}") from None
            got = ha.house.rest("POST", f"config/config_entries/entry/{loaded[0]['entry_id']}/reload", {})
            time.sleep(3)
            now = live().get("since")
            if got.get("require_restart") or not now or now == since:
                raise SystemExit(f"the reload did not take the new code up ({got}): {later}")
            print("integration reloaded: the new code is running (no restart)")
        elif a.restart:  # the one way to a restart: asked for on the command line
            restart_now("changed integration code" if code_changed else "asked for")
        else:
            why = ("__init__.py, manifest.json or config_flow.py changed" if needs_restart
                   else f"its entry is not loaded ({', '.join(sorted({str(e.get('state')) for e in entries}))})")
            print(f"integration code changed and {why}: live after the next restart ({later})")

    # 4. the entry
    if not entries:
        setup = github_setup(a.house_file)
        flow = ha.house.rest("POST", "config/config_entries/flow", {"handler": DOMAIN, "show_advanced_options": False})
        done = ha.house.rest("POST", f"config/config_entries/flow/{flow['flow_id']}", setup)
        if done.get("type") != "create_entry":
            raise SystemExit(f"the entry was not made: {done.get('errors') or done.get('reason') or done.get('type')}")
        print("entry added:", done.get("title"), "for", setup["repo"])
        time.sleep(2)

    # 5. read back
    state = live()
    with urllib.request.urlopen(base + "/nevermore-picks/picks.js", timeout=30) as r:
        script = r.status, len(r.read())
    print(f"integration: set up={state.get('set_up')} since={state.get('since')}; script: HTTP {script[0]}, {script[1] // 1024} KB")
    print("IPTV picks:", base + "/iptv-picks")


if __name__ == "__main__":
    main()

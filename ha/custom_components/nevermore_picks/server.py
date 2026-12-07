"""The page's side on the house: the picks file read from GitHub and held (Picks), the sources' lists (lists.py), the
page's script served, the panel registered, and what the page asks over the websocket - an admin's login on every
call:

    nevermore_picks/get   {reload?}                      the setup, the file (sha, when), the picks without their
                                                         logins, and what is known of each source's list
    nevermore_picks/list  {source, refresh?}             a source's catalogue (groups and channels with their keys)
    nevermore_picks/save  {selections, group_order, sha, epg?} the picks written to GitHub as a commit over [sha]; the
                          guide files the channels showing call for are added; the answer carries the file's epg list
    nevermore_picks/load                                 the file read again (edits on the page thrown away)

The page edits the selections and the guide's category order only; the sources with their logins, the GitHub setup
and everything else in the file stay as the file had them (merge_for_save). A save names the sha the page loaded, and
the house asks GitHub for the current one first, so a TV's save in between is never written over.
"""
from __future__ import annotations

import hashlib
import json
import logging
import time
from datetime import datetime, timezone
from pathlib import Path

from aiohttp import web

from homeassistant.components.http import HomeAssistantView
from homeassistant.core import HomeAssistant
from homeassistant.helpers.aiohttp_client import async_get_clientsession

from .catalog import GUIDE_CODES, GUIDE_FILES, country_hint, epg_code_for
from .github import GitHubClient, GitHubError
from .lists import ListError, Lists

_LOGGER = logging.getLogger(__name__)

DOMAIN = "nevermore_picks"
HERE = Path(__file__).parent
PANEL = "iptv-picks"
SCRIPT_URL = "/nevermore-picks/picks.js"
SAVE_MESSAGE = "Picks saved from the picks page"


def clean_epg(value) -> list:
    """The guide files a list names: known codes only (catalog.py GUIDE_FILES), in the catalogue's order."""
    given = {str(x) for x in value} if isinstance(value, list) else set()
    return [code for code in GUIDE_CODES if code in given]


def is_shown(channel: dict, sel: dict) -> bool:
    """The TV's rule (lib/core/model.dart isShown): the channel's own on or off when set, else its group's tick."""
    own = (sel.get("channels") or {}).get(channel.get("key"))
    if isinstance(own, dict) and "on" in own:
        return own["on"] is True
    return (sel.get("groups") or {}).get(channel.get("group")) is True


def needed_epg(document: dict, selections, catalogs: dict) -> list:
    """The guide files the channels showing call for: the epgshare01 file of each shown channel's country, over the
    sources whose list is on hand (the TV applies the same rule, lib/core/library.dart neededEpg). Mark, 7 Dec 2026:
    "if the channels are selected that it auto gets the EPG for it"."""
    out: set[str] = set()
    given = selections if isinstance(selections, dict) else {}
    for s in document.get("sources", []):
        if not isinstance(s, dict):
            continue
        sid = str(s.get("id", ""))
        catalog = catalogs.get(sid)
        if not catalog:
            continue
        sel = clean_selection(given.get(sid))
        names = {g.get("id"): g.get("name") for g in catalog.get("groups", []) if isinstance(g, dict)}
        for c in catalog.get("channels", []):
            if not is_shown(c, sel):
                continue
            # a list read before the lists carried a country: the name and the group say what they can
            country = c.get("country") or country_hint(str(c.get("name") or ""), None, names.get(c.get("group")))
            code = epg_code_for(country)
            if code:
                out.add(code)
    return [code for code in GUIDE_CODES if code in out]


def _iso(epoch: float | None) -> str | None:
    return None if epoch is None else datetime.fromtimestamp(epoch, timezone.utc).isoformat().replace("+00:00", "Z")


# ---- the picks file's shape (the app's lib/core/model.dart Selection and lib/core/picks.dart) -----------------------

def clean_selection(data) -> dict:
    """A selection as the TV reads one, tolerating anything missing: ticked groups, per-channel choices (on, name,
    guide), the orders, the renamed groups."""
    if not isinstance(data, dict):
        data = {}

    def mapping(v) -> dict:
        return {str(k): x for k, x in v.items()} if isinstance(v, dict) else {}

    channels = {}
    for key, own in mapping(data.get("channels")).items():
        if not isinstance(own, dict):
            continue
        entry = {}
        if "on" in own and own["on"] is not None:
            entry["on"] = own["on"] is True
        for field in ("name", "guide"):
            value = str(own.get(field) or "").strip()
            if value:
                entry[field] = value
        if entry:
            channels[key] = entry
    return {
        "groups": {k: True for k, v in mapping(data.get("groups")).items() if v is True},
        "channels": channels,
        "group_order": [str(x) for x in (data.get("group_order") if isinstance(data.get("group_order"), list) else [])],
        "channel_order": [str(x) for x in (data.get("channel_order") if isinstance(data.get("channel_order"), list) else [])],
        "group_names": {k: str(v).strip() for k, v in mapping(data.get("group_names")).items() if str(v or "").strip()},
    }


def public_picks(document: dict) -> dict:
    """The file for the page: the sources by id, kind and name only (an address or a login never leaves the house),
    each source's selection, the guide's category order."""
    sources = [s for s in document.get("sources", []) if isinstance(s, dict)]
    selections = document.get("selections") if isinstance(document.get("selections"), dict) else {}
    return {
        "sources": [{"id": str(s.get("id", "")), "kind": "m3u" if s.get("kind") == "m3u" else "xtream",
                     "name": str(s.get("name") or "")} for s in sources],
        "selections": {str(s.get("id", "")): clean_selection(selections.get(str(s.get("id", "")))) for s in sources},
        "group_order": [str(x) for x in (document.get("group_order") if isinstance(document.get("group_order"), list) else [])],
        "epg": clean_epg(document.get("epg")),
        "exported": document.get("exported"),
        "app": document.get("app"),
    }


def merge_for_save(document: dict, selections, group_order, epg=None, needed=()) -> dict:
    """The file to write: the held document with the page's selections (for the sources the file has), category order
    and, when given, guide files, plus the files the channels showing call for ([needed], add-only); everything else
    as it was."""
    doc = json.loads(json.dumps(document))  # a copy, deep
    ids = [str(s.get("id", "")) for s in doc.get("sources", []) if isinstance(s, dict)]
    given = selections if isinstance(selections, dict) else {}
    old = doc.get("selections") if isinstance(doc.get("selections"), dict) else {}
    doc["selections"] = {sid: clean_selection(given[sid] if sid in given else old.get(sid)) for sid in ids}
    doc["group_order"] = [str(x) for x in (group_order if isinstance(group_order, list) else [])]
    if isinstance(epg, list) or needed:
        base = epg if isinstance(epg, list) else doc.get("epg")
        doc["epg"] = clean_epg(list(base if isinstance(base, list) else []) + list(needed))
    doc["exported"] = _iso(time.time())
    return doc


def picks_text(document: dict) -> str:
    """The file's text, laid out as the TV writes it (one space of indent)."""
    return json.dumps(document, indent=1, ensure_ascii=False)


class Picks:
    """The picks file as last read from GitHub, and the saves over it."""

    def __init__(self, github: GitHubClient) -> None:
        self.github = github
        self.sha: str | None = None
        self.document: dict | None = None
        self.at: float | None = None  # when the file was last read or written

    async def load(self) -> None:
        got = await self.github.fetch()
        if got is None:
            self.sha, self.document, self.at = None, None, time.time()
            return
        sha, text = got
        try:
            doc = json.loads(text)
        except ValueError as err:
            raise GitHubError(f"{self.github.label} is not JSON") from err
        if not isinstance(doc, dict) or not isinstance(doc.get("sources"), list):
            raise GitHubError(f"{self.github.label} is not a picks file")
        self.sha, self.document, self.at = sha, doc, time.time()

    def source(self, source_id: str) -> dict | None:
        """A source as the file has it, with its login, for the list reader."""
        for s in (self.document or {}).get("sources", []):
            if isinstance(s, dict) and str(s.get("id", "")) == source_id:
                return s
        return None

    def state(self, lists: Lists | None) -> dict:
        public = public_picks(self.document) if self.document is not None else None
        return {
            "setup": {"repo": self.github.repo, "path": self.github.path, "label": self.github.label},
            "file": {"sha": self.sha, "at": _iso(self.at)} if self.document is not None else None,
            "checked": _iso(self.at),
            "guide_files": [{"code": code, "name": name} for code, name in GUIDE_FILES],
            "picks": public,
            "lists": {s["id"]: lists.status(s["id"]) for s in public["sources"]} if public and lists else {},
        }

    async def save(self, selections, group_order, sha, epg=None, needed=()) -> str:
        if self.document is None:
            raise GitHubError("nothing is loaded: Load from GitHub first")
        if sha != self.sha:
            raise GitHubError("this page holds an older copy than the house has read: Load from GitHub first")
        got = await self.github.fetch()
        if (got[0] if got else None) != self.sha:
            raise GitHubError("GitHub's file changed since this page loaded it (a TV saved): Load from GitHub, then "
                              "make the change again")
        doc = merge_for_save(self.document, selections, group_order, epg, needed)
        new_sha = await self.github.put(picks_text(doc), self.sha, SAVE_MESSAGE)
        self.document, self.sha, self.at = doc, new_sha, time.time()
        return new_sha


# ---- the script, the panel, the websocket ------------------------------------------------------------------------------

class ScriptView(HomeAssistantView):
    """The page's script, read from disk each time (cheap), so an update to it needs no restart. Nothing private in
    it: the page itself needs an admin's login."""

    url = SCRIPT_URL
    name = "nevermore_picks:script"
    requires_auth = False
    cors_allowed = False

    def __init__(self, hass: HomeAssistant) -> None:
        self.hass = hass

    async def get(self, request: web.Request) -> web.Response:
        js = await self.hass.async_add_executor_job((HERE / "www" / "picks.js").read_bytes)
        return web.Response(body=js, content_type="application/javascript", charset="utf-8",
                            headers={"Cache-Control": "no-cache"})


class SinceView(HomeAssistantView):
    """When this code was taken up (a start, or a reload of the entry) and whether an entry is set up: tools/deploy_ha.py
    reads it to confirm a reload. Nothing private."""

    url = "/nevermore-picks/since"
    name = "nevermore_picks:since"
    requires_auth = False
    cors_allowed = False

    def __init__(self, hass: HomeAssistant) -> None:
        self.hass = hass

    async def get(self, request: web.Request) -> web.Response:
        data = self.hass.data.get(DOMAIN, {})
        return web.json_response({"since": data.get("since"), "set_up": data.get("picks") is not None},
                                 headers={"Cache-Control": "no-store"})


def _register_ws(hass: HomeAssistant) -> None:
    from homeassistant.components import websocket_api
    import voluptuous as vol

    def picks_of(connection, msg) -> Picks | None:
        picks = hass.data.get(DOMAIN, {}).get("picks")
        if picks is None:
            connection.send_error(msg["id"], "not_set_up", "IPTV picks is not set up on this Home Assistant")
        return picks

    @websocket_api.websocket_command({vol.Required("type"): "nevermore_picks/get", vol.Optional("reload"): bool})
    @websocket_api.require_admin
    @websocket_api.async_response
    async def ws_get(hass, connection, msg):
        picks = picks_of(connection, msg)
        if picks is None:
            return
        try:
            if msg.get("reload") or picks.at is None:
                await picks.load()
        except GitHubError as err:
            connection.send_error(msg["id"], "github", str(err))
            return
        connection.send_result(msg["id"], picks.state(hass.data[DOMAIN].get("lists")))

    @websocket_api.websocket_command({vol.Required("type"): "nevermore_picks/load"})
    @websocket_api.require_admin
    @websocket_api.async_response
    async def ws_load(hass, connection, msg):
        picks = picks_of(connection, msg)
        if picks is None:
            return
        try:
            await picks.load()
        except GitHubError as err:
            connection.send_error(msg["id"], "github", str(err))
            return
        connection.send_result(msg["id"], picks.state(hass.data[DOMAIN].get("lists")))

    @websocket_api.websocket_command({vol.Required("type"): "nevermore_picks/list", vol.Required("source"): str,
                                      vol.Optional("refresh"): bool})
    @websocket_api.require_admin
    @websocket_api.async_response
    async def ws_list(hass, connection, msg):
        picks = picks_of(connection, msg)
        if picks is None:
            return
        source = picks.source(msg["source"])
        if source is None:
            connection.send_error(msg["id"], "no_source", "the file has no such source: Load from GitHub")
            return
        lists: Lists = hass.data[DOMAIN]["lists"]
        try:
            got = await lists.get(source, refresh=bool(msg.get("refresh")))
        except ListError as err:
            connection.send_error(msg["id"], "list", str(err))
            return
        connection.send_result(msg["id"], {**got, "read": _iso(got["read"])})

    @websocket_api.websocket_command({vol.Required("type"): "nevermore_picks/save", vol.Required("selections"): dict,
                                      vol.Required("group_order"): list, vol.Required("sha"): str,
                                      vol.Optional("epg"): list})
    @websocket_api.require_admin
    @websocket_api.async_response
    async def ws_save(hass, connection, msg):
        picks = picks_of(connection, msg)
        if picks is None:
            return
        # the guide files the channels showing call for, from the lists on hand (none fetched here)
        lists: Lists = hass.data[DOMAIN]["lists"]
        catalogs = {}
        for s in (picks.document or {}).get("sources", []):
            sid = str(s.get("id", "")) if isinstance(s, dict) else ""
            catalog = await lists.catalog(sid) if sid else None
            if catalog:
                catalogs[sid] = catalog
        needed = needed_epg(picks.document, msg["selections"], catalogs) if picks.document else []
        try:
            sha = await picks.save(msg["selections"], msg["group_order"], msg["sha"], msg.get("epg"), needed)
        except GitHubError as err:
            connection.send_error(msg["id"], "github", str(err))
            return
        connection.send_result(msg["id"], {"sha": sha, "at": _iso(picks.at), "epg": clean_epg((picks.document or {}).get("epg"))})

    for command in (ws_get, ws_load, ws_list, ws_save):
        websocket_api.async_register_command(hass, command)


async def async_register(hass: HomeAssistant) -> None:
    """Everything put to work. Called at the start and again on a reload of the entry (__init__.py reads the code
    again first): the websocket commands replace the ones before; the script's route is registered once and reads
    the disk on each call; the lists are rebuilt from their disk cache."""
    data = hass.data.setdefault(DOMAIN, {})
    setup = data.get("setup") or {}
    session = async_get_clientsession(hass)
    data["picks"] = (Picks(GitHubClient(session, setup["repo"], setup["token"], setup.get("path") or "nevermore-picks.json"))
                     if setup.get("repo") and setup.get("token") else None)
    # a new Lists each time: after a reload the old object still runs the old class (7 Dec 2026: a save failed on a method
    # the reloaded class had and the held object had not); the lists on disk are kept, memory refills from them
    data["lists"] = Lists(session, Path(hass.config.path("nevermore_picks", "lists")), hass.async_add_executor_job)
    if not data.get("script_view"):
        hass.http.register_view(ScriptView(hass))
        hass.http.register_view(SinceView(hass))
        data["script_view"] = True
    _register_ws(hass)
    # the page: an admin's login needed, no sidebar entry (open it at /iptv-picks)
    from homeassistant.components import panel_custom

    js = await hass.async_add_executor_job((HERE / "www" / "picks.js").read_bytes)
    version = hashlib.sha1(js).hexdigest()[:10]
    try:
        await panel_custom.async_register_panel(
            hass,
            frontend_url_path=PANEL,
            webcomponent_name="nevermore-picks",
            module_url=f"{SCRIPT_URL}?v={version}",
            require_admin=True,
            config={},
        )
    except ValueError:  # there already (a reload): its script is read from disk on each load anyway
        pass
    data["since"] = time.time()

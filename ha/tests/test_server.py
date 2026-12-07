r"""The integration's pure parts without Home Assistant (its modules are stubbed): the picks file's shape for the page
and for a save, the GitHub client's calls and words, the list reader's scrubbing and cache.

    python -m unittest Z:\Personal\NevermoreIPTV\ha\tests\test_server.py -v
"""
import asyncio
import base64
import importlib.util
import json
import pathlib
import sys
import tempfile
import types
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
PKG = ROOT / "ha" / "custom_components" / "nevermore_picks"


def load_package():
    for name in ("homeassistant", "homeassistant.components", "homeassistant.components.http", "homeassistant.core",
                 "homeassistant.helpers", "homeassistant.helpers.aiohttp_client"):
        sys.modules.setdefault(name, types.ModuleType(name))
    sys.modules["homeassistant.components.http"].HomeAssistantView = type("HomeAssistantView", (), {})
    sys.modules["homeassistant.core"].HomeAssistant = object
    sys.modules["homeassistant.helpers.aiohttp_client"].async_get_clientsession = lambda hass: None
    if "aiohttp" not in sys.modules:
        try:
            import aiohttp  # noqa: F401
        except ImportError:
            mod = types.ModuleType("aiohttp")
            mod.ClientError = Exception
            mod.ClientSession = object
            mod.ClientTimeout = lambda **kw: None
            mod.web = types.SimpleNamespace(Response=object, Request=object)
            sys.modules["aiohttp"] = mod
    # the package without its __init__ (that one needs Home Assistant), so "from .github import" works
    pkg = types.ModuleType("nevermore_picks")
    pkg.__path__ = [str(PKG)]
    sys.modules["nevermore_picks"] = pkg
    mods = {}
    for name in ("catalog", "github", "lists", "server"):
        spec = importlib.util.spec_from_file_location(f"nevermore_picks.{name}", PKG / f"{name}.py")
        mod = importlib.util.module_from_spec(spec)
        sys.modules[f"nevermore_picks.{name}"] = mod
        spec.loader.exec_module(mod)
        mods[name] = mod
    return mods


M = load_package()
S, G, L = M["server"], M["github"], M["lists"]


def run(coro):
    return asyncio.run(coro)


class FakeResponse:
    def __init__(self, status, body):
        self.status = status
        self._body = body
        self.content_length = len(body.encode("utf-8")) if isinstance(body, str) else len(body)

    async def text(self):
        return self._body if isinstance(self._body, str) else self._body.decode("utf-8")

    @property
    def content(self):
        body = self._body.encode("utf-8") if isinstance(self._body, str) else self._body

        async def chunks(_n):
            yield body

        return types.SimpleNamespace(iter_chunked=chunks)

    async def __aenter__(self):
        return self

    async def __aexit__(self, *a):
        return False


class FakeSession:
    """Answers by URL (and method): a list of (status, body) per URL, given in turn."""

    def __init__(self, answers):
        self.answers = {k: list(v) for k, v in answers.items()}
        self.calls = []

    def _answer(self, method, url, kwargs):
        self.calls.append((method, url, kwargs))
        queue = self.answers.get(url) or self.answers.get(method + " " + url)
        if not queue:
            return FakeResponse(599, "no answer scripted for " + url)
        status, body = queue.pop(0) if len(queue) > 1 else queue[0]
        return FakeResponse(status, body)

    def get(self, url, **kw):
        return self._answer("GET", url, kw)

    def put(self, url, **kw):
        return self._answer("PUT", url, kw)


DOC = {
    "nevermore_picks": 1, "exported": "2026-12-06T18:00:00Z", "app": "0.99.10008",
    "sources": [
        {"id": "s1", "kind": "xtream", "name": "Provider", "url": "http://panel.example:8080", "username": "u1", "password": "p1"},
        {"id": "s2", "kind": "m3u", "name": "Free", "url": "https://lists.example/free.m3u?key=secret"},
    ],
    "selections": {"s1": {"groups": {"5": True, "6": False}, "channels": {"101": {"on": True, "name": " F1 "}, "102": {"on": None}},
                          "group_order": ["5"], "channel_order": [], "group_names": {"5": "Sport", "6": " "}}},
    "group_order": ["s1:5"], "epg": ["UK"], "fill": False, "pages": {}, "radio": [],
    "github": {"repo": "o/r", "token": "tok", "path": "nevermore-picks.json"},
}


class TestShape(unittest.TestCase):
    def test_public_picks_carries_no_login(self):
        p = S.public_picks(DOC)
        text = json.dumps(p)
        for secret in ("p1", "u1", "secret", "tok", "panel.example", "lists.example"):
            self.assertNotIn(secret, text)
        self.assertEqual([s["id"] for s in p["sources"]], ["s1", "s2"])
        self.assertEqual(p["sources"][1]["kind"], "m3u")
        self.assertEqual(p["selections"]["s1"]["groups"], {"5": True})
        self.assertEqual(p["selections"]["s1"]["channels"], {"101": {"on": True, "name": "F1"}})
        self.assertEqual(p["selections"]["s1"]["group_names"], {"5": "Sport"})
        self.assertEqual(p["selections"]["s2"], S.clean_selection(None))
        self.assertEqual(p["group_order"], ["s1:5"])
        self.assertEqual(p["epg"], ["UK"])

    def test_merge_keeps_everything_else(self):
        new = {"s1": {"groups": {"7": True}, "channels": {"101": {"on": False}}, "group_order": [], "channel_order": ["101"], "group_names": {}},
               "ghost": {"groups": {"1": True}}}
        doc = S.merge_for_save(DOC, new, ["s1:7", 5])
        self.assertEqual(doc["selections"]["s1"]["groups"], {"7": True})
        self.assertEqual(doc["selections"]["s1"]["channels"], {"101": {"on": False}})
        self.assertEqual(doc["selections"]["s2"], S.clean_selection(None))
        self.assertNotIn("ghost", doc["selections"])
        self.assertEqual(doc["group_order"], ["s1:7", "5"])
        self.assertEqual(doc["sources"], DOC["sources"])  # the logins as they were
        self.assertEqual(doc["github"], DOC["github"])
        self.assertEqual(doc["epg"], ["UK"])  # no guide files given: as they were
        self.assertNotEqual(doc["exported"], DOC["exported"])
        with_epg = S.merge_for_save(DOC, new, [], ["FI", "bogus", "NO", "NO"])
        self.assertEqual(with_epg["epg"], ["NO", "FI"])  # known codes only, in the catalogue's order
        self.assertEqual(S.merge_for_save(DOC, new, [], [])["epg"], [])
        self.assertEqual([c for c, _ in S.GUIDE_FILES], ["UK", "NO", "SE", "DK", "FI", "IE", "US", "US_SPORTS", "CA"])

    def test_needed_epg_follows_the_channels_showing(self):
        catalogs = {"s1": {"channels": [{"key": "101", "group": "5", "country": "GB"}, {"key": "102", "group": "5", "country": "FI"},
                                        {"key": "103", "group": "6", "country": "SE"}, {"key": "104", "group": "6", "country": "IS"},
                                        {"key": "105", "group": "6"}, {"key": "106", "group": "7", "name": "DK: TV3"},
                                        {"key": "107", "group": "8", "name": "NRK1"}],
                           "groups": [{"id": "7", "name": "Nordic"}, {"id": "8", "name": "NO| NORWAY"}]}}
        sel = {"s1": {"groups": {"5": True}, "channels": {"102": {"on": False}, "103": {"on": True}}}}
        self.assertEqual(S.needed_epg(DOC, sel, catalogs), ["UK", "SE"])  # 102 is off by itself; Iceland has no file
        # a list read before it carried countries: the name's prefix and the group's tag say what they can
        self.assertEqual(S.needed_epg(DOC, {"s1": {"groups": {"7": True, "8": True}}}, catalogs), ["NO", "DK"])
        self.assertEqual(S.needed_epg(DOC, sel, {}), [])  # no list on hand: nothing to say
        self.assertEqual(S.needed_epg(DOC, {"s1": {"groups": {"6": True}}}, catalogs), ["SE"])
        doc = S.merge_for_save(DOC, sel, [], None, ["SE", "UK"])
        self.assertEqual(doc["epg"], ["UK", "SE"])  # added to the file's UK, in the catalogue's order
        doc = S.merge_for_save(DOC, sel, [], ["NO"], ["SE"])
        self.assertEqual(doc["epg"], ["NO", "SE"])  # the page's list plus the needed ones
        self.assertEqual(S.merge_for_save(DOC, sel, [], None, [])["epg"], ["UK"])  # nothing given, nothing needed
        self.assertEqual(DOC["selections"]["s1"]["groups"], {"5": True, "6": False})  # the held one untouched
        text = S.picks_text(doc)
        self.assertTrue(text.startswith('{\n "nevermore_picks": 1,\n'))


class TestGitHub(unittest.TestCase):
    FILE = "https://api.github.com/repos/o/r/contents/nevermore-picks.json"
    REPO = "https://api.github.com/repos/o/r"

    def test_fetch_and_the_404s(self):
        content = base64.b64encode(b'{"a": 1}').decode() + "\n"
        session = FakeSession({self.FILE: [(200, json.dumps({"sha": "abc", "encoding": "base64", "content": content}))]})
        sha, text = run(G.GitHubClient(session, "o/r", "tok").fetch())
        self.assertEqual((sha, text), ("abc", '{"a": 1}'))
        self.assertEqual(session.calls[0][2]["headers"]["Authorization"], "Bearer tok")
        self.assertEqual(session.calls[0][2]["headers"]["X-GitHub-Api-Version"], "2022-11-28")
        none = FakeSession({self.FILE: [(404, "{}")], self.REPO: [(200, "{}")]})
        self.assertIsNone(run(G.GitHubClient(none, "o/r", "tok").fetch()))
        gone = FakeSession({self.FILE: [(404, "{}")], self.REPO: [(404, "{}")]})
        with self.assertRaises(G.GitHubError) as err:
            run(G.GitHubClient(gone, "o/r", "tok").fetch())
        self.assertIn("the repository o/r", str(err.exception))
        refused = FakeSession({self.FILE: [(401, "{}")]})
        with self.assertRaises(G.GitHubError) as err:
            run(G.GitHubClient(refused, "o/r", "tok").fetch())
        self.assertEqual(str(err.exception), "GitHub refused the token")

    def test_put(self):
        session = FakeSession({"PUT " + self.FILE: [(201, json.dumps({"content": {"sha": "new"}}))]})
        sha = run(G.GitHubClient(session, "o/r", "tok").put('{"a": 1}', "old", "Picks"))
        self.assertEqual(sha, "new")
        body = json.loads(session.calls[0][2]["data"])
        self.assertEqual(body["sha"], "old")
        self.assertEqual(base64.b64decode(body["content"]), b'{"a": 1}')
        stale = FakeSession({"PUT " + self.FILE: [(409, "{}")]})
        with self.assertRaises(G.GitHubError) as err:
            run(G.GitHubClient(stale, "o/r", "tok").put("x", "old", "Picks"))
        self.assertIn("changed meanwhile", str(err.exception))


class FakeGitHub:
    def __init__(self, sha, text):
        self.repo, self.path, self.label = "o/r", "nevermore-picks.json", "o/r/nevermore-picks.json"
        self.sha, self.text = sha, text
        self.puts = []

    async def fetch(self):
        return None if self.sha is None else (self.sha, self.text)

    async def put(self, text, sha, message):
        self.puts.append((text, sha, message))
        self.sha, self.text = "sha" + str(len(self.puts)), text
        return self.sha


class TestPicks(unittest.TestCase):
    def test_load_state_save(self):
        gh = FakeGitHub("s0", json.dumps(DOC))
        picks = S.Picks(gh)
        run(picks.load())
        state = picks.state(None)
        self.assertEqual(state["file"]["sha"], "s0")
        self.assertNotIn("p1", json.dumps(state))
        self.assertEqual(state["picks"]["sources"][0]["name"], "Provider")
        self.assertEqual([g["code"] for g in state["guide_files"]][:5], ["UK", "NO", "SE", "DK", "FI"])
        with self.assertRaises(S.GitHubError):  # an older copy than the house holds
            run(picks.save({}, [], "other"))
        new_sha = run(picks.save({"s1": {"groups": {"9": True}}}, ["s1:9"], "s0", ["SE", "UK"], ["FI"]))
        self.assertEqual(new_sha, "sha1")
        self.assertEqual(gh.puts[0][1], "s0")
        self.assertEqual(gh.puts[0][2], S.SAVE_MESSAGE)
        written = json.loads(gh.puts[0][0])
        self.assertEqual(written["selections"]["s1"]["groups"], {"9": True})
        self.assertEqual(written["epg"], ["UK", "SE", "FI"])  # the page's two and the one the channels call for
        self.assertEqual(written["sources"][0]["password"], "p1")
        self.assertEqual(picks.sha, "sha1")
        # a TV saved in between: GitHub's sha moved on
        gh.sha = "tv"
        with self.assertRaises(S.GitHubError) as err:
            run(picks.save({}, [], "sha1"))
        self.assertIn("a TV saved", str(err.exception))

    def test_no_file_yet(self):
        picks = S.Picks(FakeGitHub(None, ""))
        run(picks.load())
        state = picks.state(None)
        self.assertIsNone(state["file"])
        self.assertIsNone(state["picks"])
        self.assertIsNotNone(state["checked"])
        with self.assertRaises(S.GitHubError):
            run(picks.save({}, [], "x"))

    def test_not_a_picks_file(self):
        picks = S.Picks(FakeGitHub("s0", "not json"))
        with self.assertRaises(S.GitHubError):
            run(picks.load())
        picks = S.Picks(FakeGitHub("s0", '{"hello": 1}'))
        with self.assertRaises(S.GitHubError):
            run(picks.load())


class TestLists(unittest.TestCase):
    def test_scrub(self):
        src = {"username": "mark", "password": "p@ss w"}
        text = "GET http://x/player_api.php?username=mark&password=p%40ss+w and /live/mark/p@ss w/1.ts said p@ss w"
        out = L.scrub(text, src)
        self.assertNotIn("p@ss", out)
        self.assertNotIn("p%40ss", out)
        self.assertNotIn("mark", out)

    def test_xtream_list_cached_and_paced(self):
        base = "http://panel.example:8080/player_api.php?username=u1&password=p1&action="
        cats = json.dumps([{"category_id": "1", "category_name": "Sport"}])
        streams = json.dumps([{"num": 1, "name": "F1", "stream_type": "live", "stream_id": 101, "category_id": "1"}])
        session = FakeSession({base + "get_live_categories": [(200, cats)], base + "get_live_streams": [(200, streams)]})
        with tempfile.TemporaryDirectory() as folder:
            async def run_in_executor(fn, *args):
                return fn(*args)

            lists = L.Lists(session, pathlib.Path(folder), run_in_executor)
            src = DOC["sources"][0]
            got = run(lists.get(src))
            self.assertEqual([c["key"] for c in got["channels"]], ["101"])
            self.assertEqual(len(session.calls), 2)
            self.assertEqual(lists.status("s1")["channels"], 1)
            again = run(lists.get(src))  # from memory: no call
            self.assertEqual(len(session.calls), 2)
            self.assertEqual(again["channels"], got["channels"])
            fresh = L.Lists(session, pathlib.Path(folder), run_in_executor)  # from disk: no call
            run(fresh.get(src))
            self.assertEqual(len(session.calls), 2)
            run(fresh.get(src, refresh=True))
            self.assertEqual(len(session.calls), 4)
            refused = FakeSession({base + "get_live_categories": [(401, "")]})
            with self.assertRaises(L.ListError) as err:
                run(L.Lists(refused, pathlib.Path(folder), run_in_executor).get({**src, "id": "other"}))
            self.assertEqual(str(err.exception), "the provider refused the login (HTTP 401)")

    def test_m3u_list(self):
        url = "https://lists.example/free.m3u?key=secret"
        session = FakeSession({url: [(200, "#EXTM3U\n#EXTINF:-1 group-title=\"UK\",BBC One\nhttps://s.example/1.m3u8\n")]})
        with tempfile.TemporaryDirectory() as folder:
            async def run_in_executor(fn, *args):
                return fn(*args)

            got = run(L.Lists(session, pathlib.Path(folder), run_in_executor).get(DOC["sources"][1]))
            self.assertEqual(got["channels"][0]["key"], "uk/bbc-one")
            bad = FakeSession({url: [(200, "<html>")]})
            with self.assertRaises(L.ListError):
                run(L.Lists(bad, pathlib.Path(folder), run_in_executor).get({**DOC["sources"][1], "id": "x"}))


if __name__ == "__main__":
    unittest.main()

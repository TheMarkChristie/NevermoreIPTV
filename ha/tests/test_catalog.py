r"""The catalogue port against the app's own keys: ha/tests/vectors/expected.json is what the Dart code
(lib/core/model.dart, m3u.dart) gave the sample lists beside it, written by build/probe/keyvectors.dart
(`dart run build/probe/keyvectors.dart` from the project root; run it again whenever the Dart rules change).

    python -m unittest Z:\Personal\NevermoreIPTV\ha\tests\test_catalog.py -v
"""
import importlib.util
import json
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
VECTORS = pathlib.Path(__file__).resolve().parent / "vectors"
CATALOG = ROOT / "ha" / "custom_components" / "nevermore_picks" / "catalog.py"


def load_catalog():
    spec = importlib.util.spec_from_file_location("nevermore_picks_catalog", CATALOG)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


C = load_catalog()


def trimmed(cat):
    """The catalogue in the shape expected.json has: no logos."""
    return {
        "groups": cat["groups"],
        "channels": [{"key": c["key"], "name": c["name"], "group": c["group"], "order": c["order"],
                      "number": c.get("number"), "radio": c.get("radio", False), "country": c.get("country")} for c in cat["channels"]],
        "skipped": cat["skipped"],
    }


class TestAgainstDart(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.expected = json.loads((VECTORS / "expected.json").read_text(encoding="utf-8"))

    def test_m3u_keys_are_the_tvs(self):
        text = (VECTORS / "sample.m3u").read_text(encoding="utf-8")
        got = trimmed(C.playlist_catalog(text))
        self.assertEqual(got["groups"], self.expected["m3u"]["groups"])
        self.assertEqual(got["skipped"], self.expected["m3u"]["skipped"])
        self.assertEqual(len(got["channels"]), len(self.expected["m3u"]["channels"]))
        for mine, theirs in zip(got["channels"], self.expected["m3u"]["channels"]):
            self.assertEqual(mine, theirs)

    def test_xtream_keys_are_the_tvs(self):
        data = json.loads((VECTORS / "sample_xtream.json").read_text(encoding="utf-8"))
        got = trimmed(C.catalog_from_xtream(data["categories"], data["streams"]))
        self.assertEqual(got, self.expected["xtream"])

    def test_countries_are_the_tvs(self):
        for key, want in self.expected["countries"].items():
            name, tvg, group = key.split("\t")
            self.assertEqual(C.country_hint(name, tvg or None, group or None), want, key)
        for country, want in self.expected["epg_codes"].items():
            self.assertEqual(C.epg_code_for(country), want, country)
        self.assertIsNone(C.epg_code_for(None))

    def test_hash_tidy_fold(self):
        for text, want in self.expected["hashes"].items():
            self.assertEqual(C.stable_hash(text), want, text)
        for text, want in self.expected["tidy"].items():
            self.assertEqual(C.tidy_name(text), want, text)
        for text, want in self.expected["fold"].items():
            self.assertEqual(C.fold_ascii(text), want, text)


class TestRules(unittest.TestCase):
    def test_playable(self):
        self.assertTrue(C.playable_url("https://a.example/x.m3u8"))
        self.assertFalse(C.playable_url("rtmp://a.example/x"))
        self.assertFalse(C.playable_url("https://m.youtube.com/watch?v=1"))
        self.assertFalse(C.playable_url("https://a.example/x.mpd?token=1"))
        self.assertTrue(C.playable_url("https://a.example/x.m3u8?f=.mpd"))

    def test_not_a_playlist(self):
        with self.assertRaises(ValueError):
            C.playlist_catalog("<html>no</html>")
        self.assertEqual(C.playlist_catalog("\ufeff#EXTM3U\n")["channels"], [])

    def test_normal_address(self):
        self.assertEqual(C.normal_address("provider.example:8080/"), "http://provider.example:8080")
        self.assertEqual(C.normal_address("HTTPS://x.example//"), "HTTPS://x.example")
        self.assertEqual(C.normal_address("  "), "")


if __name__ == "__main__":
    unittest.main()

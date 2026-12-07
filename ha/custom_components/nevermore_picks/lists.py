"""A source's list from its provider, read the TV's way (the app's lib/core/library.dart and xtream.dart): an Xtream
panel's live categories and streams through player_api.php, one call at a time and a second apart, or an M3U playlist
fetched whole; built into a catalogue (catalog.py) and kept on disk under /config/nevermore_picks/lists/ for six
hours, so a page load costs the provider nothing. The login is in the addresses: none is logged, and the words of an
error are scrubbed of it before they reach the page."""
from __future__ import annotations

import asyncio
import json
import re
import time
from pathlib import Path
from urllib.parse import quote, urlencode

from aiohttp import ClientError, ClientSession, ClientTimeout

from .catalog import catalog_from_xtream, normal_address, playlist_catalog

KEEP_FOR = 6 * 3600
MAX_BODY = 64_000_000
USER_AGENT = "Mozilla/5.0"
_TIMEOUT = ClientTimeout(total=120, connect=20)
_SAFE_ID = re.compile(r"[^A-Za-z0-9_-]")


class ListError(Exception):
    """Why the list could not be read, in words for the page (no login in them)."""


def redact_secrets(text: str) -> str:
    """Whatever a text carries that looks like a login, masked by shape."""
    text = re.sub(r"([?&](?:username|password|user|pass)=)[^&\s\"]+", r"\1***", text, flags=re.I)
    return re.sub(r"(/live/)[^/\s]+/[^/\s]+(/)", r"\1***/***\2", text)


def scrub(text: str, source: dict) -> str:
    """The text with the source's login taken out, in every form it travels in."""
    out = redact_secrets(text)
    for secret in {source.get("password", ""), source.get("username", "")}:
        for form in {secret, quote(secret, safe=""), quote(secret, safe="").replace("%20", "+")}:
            if len(form) >= 2:
                out = out.replace(form, "***")
    return out


async def _read_limited(r) -> bytes | None:
    if (r.content_length or 0) > MAX_BODY:
        return None
    parts, size = [], 0
    async for chunk in r.content.iter_chunked(65536):
        size += len(chunk)
        if size > MAX_BODY:
            return None
        parts.append(chunk)
    return b"".join(parts)


class Lists:
    """The catalogues, kept in memory and on disk."""

    def __init__(self, session: ClientSession, folder: Path, run_in_executor) -> None:
        self.session = session
        self.folder = folder
        self.run = run_in_executor  # hass.async_add_executor_job: the disk is not touched on the event loop
        self.held: dict[str, dict] = {}
        self.lock = asyncio.Lock()
        self.last_call = 0.0

    def _file(self, source_id: str) -> Path:
        return self.folder / f"{_SAFE_ID.sub('_', source_id)}.json"

    def status(self, source_id: str) -> dict | None:
        """What the page is told about a list it has not asked for yet: its size and age, or nothing."""
        kept = self.held.get(source_id)
        if not kept:
            return None
        return {"read": kept["read"], "groups": len(kept["catalog"]["groups"]), "channels": len(kept["catalog"]["channels"])}

    async def catalog(self, source_id: str) -> dict | None:
        """The catalogue on hand (memory, else disk), without a fetch; None when the list was never read."""
        kept = self.held.get(source_id)
        if kept is None:
            kept = await self.run(self._load, source_id)
            if kept:
                self.held[source_id] = kept
        return kept["catalog"] if kept else None

    async def get(self, source: dict, refresh: bool = False) -> dict:
        """The source's catalogue with the time it was read: {"read", "groups", "channels", "skipped"}."""
        sid = str(source.get("id", ""))
        kept = self.held.get(sid)
        if kept is None:
            kept = await self.run(self._load, sid)
            if kept:
                self.held[sid] = kept
        if kept and not refresh and time.time() - kept["read"] < KEEP_FOR:
            return {"read": kept["read"], **kept["catalog"]}
        async with self.lock:  # one provider at a time, as the TV asks them
            catalog = await self._fetch(source)
        kept = {"read": time.time(), "catalog": catalog}
        self.held[sid] = kept
        await self.run(self._save, sid, kept)
        return {"read": kept["read"], **catalog}

    def forget(self, source_id: str) -> None:
        self.held.pop(source_id, None)
        try:
            self._file(source_id).unlink()
        except OSError:
            pass

    def _load(self, sid: str) -> dict | None:
        try:
            data = json.loads(self._file(sid).read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return None
        if not isinstance(data, dict) or not isinstance(data.get("catalog"), dict):
            return None
        return data

    def _save(self, sid: str, kept: dict) -> None:
        self.folder.mkdir(parents=True, exist_ok=True)
        tmp = self._file(sid).with_suffix(".tmp")
        tmp.write_text(json.dumps(kept, ensure_ascii=False), encoding="utf-8")
        tmp.replace(self._file(sid))

    async def _fetch(self, source: dict) -> dict:
        try:
            if source.get("kind") == "xtream":
                return await self._xtream(source)
            return await self._m3u(source)
        except ListError:
            raise
        except (ClientError, asyncio.TimeoutError) as err:
            raise ListError(scrub(f"the provider could not be reached: {type(err).__name__}: {err}", source)) from err
        except ValueError as err:
            raise ListError(scrub(str(err), source)) from err

    async def _get(self, url: str) -> tuple[int, bytes]:
        # one call at a time, a second apart (the lock holds the first; the pace holds the second)
        wait = self.last_call + 1.0 - time.monotonic()
        if wait > 0:
            await asyncio.sleep(wait)
        try:
            async with self.session.get(url, headers={"User-Agent": USER_AGENT}, timeout=_TIMEOUT) as r:
                body = await _read_limited(r)
                if body is None:
                    raise ListError("the provider's answer is too big to read")
                return r.status, body
        finally:
            self.last_call = time.monotonic()

    async def _xtream(self, source: dict) -> dict:
        base = normal_address(str(source.get("url", "")))
        login = {"username": source.get("username", ""), "password": source.get("password", "")}

        async def call(action: str):
            status, body = await self._get(f"{base}/player_api.php?{urlencode({**login, 'action': action})}")
            if status in (401, 403):
                raise ListError(f"the provider refused the login (HTTP {status})")
            if status >= 400:
                raise ListError(f"the provider answered HTTP {status}")
            try:
                data = json.loads(body.decode("utf-8", "replace"))
            except ValueError as err:
                raise ListError("the provider did not answer with a list") from err
            return data if isinstance(data, list) else []

        categories = await call("get_live_categories")
        streams = await call("get_live_streams")
        return catalog_from_xtream(categories, streams)

    async def _m3u(self, source: dict) -> dict:
        status, body = await self._get(str(source.get("url", "")))
        if status >= 400:
            raise ListError(f"the playlist address answered HTTP {status}")
        return playlist_catalog(body.decode("utf-8", "replace"))

"""IPTV picks, a page on the house's Home Assistant for the household's channel picks (Mark, 6 Dec 2026: "can i get a
web based config page where i can also manage the channels and save and load to github", "host the web file in
Scotland web server"). The picks file of the IPTV app (the TVs' Settings > GitHub) lives in a private GitHub
repository; this page reads it from there, shows every source's full channel list as the TV would (the house fetches
the lists from the providers), lets the groups and channels be ticked, renamed and ordered, and writes the file back
as a commit. A TV whose own picks are unchanged then takes the new file by itself at its next start; otherwise its
Load from GitHub does.

    /iptv-picks                       the page (a custom panel: an admin's login, no sidebar entry)
    /nevermore-picks/picks.js         the page's script (nothing private in it)
    websocket nevermore_picks/get, /list, /save, /load      what the page asks (an admin only)

The repository, the token and the file's path are this entry's (the config flow asks for them and checks the token
sees the repository); they never leave the house. Built from Z:\\Personal\\NevermoreIPTV\\ha (public repository: this
code holds nothing of the household's).

**New code without a restart** (as CMHjem TV's integration): reloading the entry reads every module below again from
disk and puts it to work. This file, manifest.json and config_flow.py are the parts Home Assistant itself holds, so
a change to one of them still needs a restart.
"""
from __future__ import annotations

import importlib
import logging
import sys

from homeassistant.config_entries import ConfigEntry
from homeassistant.core import HomeAssistant

from . import server

_LOGGER = logging.getLogger(__name__)

DOMAIN = "nevermore_picks"
# read again on a reload, in this order (a module after the ones it takes from)
MODULES = ("catalog", "github", "lists", "server")


def _read_again() -> None:
    importlib.invalidate_caches()
    for name in MODULES:
        mod = sys.modules.get(f"{__name__}.{name}")
        if mod is not None:
            importlib.reload(mod)


async def async_setup_entry(hass: HomeAssistant, entry: ConfigEntry) -> bool:
    data = hass.data.setdefault(DOMAIN, {})
    data["setup"] = {"repo": entry.data.get("repo", ""), "token": entry.data.get("token", ""),
                     "path": entry.data.get("path") or "nevermore-picks.json"}
    if entry.title != "IPTV picks":
        hass.config_entries.async_update_entry(entry, title="IPTV picks")
    if data.get("started"):  # a reload of the entry: the code as it is on the disk now
        await hass.async_add_executor_job(_read_again)
    await server.async_register(hass)  # (server is the module itself: a reload changes it in place)
    data["started"] = True
    _LOGGER.info("IPTV picks at /iptv-picks")
    return True


async def async_unload_entry(hass: HomeAssistant, entry: ConfigEntry) -> bool:
    # the routes and commands stay registered (aiohttp cannot take them away); without a setup they answer that
    # the integration is off, until the entry is back
    hass.data.get(DOMAIN, {})["setup"] = None
    return True

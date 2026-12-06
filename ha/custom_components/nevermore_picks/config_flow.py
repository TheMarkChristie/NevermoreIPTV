"""Set up IPTV picks: one entry, holding the picks repository ("owner/name"), a fine-grained token for it (that one
repository, Contents: read and write) and the file's path. The token is checked against the repository before it is
kept, and never shown."""
from __future__ import annotations

from typing import Any

import voluptuous as vol
from aiohttp import ClientError, ClientTimeout

from homeassistant import config_entries
from homeassistant.helpers.aiohttp_client import async_get_clientsession

from .github import API, REPO_SHAPE, headers_for
from .server import DOMAIN

DEFAULT_PATH = "nevermore-picks.json"


async def _sees_repo(hass, repo: str, token: str) -> str | None:
    """None when the token sees the repository; else the error key for the form."""
    try:
        async with async_get_clientsession(hass).get(
            f"{API}/repos/{repo}", headers=headers_for(token), timeout=ClientTimeout(total=20)
        ) as r:
            if r.status == 200:
                return None
            return "refused" if r.status == 401 else "not_seen"
    except (ClientError, TimeoutError):
        return "unreachable"


class NevermorePicksConfigFlow(config_entries.ConfigFlow, domain=DOMAIN):
    VERSION = 1

    async def async_step_user(self, user_input: dict[str, Any] | None = None):
        await self.async_set_unique_id(DOMAIN)
        self._abort_if_unique_id_configured()
        errors: dict[str, str] = {}
        if user_input is not None:
            repo = str(user_input.get("repo", "")).strip()
            token = str(user_input.get("token", "")).strip()
            path = str(user_input.get("path") or DEFAULT_PATH).strip().lstrip("/") or DEFAULT_PATH
            if not REPO_SHAPE.match(repo):
                errors["repo"] = "invalid_repo"
            elif not token:
                errors["token"] = "refused"
            else:
                problem = await _sees_repo(self.hass, repo, token)
                if problem is None:
                    return self.async_create_entry(title="IPTV picks", data={"repo": repo, "token": token, "path": path})
                errors["base"] = problem
        schema = vol.Schema({
            vol.Required("repo", default=(user_input or {}).get("repo", "")): str,
            vol.Required("token"): str,
            vol.Optional("path", default=(user_input or {}).get("path", DEFAULT_PATH)): str,
        })
        return self.async_show_form(step_id="user", data_schema=schema, errors=errors)

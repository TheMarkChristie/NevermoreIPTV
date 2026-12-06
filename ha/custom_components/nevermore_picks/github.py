"""GitHub's contents API for the one picks file: the TV's lib/core/github_sync.dart, the same calls and the same words
for what went wrong. One file, each save a commit; a save names the sha it writes over, so two writers cannot lose
each other's work."""
from __future__ import annotations

import base64
import json
import re

from aiohttp import ClientError, ClientSession, ClientTimeout

API = "https://api.github.com"
REPO_SHAPE = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?/[A-Za-z0-9._-]+$")
_TIMEOUT = ClientTimeout(total=30)


class GitHubError(Exception):
    """Why GitHub did not do it, in words for the page."""


def headers_for(token: str) -> dict[str, str]:
    return {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "NevermoreIPTV-picks",
    }


def _why(status: int, what: str) -> str:
    if status == 401:
        return "GitHub refused the token"
    if status == 403:
        return f"the token may not do that to {what} (it needs Contents: read and write on that repository)"
    if status == 404:
        return f"{what} is not there, or the token cannot see it"
    if status == 409:
        return f"{what} changed meanwhile: try again"
    if status == 422:
        return "GitHub refused the save: the file changed since it was read, load first"
    return f"GitHub answered HTTP {status} for {what}"


def _json(body: str) -> dict:
    try:
        j = json.loads(body)
        if isinstance(j, dict):
            return j
    except ValueError:
        pass
    raise GitHubError("GitHub answered with something other than JSON")


class GitHubClient:
    def __init__(self, session: ClientSession, repo: str, token: str, path: str = "nevermore-picks.json") -> None:
        self.session = session
        self.repo = repo
        self.token = token
        self.path = path.strip().lstrip("/") or "nevermore-picks.json"

    @property
    def label(self) -> str:
        return f"{self.repo}/{self.path}"

    @property
    def _file_url(self) -> str:
        return f"{API}/repos/{self.repo}/contents/{self.path}"

    async def _get(self, url: str):
        try:
            async with self.session.get(url, headers=headers_for(self.token), timeout=_TIMEOUT) as r:
                return r.status, await r.text()
        except (ClientError, TimeoutError) as err:
            raise GitHubError(f"GitHub could not be reached: {type(err).__name__}") from err

    async def fetch(self) -> tuple[str, str] | None:
        """(sha, text) of the file, or None when the repository has none yet."""
        status, body = await self._get(self._file_url)
        if status == 404:
            # no such file, or no way into the repository: GitHub says 404 for both, so the repository itself is asked
            repo_status, _ = await self._get(f"{API}/repos/{self.repo}")
            if repo_status == 200:
                return None
            raise GitHubError(_why(repo_status, f"the repository {self.repo}"))
        if status != 200:
            raise GitHubError(_why(status, self.label))
        j = _json(body)
        sha, content = j.get("sha"), j.get("content")
        if not isinstance(sha, str) or not isinstance(content, str) or j.get("encoding") != "base64":
            raise GitHubError(f"{self.label} is not a file GitHub hands over whole")
        return sha, base64.b64decode(re.sub(r"\s", "", content)).decode("utf-8")

    async def put(self, text: str, sha: str | None, message: str) -> str:
        """Writes [text] as the file - a new one, or over the one whose [sha] fetch gave - and returns the new sha."""
        body = {"message": message, "content": base64.b64encode(text.encode("utf-8")).decode("ascii")}
        if sha:
            body["sha"] = sha
        try:
            async with self.session.put(
                self._file_url, headers={**headers_for(self.token), "Content-Type": "application/json"},
                data=json.dumps(body), timeout=_TIMEOUT,
            ) as r:
                status, answer = r.status, await r.text()
        except (ClientError, TimeoutError) as err:
            raise GitHubError(f"GitHub could not be reached: {type(err).__name__}") from err
        if status not in (200, 201):
            raise GitHubError(_why(status, self.label))
        content = _json(answer).get("content")
        new_sha = content.get("sha") if isinstance(content, dict) else None
        if not isinstance(new_sha, str):
            raise GitHubError("GitHub did not say what it saved")
        return new_sha

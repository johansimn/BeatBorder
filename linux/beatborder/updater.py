"""GitHub updates for BeatBorder for Linux, the Mac's Updater (Sources/Updater.swift).

Like the Mac, BeatBorder asks GitHub for the latest release, compares its tag with this build's
version, and offers it with the release notes: "Install Update", "Later" or "View Release".
Automatic checks run 4 s after launch, at most once per 24 hours, and stay silent when there is
no update or the network fails; a manual check always shows its result. The time of the last
successful check is only written after GitHub answered.

The Mac replaces BeatBorder.app with the release's zip. The Linux app runs from its source
folder (``install.sh`` / ``run.sh``), so the closest equivalent of installing is a fast-forward of
that git checkout (``git pull --ff-only``) followed by a relaunch. A folder that isn't a clean git
checkout can't update itself; BeatBorder then says so and offers the release page.

No Qt imports here: the logic is covered by tests and the Qt front end shows the alerts.
"""

from __future__ import annotations

import json
import subprocess
import time
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, List, Optional, Tuple

from . import __version__
from .applog import log, log_dir

OWNER = "johansimn"
REPO = "BeatBorder"
REPO_URL = "https://github.com/%s/%s" % (OWNER, REPO)
LATEST_URL = "https://api.github.com/repos/%s/%s/releases/latest" % (OWNER, REPO)
RELEASES_PAGE = REPO_URL + "/releases/latest"
CHECK_INTERVAL_SECONDS = 24 * 3600
AUTO_CHECK_DELAY_SECONDS = 4.0
NOTES_LIMIT = 3500

# Alert texts, as the Mac shows them.
UP_TO_DATE_TITLE = "BeatBorder is up to date"
CHECK_FAILED_TITLE = "Couldn't check for updates"
INSTALL_BUTTON = "Install Update"
LATER_BUTTON = "Later"
VIEW_BUTTON = "View Release"

# (status, parsed JSON or None); raises OSError/URLError when there's no answer at all.
Fetcher = Callable[[str], Tuple[int, Any]]
GitRunner = Callable[[List[str], Path], Tuple[int, str, str]]


class UpdateError(Exception):
    """A failed check, with the Mac's user-facing message."""


@dataclass
class Release:
    tag: str
    name: str = ""
    notes: str = ""
    url: str = RELEASES_PAGE
    assets: List[str] = field(default_factory=list)

    @property
    def version(self) -> str:
        return display_version(self.tag)


def current_version() -> str:
    return __version__


# --------------------------------------------------------------------------------- versions


def display_version(tag: str) -> str:
    trimmed = (tag or "").strip()
    return trimmed[1:] if trimmed[:1] in ("v", "V") else trimmed


def _components(version: str) -> List[int]:
    core = display_version(version).split("-", 1)[0]
    out = []
    for part in core.split("."):
        try:
            out.append(int(part))
        except ValueError:
            out.append(0)
    return out


def is_newer(remote: str, local: str) -> bool:
    """Updater.isNewer: True when ``remote`` is a newer version than ``local``."""
    r, l = _components(remote), _components(local)
    for i in range(max(len(r), len(l))):
        a = r[i] if i < len(r) else 0
        b = l[i] if i < len(l) else 0
        if a != b:
            return a > b
    return False


# ------------------------------------------------------------------------------ the 24 h stamp


def last_check_path() -> Path:
    return log_dir() / "update-check.txt"


def last_check(path: Optional[Path] = None) -> float:
    try:
        return float((path or last_check_path()).read_text(encoding="utf-8").strip())
    except Exception:
        return 0.0


def is_due_for_auto_check(now: Optional[float] = None, path: Optional[Path] = None) -> bool:
    last = last_check(path)
    return last <= 0 or (time.time() if now is None else now) - last >= CHECK_INTERVAL_SECONDS


def mark_checked(now: Optional[float] = None, path: Optional[Path] = None) -> None:
    target = path or last_check_path()
    try:
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(repr(float(time.time() if now is None else now)), encoding="utf-8")
    except Exception:
        pass


# ----------------------------------------------------------------------------------- checking


def fetch_url(url: str, timeout: float = 20.0) -> Tuple[int, Any]:
    request = urllib.request.Request(url, headers={
        "User-Agent": "BeatBorder/%s" % current_version(),
        "Accept": "application/vnd.github+json",
    })
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            raw = response.read()
            status = response.status
    except urllib.error.HTTPError as exc:
        return exc.code, None
    try:
        return status, json.loads(raw.decode("utf-8"))
    except Exception:
        return status, None


def fetch_latest(fetch: Optional[Fetcher] = None) -> Release:
    """GET releases/latest, with the Mac's messages for GitHub's answers."""
    try:
        status, data = (fetch or fetch_url)(LATEST_URL)
    except UpdateError:
        raise
    except Exception as exc:
        reason = getattr(exc, "reason", None) or exc
        raise UpdateError(str(reason) or "The network connection was lost.")
    if status == 404:
        raise UpdateError("No BeatBorder release was found on GitHub.")
    if status in (403, 429):
        raise UpdateError("GitHub's request limit was reached. Try again later.")
    if status != 200:
        raise UpdateError("GitHub returned HTTP %d." % status)
    if (not isinstance(data, dict) or not isinstance(data.get("tag_name"), str)
            or not isinstance(data.get("html_url"), str) or not isinstance(data.get("assets"), list)):
        raise UpdateError("The release information from GitHub could not be read.")
    assets = [str(a.get("name") or "") for a in data["assets"] if isinstance(a, dict)]
    body = data.get("body")
    return Release(tag=data["tag_name"], name=str(data.get("name") or ""),
                   notes=body if isinstance(body, str) else "", url=data["html_url"], assets=assets)


@dataclass
class CheckResult:
    release: Optional[Release]     # newer release, or None when up to date
    local: str


def check(fetch: Optional[Fetcher] = None, *, current: Optional[str] = None,
          stamp: Optional[Path] = None, now: Optional[float] = None) -> CheckResult:
    """One check. Raises UpdateError; the 24 h stamp is written only after GitHub answered."""
    local = current or current_version()
    release = fetch_latest(fetch)
    mark_checked(now, stamp)
    return CheckResult(release if is_newer(release.tag, local) else None, local)


def prompt_texts(release: Release, local: str) -> Tuple[str, str]:
    """Title and text of the "update available" alert."""
    notes = (release.notes or "").strip()
    clipped = notes[:NOTES_LIMIT] + "\u2026" if len(notes) > NOTES_LIMIT else notes
    text = "You have %s." % local + ("\n\n" + clipped if clipped else "")
    return "BeatBorder %s is available" % release.version, text


def up_to_date_text(local: str) -> str:
    return "You have the latest version (%s)." % local


# --------------------------------------------------------------------------------- installing


def _default_run_git(args: List[str], repo: Path) -> Tuple[int, str, str]:
    try:
        proc = subprocess.run(["git", "-C", str(repo)] + list(args),
                              capture_output=True, text=True, timeout=120)
        return proc.returncode, proc.stdout or "", proc.stderr or ""
    except Exception as exc:
        return 1, "", str(exc)


def find_repo_dir(start: Optional[Path] = None) -> Optional[Path]:
    """The git checkout that contains the Linux app, if it runs from one."""
    path = (start or Path(__file__).resolve()).resolve()
    if path.is_file():
        path = path.parent
    for candidate in (path, *path.parents):
        try:
            if (candidate / ".git").exists():
                return candidate
        except OSError:
            continue
    return None


def install(release: Release, repo_dir: Optional[Path] = None,
            runner: Optional[GitRunner] = None) -> Tuple[bool, str]:
    """Bring the checkout up to the release. Returns (ok, reason when it can't)."""
    run = runner or _default_run_git
    repo = repo_dir if repo_dir is not None else find_repo_dir()
    if repo is None:
        return False, "BeatBorder isn't running from a git checkout, so it can't replace itself."
    code, status, _ = run(["status", "--porcelain", "--untracked-files=no"], repo)
    if code != 0:
        return False, "BeatBorder couldn't read its git checkout in %s." % repo
    if status.strip():
        return False, "The BeatBorder folder (%s) has local changes, so it can't replace itself." % repo
    code, out, err = run(["pull", "--ff-only", "--tags"], repo)
    if code != 0:
        detail = (err or out).strip().splitlines()
        return False, "Couldn't update the BeatBorder folder." + ((" " + detail[-1]) if detail else "")
    log("Updated the checkout to %s" % release.tag)
    return True, ""


def cannot_install_texts(release: Release, reason: str) -> Tuple[str, str]:
    """The Mac's "can't replace itself" alert, for a folder that can't be updated in place."""
    return ("BeatBorder %s is ready" % release.version,
            reason + " Download the new version from its release page to finish.")


def log_auto_check_error(exc: BaseException) -> None:
    log("Update check failed: %s" % exc)

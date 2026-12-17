"""GitHub auto-updater for BeatBorder for Linux.

The Linux app runs from a source checkout (``run.sh`` -> ``python -m beatborder``). The updater
checks GitHub for new commits on ``main`` and compares them with the local git HEAD. If the
checkout is clean, installing runs ``git pull --ff-only`` and asks the user to restart. When the
app is not running from a git checkout, it checks the latest GitHub release and opens the release
page instead of replacing files.

No Qt imports here: the pure logic is covered by tests and the Qt front end wraps it in dialogs.
"""

from __future__ import annotations

import json
import subprocess
import time
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

from . import __version__
from .applog import log, log_dir

OWNER = "johansimn"
REPO = "BeatBorder"
REPO_URL = "https://github.com/%s/%s" % (OWNER, REPO)
RELEASES_URL = "https://api.github.com/repos/%s/%s/releases?per_page=30" % (OWNER, REPO)
MAIN_COMMIT_URL = "https://api.github.com/repos/%s/%s/commits/main" % (OWNER, REPO)
RELEASES_PAGE = REPO_URL + "/releases/latest"
CHECK_INTERVAL_SECONDS = 24 * 3600
USER_AGENT = "BeatBorder-Linux-Updater"

JsonFetcher = Callable[[str], Any]
GitRunner = Callable[[List[str], Path], Tuple[int, str, str]]


@dataclass
class UpdateInfo:
    available: bool = False
    kind: str = ""                 # "git" or "release"
    version: str = ""
    tag: str = ""
    notes: str = ""
    url: str = RELEASES_PAGE
    can_install: bool = False
    message: str = ""
    remote_sha: str = ""
    local_sha: str = ""
    asset_url: str = ""


def current_version() -> str:
    return __version__


def parse_version(tag: str) -> Tuple[int, int, int]:
    text = (tag or "").strip()
    if text[:1].lower() == "v":
        text = text[1:]
    for sep in ("-", "+", " "):
        if sep in text:
            text = text.split(sep, 1)[0]
    parts = text.split(".")
    numbers = []
    for part in parts[:3]:
        digits = "".join(ch for ch in part if ch.isdigit())
        numbers.append(int(digits) if digits else 0)
    while len(numbers) < 3:
        numbers.append(0)
    return numbers[0], numbers[1], numbers[2]


def last_check_path() -> Path:
    return log_dir() / "update-check.txt"


def is_due_for_auto_check(now: Optional[float] = None, path: Optional[Path] = None) -> bool:
    target = path or last_check_path()
    try:
        if not target.exists():
            return True
        stamp = float(target.read_text(encoding="utf-8").strip())
        return (time.time() if now is None else now) - stamp >= CHECK_INTERVAL_SECONDS
    except Exception:
        return True


def mark_checked(now: Optional[float] = None, path: Optional[Path] = None) -> None:
    target = path or last_check_path()
    try:
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(str(int(time.time() if now is None else now)), encoding="utf-8")
    except Exception:
        pass


def _default_run_git(args: List[str], repo: Path) -> Tuple[int, str, str]:
    try:
        proc = subprocess.run(["git", "-C", str(repo)] + list(args),
                              capture_output=True, text=True, timeout=30)
        return proc.returncode, proc.stdout or "", proc.stderr or ""
    except Exception as exc:
        return 1, "", str(exc)


def _run_git(runner: Optional[GitRunner], repo: Path, args: List[str]) -> Tuple[int, str, str]:
    if runner is not None:
        try:
            return runner(args, repo)
        except Exception as exc:
            return 1, "", str(exc)
    return _default_run_git(args, repo)


def find_repo_dir(start: Optional[Path] = None) -> Optional[Path]:
    """Walk up from this module to find the git checkout that contains the Linux app."""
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


def is_checkout(repo_dir: Path) -> bool:
    return bool(repo_dir and (repo_dir / ".git").exists())


def fetch_json_url(url: str, timeout: float = 15.0) -> Any:
    request = urllib.request.Request(url, headers={
        "User-Agent": USER_AGENT,
        "Accept": "application/vnd.github+json",
    })
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return json.loads(response.read().decode("utf-8"))


def _release_notes(text: Any, fallback: str = "A new version of BeatBorder is ready.") -> str:
    if not isinstance(text, str) or not text.strip():
        return fallback
    return text.strip()


def _check_git(repo_dir: Path, fetch: JsonFetcher, runner: Optional[GitRunner]) -> Optional[UpdateInfo]:
    code, head, _err = _run_git(runner, repo_dir, ["rev-parse", "HEAD"])
    local_sha = head.strip() if code == 0 else ""
    data = fetch(MAIN_COMMIT_URL)
    if not isinstance(data, dict):
        return None
    remote_sha = str(data.get("sha") or "").strip()
    if not remote_sha:
        return None
    if local_sha and local_sha == remote_sha:
        return None
    message = ""
    commit = data.get("commit")
    if isinstance(commit, dict):
        message = str(commit.get("message") or "").splitlines()[0].strip() if commit.get("message") else ""
    notes = message or "New changes are available on GitHub main."
    return UpdateInfo(
        available=True,
        kind="git",
        version=current_version(),
        notes=notes,
        url=str(data.get("html_url") or REPO_URL),
        can_install=True,
        message="New BeatBorder changes are available on GitHub main.",
        remote_sha=remote_sha,
        local_sha=local_sha,
    )


def _check_release(fetch: JsonFetcher, current: str) -> Optional[UpdateInfo]:
    data = fetch(RELEASES_URL)
    releases = data if isinstance(data, list) else ([data] if isinstance(data, dict) else [])
    current_ver = parse_version(current)
    best: Optional[Dict[str, Any]] = None
    best_ver = current_ver
    for rel in releases:
        if not isinstance(rel, dict) or rel.get("draft"):
            continue
        tag = str(rel.get("tag_name") or "")
        version = parse_version(tag)
        if version <= best_ver:
            continue
        best = rel
        best_ver = version
    if best is None:
        return None
    tag = str(best.get("tag_name") or "")
    version = ".".join(str(x) for x in best_ver)
    asset_url = ""
    assets = best.get("assets")
    if isinstance(assets, list):
        for asset in assets:
            if not isinstance(asset, dict):
                continue
            name = str(asset.get("name") or "").lower()
            if "linux" in name and (name.endswith(".zip") or name.endswith(".tar.gz") or name.endswith(".tgz")):
                asset_url = str(asset.get("browser_download_url") or "")
                break
    return UpdateInfo(
        available=True,
        kind="release",
        version=version,
        tag=tag,
        notes=_release_notes(best.get("body")),
        url=str(best.get("html_url") or RELEASES_PAGE),
        can_install=False,
        message="BeatBorder %s is available." % (version or tag),
        asset_url=asset_url,
    )


def check_for_update(store: Any = None, *, repo_dir: Optional[Path] = None,
                     fetch_json: Optional[JsonFetcher] = None,
                     run_git: Optional[GitRunner] = None,
                     current: Optional[str] = None) -> UpdateInfo:
    """Check GitHub for an update.

    In a git checkout, compares the local HEAD with GitHub's ``main`` commit and offers a
    ``git pull --ff-only`` install. Otherwise checks the latest GitHub release and returns a
    release-page link. Network errors propagate so manual checks can show them; auto-checks log
    them silently in the Qt layer. Successful checks stamp the 24-hour timer.
    """
    fetch = fetch_json or fetch_json_url
    version = current or current_version()
    repo = repo_dir if repo_dir is not None else find_repo_dir()
    if repo is not None and is_checkout(repo):
        git_update = _check_git(repo, fetch, run_git)
        if git_update is not None and git_update.available:
            mark_checked()
            return git_update
    release_update = _check_release(fetch, version)
    mark_checked()
    if release_update is not None and release_update.available:
        return release_update
    return UpdateInfo(available=False, message="BeatBorder %s is up to date." % version)


def install_git_update(repo_dir: Optional[Path] = None,
                       runner: Optional[GitRunner] = None) -> Tuple[bool, str]:
    """Pull the latest main into a clean git checkout. Returns (ok, user-facing message)."""
    repo = repo_dir if repo_dir is not None else find_repo_dir()
    if repo is None or not is_checkout(repo):
        return (False, "BeatBorder is not running from a git checkout. "
                       "Download the latest version from GitHub:\n%s" % RELEASES_PAGE)
    code, status, _err = _run_git(runner, repo, ["status", "--porcelain"])
    if code != 0:
        return (False, "Couldn't inspect the BeatBorder checkout. Run \"git status\" in %s." % repo)
    if status.strip():
        return (False, "BeatBorder has local changes. Commit or stash them before updating.")
    code, out, err = _run_git(runner, repo, ["pull", "--ff-only"])
    if code == 0:
        return (True, "Updated BeatBorder from GitHub.\n\nRestart BeatBorder to use the new version.")
    detail = (err or out).strip()
    return (False, "Couldn't update automatically.%s" % (("\n\n" + detail) if detail else ""))


def log_auto_check_error(exc: BaseException) -> None:
    log("Automatic update check failed: %s" % exc)

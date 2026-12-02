#!/usr/bin/env python3
"""OmaStage workspace snapshot manager for Hyprland / Omarchy 4.6+.

Captures the active Hyprland workspace (windows, terminal child-process CWDs,
launch commands, and optional grim thumbnail) into structured JSON snapshots
under ~/.local/state/omarchy/omastage/<slug>/.

Pure Python 3 standard library — zero external Python dependencies.
"""

from __future__ import annotations

import argparse
from collections import Counter, deque
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
from typing import Any, Callable
import unicodedata

TERMINAL_CLASSES = {
    "ghostty",
    "kitty",
    "alacritty",
    "foot",
    "wezterm",
    "st",
    "urxvt",
    "konsole",
    "gnome-terminal",
    "xterm",
    "rio",
}

EDITOR_CLASSES = {
    "code",
    "code-oss",
    "vscodium",
    "cursor",
    "zed",
    "windsurf",
}

SHELL_AND_TUI_NAMES = {
    "zsh",
    "bash",
    "fish",
    "nu",
    "sh",
    "dash",
    "ash",
    "ksh",
    "tcsh",
    "tmux",
    "zellij",
    "nvim",
    "vim",
    "vi",
    "hx",
    "helix",
    "kak",
    "emacs",
    "lazygit",
    "yazi",
    "lf",
    "ranger",
    "btop",
    "htop",
    "claude",
    "codex",
    "opencode",
    "python",
    "python3",
    "node",
    "bun",
    "cargo",
    "go",
    "make",
    "just",
}

CLASS_ALIASES = {
    "com.mitchellh.ghostty": "ghostty",
    "ghostty": "ghostty",
    "org.wezfurlong.wezterm": "wezterm",
    "wezterm": "wezterm",
    "alacritty": "alacritty",
    "kitty": "kitty",
    "foot": "foot",
    "footclient": "foot",
    "code": "code",
    "code-url-handler": "code",
    "code-oss": "code",
    "vscodium": "vscodium",
    "codium": "vscodium",
    "cursor": "cursor",
    "dev.zed.zed": "zed",
    "zed": "zed",
    "zen": "zen",
    "zen-alpha": "zen",
    "zen-beta": "zen",
    "zen-browser": "zen",
    "app.zen_browser.zen": "zen",
    "firefox": "firefox",
    "firefox-developer-edition": "firefox",
    "firefox-esr": "firefox",
    "org.mozilla.firefox": "firefox",
    "chromium": "chromium",
    "chromium-browser": "chromium",
    "google-chrome": "google-chrome",
    "google-chrome-stable": "google-chrome",
    "brave-browser": "brave",
    "brave": "brave",
    "spotify": "spotify",
    "slack": "slack",
    "discord": "discord",
    "vesktop": "discord",
    "obsidian": "obsidian",
    "org.gnome.nautilus": "nautilus",
    "thunar": "thunar",
    "dolphin": "dolphin",
    "figma-linux": "figma",
    "com.obsproject.studio": "obs",
    "org.telegram.desktop": "telegram",
    "signal": "signal",
}

KNOWN_LAUNCH_BINARIES = {
    "zen": ["zen-browser"],
    "firefox": ["firefox"],
    "chromium": ["chromium"],
    "google-chrome": ["google-chrome-stable"],
    "brave": ["brave"],
    "spotify": ["spotify"],
    "slack": ["slack"],
    "discord": ["discord"],
    "obsidian": ["obsidian"],
    "nautilus": ["nautilus"],
    "thunar": ["thunar"],
    "dolphin": ["dolphin"],
    "obs": ["obs"],
    "telegram": ["telegram-desktop"],
    "signal": ["signal-desktop"],
    "vscodium": ["codium"],
    "zed": ["zeditor"],
}

SLUG_PATTERN = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")


def get_default_state_dir() -> Path:
    xdg = os.environ.get("XDG_STATE_HOME", "").strip()
    base = Path(xdg) if xdg else Path.home() / ".local" / "state"
    return base / "omarchy" / "omastage"


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def slugify(name: str) -> str:
    """Convert an arbitrary display name into a safe filesystem slug."""
    normalized = unicodedata.normalize("NFKD", str(name or ""))
    ascii_text = normalized.encode("ascii", "ignore").decode("ascii").lower()
    slug = re.sub(r"[^a-z0-9]+", "-", ascii_text).strip("-")
    slug = re.sub(r"-{2,}", "-", slug)
    if len(slug) > 64:
        slug = slug[:64].rstrip("-")
    return slug or "stage"


def validate_slug(slug: str) -> str:
    """Validate that a slug cannot escape the OmaStage state directory."""
    candidate = str(slug or "").strip()
    if not candidate or "/" in candidate or "\\" in candidate or ".." in candidate:
        raise ValueError(f"Invalid stage slug: {slug!r}")
    if not SLUG_PATTERN.match(candidate):
        raise ValueError(f"Invalid stage slug: {slug!r}")
    return candidate


def normalize_app_class(window_class: str, initial_class: str = "", title: str = "") -> str:
    """Normalize a Hyprland client class into a canonical app identifier."""
    for raw in (window_class, initial_class):
        cleaned = str(raw or "").strip().lower()
        if not cleaned:
            continue
        if cleaned in CLASS_ALIASES:
            return CLASS_ALIASES[cleaned]
        # Strip reverse-DNS prefixes like org.foo.Bar -> bar
        if "." in cleaned:
            tail = cleaned.rsplit(".", 1)[-1]
            if tail in CLASS_ALIASES:
                return CLASS_ALIASES[tail]
            return re.sub(r"[^a-z0-9_-]+", "-", tail).strip("-") or cleaned
        return re.sub(r"[^a-z0-9_-]+", "-", cleaned).strip("-") or cleaned

    fallback = str(title or "").strip().lower()
    if fallback:
        return slugify(fallback)[:24]
    return "app"


def filter_workspace_clients(
    clients: list[dict[str, Any]],
    workspace_id: int | None,
    include_all: bool = False,
) -> list[dict[str, Any]]:
    """Filter Hyprland clients to mapped, visible windows for the target scope."""
    selected: list[dict[str, Any]] = []
    for client in clients or []:
        if not isinstance(client, dict):
            continue
        if client.get("mapped") is False or client.get("hidden") is True:
            continue
        wclass = str(client.get("class") or client.get("initialClass") or "").strip()
        if not wclass:
            continue
        ws = client.get("workspace") or {}
        ws_id = ws.get("id")
        if not isinstance(ws_id, int):
            continue
        # Ignore Hyprland special workspaces (negative IDs) unless explicitly targeted.
        if ws_id < 0 and ws_id != workspace_id:
            continue
        if not include_all and workspace_id is not None and ws_id != workspace_id:
            continue
        selected.append(client)

    def sort_key(item: dict[str, Any]) -> tuple[int, int, int, str]:
        ws_id = int((item.get("workspace") or {}).get("id", 0))
        at = item.get("at") or [0, 0]
        x = int(at[0]) if isinstance(at, list) and len(at) >= 1 else 0
        y = int(at[1]) if isinstance(at, list) and len(at) >= 2 else 0
        wclass = str(item.get("class") or item.get("initialClass") or "").lower()
        return (ws_id, x, y, wclass)

    selected.sort(key=sort_key)
    return selected


def _read_proc_comm(pid: int, proc_root: Path) -> str:
    try:
        return (proc_root / str(pid) / "comm").read_text(encoding="utf-8", errors="ignore").strip().lower()
    except OSError:
        return ""


def read_proc_cmdline(pid: int, proc_root: str | Path = "/proc") -> list[str]:
    """Read and split /proc/<pid>/cmdline into an argv list."""
    if not isinstance(pid, int) or pid <= 0:
        return []
    proc_path = Path(proc_root) / str(pid) / "cmdline"
    try:
        raw = proc_path.read_bytes()
    except OSError:
        return []
    if not raw:
        return []
    return [part.decode("utf-8", errors="surrogateescape") for part in raw.split(b"\x00") if part]


def _read_proc_cwd(pid: int, proc_root: Path) -> str | None:
    try:
        target = os.readlink(proc_root / str(pid) / "cwd")
    except OSError:
        return None
    target = target.strip()
    if not target or target == "/" or not os.path.isabs(target):
        return None
    return target


def _child_pids_from_tasks(pid: int, proc_root: Path) -> list[int]:
    children: list[int] = []
    task_dir = proc_root / str(pid) / "task"
    if not task_dir.is_dir():
        return children
    try:
        for tid_entry in task_dir.iterdir():
            child_file = tid_entry / "children"
            try:
                content = child_file.read_text(encoding="utf-8", errors="ignore")
            except OSError:
                continue
            for token in content.split():
                if token.isdigit():
                    children.append(int(token))
    except OSError:
        pass
    return children


def _child_pids_from_stat_scan(parent_pid: int, proc_root: Path) -> list[int]:
    children: list[int] = []
    try:
        entries = list(proc_root.iterdir())
    except OSError:
        return children
    for entry in entries:
        if not entry.name.isdigit():
            continue
        stat_file = entry / "stat"
        try:
            text = stat_file.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue
        rparen = text.rfind(")")
        if rparen < 0:
            continue
        fields = text[rparen + 2 :].split()
        # fields[0] = state, fields[1] = ppid
        if len(fields) >= 2 and fields[1].isdigit() and int(fields[1]) == parent_pid:
            children.append(int(entry.name))
    return children


def _direct_child_pids(pid: int, proc_root: Path) -> list[int]:
    children = _child_pids_from_tasks(pid, proc_root)
    if children:
        return sorted(set(children))
    return sorted(set(_child_pids_from_stat_scan(pid, proc_root)))


def resolve_terminal_cwd(
    pid: int,
    proc_root: str | Path = "/proc",
    max_depth: int = 4,
    home: str | None = None,
) -> str | None:
    """Resolve the active working directory of a terminal emulator by walking its child shells.

    Terminal emulators (ghostty, kitty, alacritty, foot, wezterm) typically keep
    their own /proc/<pid>/cwd at $HOME while the interactive shell or editor child
    holds the actual project directory. Walk descendants up to `max_depth` and
    prefer the deepest non-$HOME shell/TUI descendant cwd.
    """
    if not isinstance(pid, int) or pid <= 0:
        return None
    root_path = Path(proc_root)
    home_norm = os.path.normpath(home or str(Path.home()))

    root_cwd = _read_proc_cwd(pid, root_path)
    visited: set[int] = {pid}
    queue: deque[tuple[int, int]] = deque([(pid, 0)])

    # Collect candidates as (score, depth, pid, cwd)
    candidates: list[tuple[int, int, int, str]] = []

    while queue:
        current_pid, depth = queue.popleft()
        if depth >= max_depth:
            continue
        for child_pid in _direct_child_pids(current_pid, root_path):
            if child_pid in visited:
                continue
            visited.add(child_pid)
            child_depth = depth + 1
            child_cwd = _read_proc_cwd(child_pid, root_path)
            child_comm = _read_proc_comm(child_pid, root_path)
            if child_cwd:
                is_non_home = os.path.normpath(child_cwd) != home_norm
                is_shell_or_tui = child_comm in SHELL_AND_TUI_NAMES
                score = (4 if is_non_home else 1) + (2 if is_shell_or_tui else 0)
                candidates.append((score, child_depth, child_pid, child_cwd))
            queue.append((child_pid, child_depth))

    if candidates:
        candidates.sort(key=lambda item: (item[0], item[1], item[2]), reverse=True)
        return candidates[0][3]

    return root_cwd


def inspect_client_process(
    client: dict[str, Any],
    proc_root: str | Path = "/proc",
) -> tuple[str | None, list[str]]:
    """Inspect a Hyprland client's PID to extract working directory and cmdline."""
    pid = client.get("pid")
    if not isinstance(pid, int) or pid <= 0:
        return None, []
    norm_class = normalize_app_class(
        str(client.get("class") or ""),
        str(client.get("initialClass") or ""),
        str(client.get("title") or ""),
    )
    cmdline = read_proc_cmdline(pid, proc_root=proc_root)
    if norm_class in TERMINAL_CLASSES:
        cwd = resolve_terminal_cwd(pid, proc_root=proc_root)
    else:
        cwd = _read_proc_cwd(pid, Path(proc_root))
    return cwd, cmdline


def _clean_cmdline(cmdline: list[str] | None) -> list[str]:
    if not cmdline:
        return []
    cleaned = [str(arg) for arg in cmdline if str(arg).strip()]
    if not cleaned:
        return []
    # Drop transient helper flags that shouldn't be replayed verbatim.
    return cleaned


def build_launch_command(
    window_class: str,
    cmdline: list[str] | None = None,
    cwd: str | None = None,
    title: str = "",
) -> list[str]:
    """Build a deterministic argv launch command for a saved Hyprland window."""
    norm = normalize_app_class(window_class, title=title)
    clean_cwd = str(cwd).strip() if cwd else ""

    if norm == "ghostty":
        return ["ghostty", f"--working-directory={clean_cwd}"] if clean_cwd else ["ghostty"]
    if norm == "kitty":
        return ["kitty", "--directory", clean_cwd] if clean_cwd else ["kitty"]
    if norm == "alacritty":
        return ["alacritty", "--working-directory", clean_cwd] if clean_cwd else ["alacritty"]
    if norm == "foot":
        return ["foot", "--working-directory", clean_cwd] if clean_cwd else ["foot"]
    if norm == "wezterm":
        return ["wezterm", "start", "--cwd", clean_cwd] if clean_cwd else ["wezterm"]
    if norm in ("code", "code-oss"):
        return ["code", clean_cwd] if clean_cwd else ["code"]
    if norm == "vscodium":
        return ["codium", clean_cwd] if clean_cwd else ["codium"]
    if norm == "cursor":
        return ["cursor", clean_cwd] if clean_cwd else ["cursor"]
    if norm == "zed":
        return ["zeditor", clean_cwd] if clean_cwd else ["zeditor"]
    if norm in KNOWN_LAUNCH_BINARIES:
        return list(KNOWN_LAUNCH_BINARIES[norm])

    cleaned_cmd = _clean_cmdline(cmdline)
    if cleaned_cmd:
        return cleaned_cmd

    return [norm]


def shorten_path(path: str, home: str | None = None) -> str:
    """Shorten a filesystem path by replacing the user's home prefix with ~."""
    if not path:
        return ""
    home_dir = os.path.normpath(home or str(Path.home()))
    norm_path = os.path.normpath(path)
    if norm_path == home_dir:
        return "~"
    if norm_path.startswith(home_dir + os.sep):
        return "~" + norm_path[len(home_dir) :]
    return norm_path


def summarize_cwd(cwds: list[str], home: str | None = None) -> str:
    """Select the primary workspace directory summary across a stage's windows."""
    home_dir = os.path.normpath(home or str(Path.home()))
    valid = [os.path.normpath(c) for c in cwds if isinstance(c, str) and c.strip() and c.strip() != "/"]
    if not valid:
        return ""
    non_home = [c for c in valid if c != home_dir]
    pool = non_home if non_home else valid
    counts = Counter(pool)
    best = sorted(counts.items(), key=lambda pair: (-pair[1], len(pair[0]), pair[0]))[0][0]
    return shorten_path(best, home=home_dir)


def extract_display_apps(windows: list[dict[str, Any]]) -> list[str]:
    """Return deduplicated, ordered canonical app names for UI icon badges."""
    apps: list[str] = []
    seen: set[str] = set()
    for win in windows or []:
        norm = normalize_app_class(
            str(win.get("class") or ""),
            str(win.get("initialClass") or ""),
            str(win.get("title") or ""),
        )
        title_lower = str(win.get("title") or "").lower()
        # Surface nvim badge if a terminal window is running Neovim.
        if norm in TERMINAL_CLASSES and ("nvim" in title_lower or "neovim" in title_lower):
            for app_id in (norm, "nvim"):
                if app_id not in seen:
                    seen.add(app_id)
                    apps.append(app_id)
        else:
            if norm not in seen:
                seen.add(norm)
                apps.append(norm)
    return apps


def summarize_stage(stage: dict[str, Any], home: str | None = None) -> dict[str, Any]:
    """Produce the compact stage summary consumed by Service.qml and Overlay.qml."""
    windows = stage.get("windows") or []
    cwds = [w.get("cwd", "") for w in windows if isinstance(w, dict) and w.get("cwd")]
    thumb = str(stage.get("thumbnailPath") or "")
    if thumb and not Path(thumb).is_file():
        thumb = ""
    return {
        "slug": str(stage.get("slug") or ""),
        "name": str(stage.get("name") or stage.get("slug") or "Untitled"),
        "tag": str(stage.get("tag") or "").strip(),
        "createdAt": str(stage.get("createdAt") or ""),
        "updatedAt": str(stage.get("updatedAt") or stage.get("createdAt") or ""),
        "workspaceId": int(stage.get("workspaceId") or 1),
        "windowCount": len(windows),
        "apps": extract_display_apps(windows),
        "thumbnailPath": thumb,
        "cwdSummary": str(stage.get("cwdSummary") or summarize_cwd(cwds, home=home)),
    }


def create_stage_payload(
    *,
    name: str,
    tag: str,
    active_workspace: dict[str, Any],
    clients: list[dict[str, Any]],
    include_all: bool = False,
    slug: str | None = None,
    thumbnail_path: str = "",
    existing_created_at: str | None = None,
    process_inspector: Callable[[dict[str, Any]], tuple[str | None, list[str]]] | None = None,
    home: str | None = None,
    now_iso: str | None = None,
) -> dict[str, Any]:
    """Build a complete stage.json dictionary from Hyprland state."""
    display_name = str(name or "").strip() or f"Workspace {active_workspace.get('id', 1)}"
    stage_slug = validate_slug(slug) if slug else slugify(display_name)
    workspace_id = int(active_workspace.get("id") or 1)
    workspace_name = str(active_workspace.get("name") or workspace_id)
    filtered = filter_workspace_clients(clients, workspace_id=workspace_id, include_all=include_all)

    inspector = process_inspector or inspect_client_process
    windows: list[dict[str, Any]] = []
    cwds: list[str] = []

    for client in filtered:
        raw_class = str(client.get("class") or client.get("initialClass") or "")
        initial_class = str(client.get("initialClass") or "")
        title = str(client.get("title") or "")
        norm_class = normalize_app_class(raw_class, initial_class=initial_class, title=title)
        cwd, cmdline = inspector(client)
        if cwd:
            cwds.append(cwd)
        launch_cmd = build_launch_command(raw_class or initial_class, cmdline=cmdline, cwd=cwd, title=title)
        at = client.get("at") if isinstance(client.get("at"), list) and len(client["at"]) == 2 else [0, 0]
        size = client.get("size") if isinstance(client.get("size"), list) and len(client["size"]) == 2 else [0, 0]
        client_ws = int((client.get("workspace") or {}).get("id", workspace_id))

        windows.append(
            {
                "class": raw_class or norm_class,
                "normalizedClass": norm_class,
                "initialClass": initial_class,
                "title": title,
                "cwd": cwd or "",
                "floating": bool(client.get("floating", False)),
                "at": [int(at[0]), int(at[1])],
                "size": [int(size[0]), int(size[1])],
                "workspace": client_ws,
                "launchCmd": launch_cmd,
            }
        )

    timestamp = now_iso or utc_now_iso()
    cwd_summary = summarize_cwd(cwds, home=home)

    return {
        "schemaVersion": 1,
        "slug": stage_slug,
        "name": display_name,
        "tag": str(tag or "").strip(),
        "createdAt": existing_created_at or timestamp,
        "updatedAt": timestamp,
        "workspaceId": workspace_id,
        "workspaceName": workspace_name,
        "includeAllWorkspaces": bool(include_all),
        "thumbnailPath": thumbnail_path,
        "cwdSummary": cwd_summary,
        "windows": windows,
    }


def _run_hyprctl_json(subcommand: str) -> Any:
    try:
        proc = subprocess.run(
            ["hyprctl", subcommand, "-j"],
            check=True,
            capture_output=True,
            text=True,
            timeout=5,
        )
    except FileNotFoundError as exc:
        raise RuntimeError("hyprctl not found in PATH — Hyprland is required to snapshot workspaces") from exc
    except subprocess.CalledProcessError as exc:
        err = (exc.stderr or exc.stdout or "").strip()
        raise RuntimeError(f"hyprctl {subcommand} failed: {err}") from exc
    except subprocess.TimeoutExpired as exc:
        raise RuntimeError(f"hyprctl {subcommand} timed out") from exc
    return json.loads(proc.stdout or "null")


def _focused_monitor_name() -> str | None:
    try:
        monitors = _run_hyprctl_json("monitors")
    except Exception:
        return None
    if isinstance(monitors, list):
        for mon in monitors:
            if isinstance(mon, dict) and mon.get("focused") and mon.get("name"):
                return str(mon["name"])
    return None


def capture_thumbnail(dest_path: Path) -> str:
    """Capture a scaled PNG thumbnail of the active output via grim (best-effort)."""
    grim = shutil.which("grim")
    if not grim:
        return ""

    dest_path.parent.mkdir(parents=True, exist_ok=True)
    monitor = _focused_monitor_name()

    with tempfile.NamedTemporaryFile(prefix="omastage-", suffix=".png", dir=dest_path.parent, delete=False) as tmp:
        raw_path = Path(tmp.name)

    try:
        cmd = [grim]
        if monitor:
            cmd.extend(["-o", monitor])
        cmd.append(str(raw_path))
        result = subprocess.run(cmd, capture_output=True, timeout=8)
        if result.returncode != 0 or not raw_path.is_file() or raw_path.stat().st_size == 0:
            raw_path.unlink(missing_ok=True)
            return ""

        scaled_path = dest_path.with_suffix(".tmp.png")
        magick = shutil.which("magick")
        ffmpeg = shutil.which("ffmpeg")

        if magick:
            resize = subprocess.run(
                [magick, str(raw_path), "-resize", "960x540>", "-strip", str(scaled_path)],
                capture_output=True,
                timeout=10,
            )
            if resize.returncode == 0 and scaled_path.is_file() and scaled_path.stat().st_size > 0:
                os.replace(scaled_path, dest_path)
                raw_path.unlink(missing_ok=True)
                return str(dest_path)
            scaled_path.unlink(missing_ok=True)

        if ffmpeg:
            resize = subprocess.run(
                [
                    ffmpeg,
                    "-y",
                    "-loglevel",
                    "error",
                    "-i",
                    str(raw_path),
                    "-vf",
                    "scale='min(960,iw)':-1",
                    "-frames:v",
                    "1",
                    str(scaled_path),
                ],
                capture_output=True,
                timeout=10,
            )
            if resize.returncode == 0 and scaled_path.is_file() and scaled_path.stat().st_size > 0:
                os.replace(scaled_path, dest_path)
                raw_path.unlink(missing_ok=True)
                return str(dest_path)
            scaled_path.unlink(missing_ok=True)

        os.replace(raw_path, dest_path)
        return str(dest_path)
    except Exception:
        raw_path.unlink(missing_ok=True)
        return ""


def write_stage_json(stage_dir: Path, payload: dict[str, Any]) -> Path:
    """Atomically write stage.json inside stage_dir."""
    stage_dir.mkdir(parents=True, exist_ok=True)
    target = stage_dir / "stage.json"
    fd, tmp_name = tempfile.mkstemp(prefix="stage-", suffix=".json.tmp", dir=stage_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, indent=2)
            handle.write("\n")
        os.replace(tmp_name, target)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
    return target


def list_stages(state_dir: Path) -> list[dict[str, Any]]:
    """Enumerate all saved stages in state_dir, newest updated first."""
    if not state_dir.is_dir():
        return []
    summaries: list[dict[str, Any]] = []
    for entry in state_dir.iterdir():
        if not entry.is_dir() or entry.is_symlink():
            continue
        stage_file = entry / "stage.json"
        if not stage_file.is_file():
            continue
        try:
            data = json.loads(stage_file.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            continue
        if not isinstance(data, dict):
            continue
        data.setdefault("slug", entry.name)
        summaries.append(summarize_stage(data))

    summaries.sort(key=lambda item: (item.get("updatedAt") or "", item.get("name") or ""), reverse=True)
    return summaries


def delete_stage(state_dir: Path, slug: str) -> dict[str, Any]:
    """Delete a saved stage directory safely."""
    safe_slug = validate_slug(slug)
    stage_dir = (state_dir / safe_slug).resolve()
    base_dir = state_dir.resolve()
    if stage_dir.parent != base_dir:
        raise ValueError(f"Refusing to delete path outside state directory: {safe_slug}")
    if not stage_dir.exists():
        raise FileNotFoundError(f"Stage not found: {safe_slug}")
    shutil.rmtree(stage_dir)
    return {"deleted": safe_slug}


def rename_stage(state_dir: Path, slug: str, new_name: str) -> dict[str, Any]:
    """Rename a saved stage's display name while preserving its slug and thumbnail."""
    safe_slug = validate_slug(slug)
    cleaned_name = str(new_name or "").strip()
    if not cleaned_name:
        raise ValueError("New stage name must not be empty")
    stage_dir = state_dir / safe_slug
    stage_file = stage_dir / "stage.json"
    if not stage_file.is_file():
        raise FileNotFoundError(f"Stage not found: {safe_slug}")
    data = json.loads(stage_file.read_text(encoding="utf-8"))
    data["name"] = cleaned_name
    data["updatedAt"] = utc_now_iso()
    write_stage_json(stage_dir, data)
    return summarize_stage(data)


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="omastage-snapshot",
        description="Snapshot and manage Hyprland project workspaces for OmaStage.",
    )
    parser.add_argument("--state-dir", type=Path, default=None, help="Override stage storage directory")

    action_group = parser.add_mutually_exclusive_group()
    action_group.add_argument("--list", action="store_true", help="List saved stages as JSON")
    action_group.add_argument("--delete", metavar="SLUG", help="Delete a saved stage by slug")
    action_group.add_argument("--rename", nargs=2, metavar=("SLUG", "NEW_NAME"), help="Rename an existing stage")

    parser.add_argument("--name", default="", help="Display name for the new or updated stage")
    parser.add_argument("--tag", default="", help="Optional project tag (e.g. Work, OSS, Focus)")
    parser.add_argument("--slug", default="", help="Explicit slug to create or overwrite")
    parser.add_argument("--all", action="store_true", dest="include_all", help="Capture clients across all workspaces")
    parser.add_argument("--delay", type=float, default=0.0, help="Seconds to wait before capturing thumbnail")
    parser.add_argument("--no-thumb", action="store_true", help="Skip grim thumbnail capture")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    state_dir = args.state_dir or get_default_state_dir()

    try:
        if args.list:
            print(json.dumps(list_stages(state_dir)))
            return 0

        if args.delete:
            print(json.dumps(delete_stage(state_dir, args.delete)))
            return 0

        if args.rename:
            slug, new_name = args.rename
            print(json.dumps(rename_stage(state_dir, slug, new_name)))
            return 0

        if args.delay and args.delay > 0:
            time.sleep(min(args.delay, 5.0))

        active_ws = _run_hyprctl_json("activeworkspace")
        clients = _run_hyprctl_json("clients")
        if not isinstance(active_ws, dict):
            active_ws = {"id": 1, "name": "1"}
        if not isinstance(clients, list):
            clients = []

        display_name = args.name.strip() or f"Workspace {active_ws.get('id', 1)}"
        stage_slug = validate_slug(args.slug) if args.slug else slugify(display_name)
        stage_dir = state_dir / stage_slug

        existing_created_at = None
        existing_file = stage_dir / "stage.json"
        if existing_file.is_file():
            try:
                existing_data = json.loads(existing_file.read_text(encoding="utf-8"))
                existing_created_at = existing_data.get("createdAt")
            except (OSError, json.JSONDecodeError):
                pass

        thumb_path = ""
        if not args.no_thumb:
            thumb_path = capture_thumbnail(stage_dir / "thumb.png")
            if not thumb_path and (stage_dir / "thumb.png").is_file():
                thumb_path = str(stage_dir / "thumb.png")

        payload = create_stage_payload(
            name=display_name,
            tag=args.tag,
            active_workspace=active_ws,
            clients=clients,
            include_all=args.include_all,
            slug=stage_slug,
            thumbnail_path=thumb_path,
            existing_created_at=existing_created_at,
        )
        write_stage_json(stage_dir, payload)
        print(json.dumps(summarize_stage(payload)))
        return 0
    except Exception as exc:
        print(json.dumps({"error": str(exc)}), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

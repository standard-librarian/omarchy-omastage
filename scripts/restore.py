#!/usr/bin/env python3
"""OmaStage workspace restorer for Hyprland / Omarchy 4.6+.

Reads a saved stage.json snapshot and either:
- smart mode: focuses already-running matching windows/workspace and launches
  only the missing applications into that workspace.
- fresh mode: allocates the next unused Hyprland workspace and launches every
  saved window there with its exact working directory and floating geometry.

Supports --dry-run to output the exact Hyprland dispatch plan as JSON.
Pure Python 3 standard library — zero external Python dependencies.
"""

from __future__ import annotations

import argparse
from collections import Counter
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import time
from typing import Any

# Allow sibling imports whether invoked directly or imported as a module.
_SCRIPT_DIR = Path(__file__).resolve().parent
if str(_SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(_SCRIPT_DIR))

from snapshot import (  # noqa: E402
    EDITOR_CLASSES,
    TERMINAL_CLASSES,
    build_launch_command,
    get_default_state_dir,
    normalize_app_class,
    resolve_terminal_cwd,
    validate_slug,
)

CWD_SENSITIVE_CLASSES = TERMINAL_CLASSES | EDITOR_CLASSES


def load_stage(state_dir: Path, slug: str) -> dict[str, Any]:
    """Load and validate stage.json for a given slug."""
    safe_slug = validate_slug(slug)
    stage_file = (state_dir / safe_slug / "stage.json").resolve()
    base_dir = state_dir.resolve()
    if stage_file.parent.parent != base_dir:
        raise ValueError(f"Invalid stage path for slug: {safe_slug}")
    if not stage_file.is_file():
        raise FileNotFoundError(f"Stage not found: {safe_slug}")
    data = json.loads(stage_file.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Corrupt stage file: {stage_file}")
    return data


def _norm_dir(path: str | None) -> str:
    if not path:
        return ""
    return os.path.normpath(os.path.expanduser(str(path).strip()))


def _client_cwd(client: dict[str, Any], inspect_proc: bool = False) -> str:
    explicit = client.get("cwd")
    if isinstance(explicit, str) and explicit.strip():
        return _norm_dir(explicit)
    if not inspect_proc:
        return ""
    pid = client.get("pid")
    if not isinstance(pid, int) or pid <= 0:
        return ""
    norm_class = normalize_app_class(
        str(client.get("class") or ""),
        str(client.get("initialClass") or ""),
        str(client.get("title") or ""),
    )
    if norm_class in TERMINAL_CLASSES:
        return _norm_dir(resolve_terminal_cwd(pid))
    try:
        return _norm_dir(os.readlink(f"/proc/{pid}/cwd"))
    except OSError:
        return ""


def _next_unused_workspace_id(
    live_workspaces: list[dict[str, Any]],
    live_clients: list[dict[str, Any]],
) -> int:
    used: set[int] = set()
    for ws in live_workspaces or []:
        if isinstance(ws, dict) and isinstance(ws.get("id"), int) and ws["id"] > 0:
            used.add(ws["id"])
    for client in live_clients or []:
        if not isinstance(client, dict):
            continue
        ws_id = (client.get("workspace") or {}).get("id")
        if isinstance(ws_id, int) and ws_id > 0:
            used.add(ws_id)
    if not used:
        return 1
    return max(used) + 1


def _build_exec_dispatch(window: dict[str, Any], target_workspace: int) -> list[str]:
    """Build a `hyprctl dispatch exec` command with Hyprland workspace/floating rules."""
    raw_cmd = window.get("launchCmd")
    if isinstance(raw_cmd, list) and raw_cmd:
        argv = [str(part) for part in raw_cmd if str(part)]
    else:
        argv = build_launch_command(
            str(window.get("class") or ""),
            cwd=str(window.get("cwd") or ""),
            title=str(window.get("title") or ""),
        )

    norm_class = str(window.get("normalizedClass") or normalize_app_class(str(window.get("class") or "")))
    cwd = _norm_dir(str(window.get("cwd") or ""))

    shell_cmd = shlex.join(argv)
    # For non-terminal/editor apps that don't take cwd directly in argv, launch in cwd via sh.
    if cwd and norm_class not in CWD_SENSITIVE_CLASSES and cwd not in shell_cmd:
        shell_cmd = f"sh -lc {shlex.quote(f'cd {shlex.quote(cwd)} 2>/dev/null || true; exec {shell_cmd}')}"

    rules = [f"workspace {target_workspace} silent"]
    if window.get("floating"):
        rules.append("float")
        size = window.get("size")
        if isinstance(size, list) and len(size) == 2 and int(size[0]) > 0 and int(size[1]) > 0:
            rules.append(f"size {int(size[0])} {int(size[1])}")
        at = window.get("at")
        if isinstance(at, list) and len(at) == 2:
            rules.append(f"move {int(at[0])} {int(at[1])}")

    exec_payload = f"[{'; '.join(rules)}] {shell_cmd}"
    return ["hyprctl", "dispatch", "exec", exec_payload]


def _window_matches_client(
    window: dict[str, Any],
    client: dict[str, Any],
    client_cwd: str,
) -> bool:
    win_class = str(window.get("normalizedClass") or normalize_app_class(str(window.get("class") or "")))
    cli_class = normalize_app_class(
        str(client.get("class") or ""),
        str(client.get("initialClass") or ""),
        str(client.get("title") or ""),
    )
    if win_class != cli_class:
        return False

    win_cwd = _norm_dir(str(window.get("cwd") or ""))
    if win_class in CWD_SENSITIVE_CLASSES and win_cwd:
        if client_cwd:
            return client_cwd == win_cwd
        # If live client cwd could not be inspected, fall back to workspace match.
        cli_ws = (client.get("workspace") or {}).get("id")
        return cli_ws == window.get("workspace")

    return True


def plan_restore(
    stage: dict[str, Any],
    live_clients: list[dict[str, Any]],
    live_workspaces: list[dict[str, Any]],
    mode: str = "smart",
    inspect_proc: bool = False,
) -> dict[str, Any]:
    """Compute a deterministic list of Hyprland dispatch commands to restore a stage."""
    if mode not in ("smart", "fresh"):
        raise ValueError(f"Unsupported restore mode: {mode!r} (expected 'smart' or 'fresh')")

    windows = [w for w in (stage.get("windows") or []) if isinstance(w, dict)]
    saved_workspace = int(stage.get("workspaceId") or 1)
    if saved_workspace <= 0:
        saved_workspace = 1

    commands: list[list[str]] = []
    reused_clients: list[dict[str, Any]] = []
    missing_windows: list[dict[str, Any]] = []

    if mode == "fresh":
        target_workspace = _next_unused_workspace_id(live_workspaces, live_clients)
        missing_windows = list(windows)
    else:
        mapped_clients = [
            c
            for c in (live_clients or [])
            if isinstance(c, dict)
            and c.get("mapped") is not False
            and c.get("hidden") is not True
            and isinstance((c.get("workspace") or {}).get("id"), int)
            and (c.get("workspace") or {}).get("id", 0) > 0
        ]
        client_cwds = [(_client_cwd(c, inspect_proc=inspect_proc)) for c in mapped_clients]
        used_indices: set[int] = set()

        for win in windows:
            matched_idx = None
            for idx, cli in enumerate(mapped_clients):
                if idx in used_indices:
                    continue
                if _window_matches_client(win, cli, client_cwds[idx]):
                    matched_idx = idx
                    break
            if matched_idx is not None:
                used_indices.add(matched_idx)
                reused_clients.append(mapped_clients[matched_idx])
            else:
                missing_windows.append(win)

        if reused_clients:
            ws_counts = Counter(
                int((cli.get("workspace") or {}).get("id", saved_workspace)) for cli in reused_clients
            )
            target_workspace = ws_counts.most_common(1)[0][0]
        else:
            target_workspace = saved_workspace

    commands.append(["hyprctl", "dispatch", "workspace", str(target_workspace)])

    for win in missing_windows:
        commands.append(_build_exec_dispatch(win, target_workspace))

    if mode == "smart" and reused_clients:
        primary_addr = str(reused_clients[0].get("address") or "").strip()
        if primary_addr:
            commands.append(["hyprctl", "dispatch", "focuswindow", f"address:{primary_addr}"])

    return {
        "slug": str(stage.get("slug") or ""),
        "name": str(stage.get("name") or ""),
        "mode": mode,
        "targetWorkspace": target_workspace,
        "reusedCount": len(reused_clients),
        "launchCount": len(missing_windows),
        "commands": commands,
    }


def _query_hyprctl_json(subcommand: str, allow_missing: bool = False) -> list[dict[str, Any]]:
    try:
        proc = subprocess.run(
            ["hyprctl", subcommand, "-j"],
            check=True,
            capture_output=True,
            text=True,
            timeout=5,
        )
        parsed = json.loads(proc.stdout or "[]")
        return parsed if isinstance(parsed, list) else []
    except (FileNotFoundError, subprocess.CalledProcessError, subprocess.TimeoutExpired, json.JSONDecodeError) as exc:
        if allow_missing:
            return []
        raise RuntimeError(f"hyprctl {subcommand} failed: {exc}") from exc


def execute_plan(plan: dict[str, Any], launch_stagger: float = 0.06) -> None:
    """Execute planned hyprctl dispatch commands."""
    commands = plan.get("commands") or []
    for idx, cmd in enumerate(commands):
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=5)
        if proc.returncode != 0:
            err = (proc.stderr or proc.stdout or "").strip()
            raise RuntimeError(f"Command failed ({' '.join(cmd)}): {err}")
        if idx < len(commands) - 1 and len(cmd) >= 3 and cmd[2] == "exec":
            time.sleep(launch_stagger)


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="omastage-restore",
        description="Restore a saved OmaStage Hyprland workspace snapshot.",
    )
    parser.add_argument("slug", help="Stage slug to restore")
    parser.add_argument(
        "--mode",
        choices=("smart", "fresh"),
        default="smart",
        help="smart: focus existing and launch missing; fresh: launch all on next unused workspace",
    )
    parser.add_argument("--dry-run", action="store_true", help="Print planned Hyprland commands as JSON without executing")
    parser.add_argument("--state-dir", type=Path, default=None, help="Override stage storage directory")
    parser.add_argument("--mock-clients", type=Path, default=None, help="Optional JSON file of mock Hyprland clients (for testing)")
    parser.add_argument("--mock-workspaces", type=Path, default=None, help="Optional JSON file of mock Hyprland workspaces (for testing)")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    state_dir = args.state_dir or get_default_state_dir()

    try:
        stage = load_stage(state_dir, args.slug)

        if args.mock_clients is not None:
            live_clients = json.loads(args.mock_clients.read_text(encoding="utf-8"))
        else:
            live_clients = _query_hyprctl_json("clients", allow_missing=args.dry_run)

        if args.mock_workspaces is not None:
            live_workspaces = json.loads(args.mock_workspaces.read_text(encoding="utf-8"))
        else:
            live_workspaces = _query_hyprctl_json("workspaces", allow_missing=args.dry_run)

        plan = plan_restore(
            stage,
            live_clients=live_clients,
            live_workspaces=live_workspaces,
            mode=args.mode,
            inspect_proc=(args.mock_clients is None and not args.dry_run),
        )

        if not args.dry_run:
            execute_plan(plan)

        print(json.dumps(plan))
        return 0
    except Exception as exc:
        print(json.dumps({"error": str(exc)}), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

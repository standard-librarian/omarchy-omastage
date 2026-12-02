#!/usr/bin/env python3
"""Comprehensive unit tests for OmaStage snapshot & restore scripts."""

from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = REPO_ROOT / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))

import restore  # noqa: E402
import snapshot  # noqa: E402


MOCK_CLIENTS = [
    {
        "address": "0x55a1",
        "mapped": True,
        "hidden": False,
        "at": [12, 42],
        "size": [940, 1020],
        "workspace": {"id": 2, "name": "2"},
        "floating": False,
        "class": "com.mitchellh.ghostty",
        "initialClass": "com.mitchellh.ghostty",
        "title": "nvim src/main.rs — ghostty",
        "pid": 1001,
    },
    {
        "address": "0x55a2",
        "mapped": True,
        "hidden": False,
        "at": [964, 42],
        "size": [944, 1020],
        "workspace": {"id": 2, "name": "2"},
        "floating": False,
        "class": "zen-alpha",
        "initialClass": "zen-alpha",
        "title": "Acme API Docs — Zen Browser",
        "pid": 1002,
    },
    {
        "address": "0x55a3",
        "mapped": True,
        "hidden": False,
        "at": [300, 200],
        "size": [680, 480],
        "workspace": {"id": 2, "name": "2"},
        "floating": True,
        "class": "Spotify",
        "initialClass": "Spotify",
        "title": "Spotify Premium",
        "pid": 1003,
    },
    {
        "address": "0x55a4",
        "mapped": True,
        "hidden": False,
        "at": [12, 42],
        "size": [1896, 1020],
        "workspace": {"id": 5, "name": "5"},
        "floating": False,
        "class": "kitty",
        "initialClass": "kitty",
        "title": "kitty",
        "pid": 1004,
    },
    {
        "address": "0x55a5",
        "mapped": False,
        "hidden": True,
        "at": [0, 0],
        "size": [100, 100],
        "workspace": {"id": 2, "name": "2"},
        "floating": False,
        "class": "ghostty",
        "initialClass": "ghostty",
        "title": "hidden",
        "pid": 1005,
    },
    {
        "address": "0x55a6",
        "mapped": True,
        "hidden": False,
        "at": [0, 0],
        "size": [500, 400],
        "workspace": {"id": -99, "name": "special:scratch"},
        "floating": True,
        "class": "alacritty",
        "initialClass": "alacritty",
        "title": "scratchpad",
        "pid": 1006,
    },
]


class TestSlugifyAndValidation(unittest.TestCase):
    def test_slugify_normalizes_unicode_and_symbols(self):
        self.assertEqual(snapshot.slugify("Acme SaaS API!"), "acme-saas-api")
        self.assertEqual(snapshot.slugify("  Café & Docs (v2)  "), "cafe-docs-v2")
        self.assertEqual(snapshot.slugify("___"), "stage")
        self.assertEqual(snapshot.slugify(""), "stage")

    def test_slugify_truncates_long_names(self):
        long_slug = snapshot.slugify("a" * 90)
        self.assertEqual(len(long_slug), 64)

    def test_validate_slug_rejects_traversal(self):
        for bad in ("../etc", "a/b", "a\\b", ".hidden", "", "foo..bar"):
            with self.assertRaises(ValueError):
                snapshot.validate_slug(bad)
        self.assertEqual(snapshot.validate_slug("acme-saas_1"), "acme-saas_1")


class TestClientFilteringAndLaunchCommands(unittest.TestCase):
    def test_filter_active_workspace_only(self):
        filtered = snapshot.filter_workspace_clients(MOCK_CLIENTS, workspace_id=2, include_all=False)
        addrs = [c["address"] for c in filtered]
        self.assertEqual(addrs, ["0x55a1", "0x55a3", "0x55a2"])

    def test_filter_all_workspaces_skips_hidden_and_special(self):
        filtered = snapshot.filter_workspace_clients(MOCK_CLIENTS, workspace_id=2, include_all=True)
        addrs = [c["address"] for c in filtered]
        self.assertEqual(addrs, ["0x55a1", "0x55a3", "0x55a2", "0x55a4"])

    def test_terminal_and_app_launch_commands(self):
        cwd = "/home/alex/Projects/acme-saas"
        self.assertEqual(
            snapshot.build_launch_command("com.mitchellh.ghostty", cwd=cwd),
            ["ghostty", f"--working-directory={cwd}"],
        )
        self.assertEqual(
            snapshot.build_launch_command("kitty", cwd=cwd),
            ["kitty", "--directory", cwd],
        )
        self.assertEqual(
            snapshot.build_launch_command("Alacritty", cwd=cwd),
            ["alacritty", "--working-directory", cwd],
        )
        self.assertEqual(
            snapshot.build_launch_command("footclient", cwd=cwd),
            ["foot", "--working-directory", cwd],
        )
        self.assertEqual(
            snapshot.build_launch_command("org.wezfurlong.wezterm", cwd=cwd),
            ["wezterm", "start", "--cwd", cwd],
        )
        self.assertEqual(
            snapshot.build_launch_command("Code", cwd=cwd),
            ["code", cwd],
        )
        self.assertEqual(
            snapshot.build_launch_command("Cursor", cwd=cwd),
            ["cursor", cwd],
        )
        self.assertEqual(
            snapshot.build_launch_command("zen-alpha", cwd=cwd),
            ["zen-browser"],
        )
        self.assertEqual(
            snapshot.build_launch_command("firefox-developer-edition", cwd=cwd),
            ["firefox"],
        )
        self.assertEqual(
            snapshot.build_launch_command("custom-tool", cmdline=["custom-tool", "--flag"], cwd=cwd),
            ["custom-tool", "--flag"],
        )


class TestProcTerminalCwdResolution(unittest.TestCase):
    def test_walks_terminal_shell_and_nvim_children(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            fake_home = tmp_path / "home" / "alex"
            project_dir = fake_home / "Projects" / "acme-saas"
            fake_home.mkdir(parents=True)
            project_dir.mkdir(parents=True)

            proc = tmp_path / "proc"
            # PID 100: ghostty (cwd=$HOME) -> child 101: zsh (cwd=project) -> child 102: nvim (cwd=project)
            (proc / "100" / "task" / "100").mkdir(parents=True)
            (proc / "100" / "comm").write_text("ghostty\n", encoding="utf-8")
            (proc / "100" / "task" / "100" / "children").write_text("101\n", encoding="utf-8")
            os.symlink(fake_home, proc / "100" / "cwd")

            (proc / "101" / "task" / "101").mkdir(parents=True)
            (proc / "101" / "comm").write_text("zsh\n", encoding="utf-8")
            (proc / "101" / "task" / "101" / "children").write_text("102\n", encoding="utf-8")
            os.symlink(project_dir, proc / "101" / "cwd")

            (proc / "102" / "task" / "102").mkdir(parents=True)
            (proc / "102" / "comm").write_text("nvim\n", encoding="utf-8")
            os.symlink(project_dir, proc / "102" / "cwd")

            resolved = snapshot.resolve_terminal_cwd(100, proc_root=proc, home=str(fake_home))
            self.assertEqual(resolved, str(project_dir))


class TestStageLifecycleAndRestore(unittest.TestCase):
    def _build_sample_stage(self, state_dir: Path, home: str = "/home/alex") -> dict:
        fake_cwds = {
            1001: f"{home}/Projects/acme-saas",
            1002: home,
            1003: home,
        }

        def fake_inspector(client):
            return fake_cwds.get(client["pid"]), []

        payload = snapshot.create_stage_payload(
            name="Acme SaaS API",
            tag="Work",
            active_workspace={"id": 2, "name": "2"},
            clients=MOCK_CLIENTS,
            process_inspector=fake_inspector,
            home=home,
            now_iso="2026-12-02T12:00:00Z",
        )
        snapshot.write_stage_json(state_dir / payload["slug"], payload)
        return payload

    def test_snapshot_list_rename_delete_cycle(self):
        with tempfile.TemporaryDirectory() as tmp:
            state_dir = Path(tmp)
            payload = self._build_sample_stage(state_dir)
            summary = snapshot.summarize_stage(payload, home="/home/alex")

            self.assertEqual(summary["slug"], "acme-saas-api")
            self.assertEqual(summary["windowCount"], 3)
            self.assertEqual(summary["cwdSummary"], "~/Projects/acme-saas")
            self.assertIn("ghostty", summary["apps"])
            self.assertIn("nvim", summary["apps"])
            self.assertIn("zen", summary["apps"])
            self.assertIn("spotify", summary["apps"])

            listed = snapshot.list_stages(state_dir)
            self.assertEqual(len(listed), 1)
            self.assertEqual(listed[0]["name"], "Acme SaaS API")

            renamed = snapshot.rename_stage(state_dir, "acme-saas-api", "Acme Core Backend")
            self.assertEqual(renamed["name"], "Acme Core Backend")
            self.assertEqual(snapshot.list_stages(state_dir)[0]["name"], "Acme Core Backend")

            deleted = snapshot.delete_stage(state_dir, "acme-saas-api")
            self.assertEqual(deleted, {"deleted": "acme-saas-api"})
            self.assertEqual(snapshot.list_stages(state_dir), [])

    def test_smart_restore_focuses_existing_and_launches_missing(self):
        with tempfile.TemporaryDirectory() as tmp:
            state_dir = Path(tmp)
            stage = self._build_sample_stage(state_dir)

            # Suppose ghostty (same cwd) is already open on WS 4, while zen and spotify are missing.
            live_clients = [
                {
                    "address": "0x99f1",
                    "mapped": True,
                    "hidden": False,
                    "workspace": {"id": 4, "name": "4"},
                    "class": "com.mitchellh.ghostty",
                    "initialClass": "com.mitchellh.ghostty",
                    "cwd": "/home/alex/Projects/acme-saas",
                }
            ]
            live_workspaces = [{"id": 1}, {"id": 4}]

            plan = restore.plan_restore(stage, live_clients, live_workspaces, mode="smart")
            self.assertEqual(plan["mode"], "smart")
            self.assertEqual(plan["targetWorkspace"], 4)
            self.assertEqual(plan["reusedCount"], 1)
            self.assertEqual(plan["launchCount"], 2)
            self.assertEqual(plan["commands"][0], ["hyprctl", "dispatch", "workspace", "4"])
            # Must launch zen-browser and spotify (with float geometry), NOT duplicate ghostty
            exec_cmds = [cmd[3] for cmd in plan["commands"] if len(cmd) >= 4 and cmd[2] == "exec"]
            self.assertEqual(len(exec_cmds), 2)
            self.assertTrue(any("zen-browser" in c for c in exec_cmds))
            self.assertTrue(any("spotify" in c and "float; size 680 480; move 300 200" in c for c in exec_cmds))
            self.assertFalse(any("ghostty" in c for c in exec_cmds))
            self.assertEqual(plan["commands"][-1], ["hyprctl", "dispatch", "focuswindow", "address:0x99f1"])

    def test_fresh_restore_allocates_clean_workspace_and_dry_run_cli(self):
        with tempfile.TemporaryDirectory() as tmp:
            state_dir = Path(tmp)
            self._build_sample_stage(state_dir)

            clients_file = state_dir / "mock-clients.json"
            workspaces_file = state_dir / "mock-workspaces.json"
            clients_file.write_text(
                json.dumps(
                    [
                        {
                            "address": "0x99f1",
                            "mapped": True,
                            "hidden": False,
                            "workspace": {"id": 3, "name": "3"},
                            "class": "com.mitchellh.ghostty",
                            "cwd": "/home/alex/Projects/acme-saas",
                        }
                    ]
                ),
                encoding="utf-8",
            )
            workspaces_file.write_text(json.dumps([{"id": 1}, {"id": 3}]), encoding="utf-8")

            proc = subprocess.run(
                [
                    sys.executable,
                    str(SCRIPTS_DIR / "restore.py"),
                    "acme-saas-api",
                    "--mode",
                    "fresh",
                    "--dry-run",
                    "--state-dir",
                    str(state_dir),
                    "--mock-clients",
                    str(clients_file),
                    "--mock-workspaces",
                    str(workspaces_file),
                ],
                check=True,
                capture_output=True,
                text=True,
            )
            plan = json.loads(proc.stdout)
            self.assertEqual(plan["mode"], "fresh")
            self.assertEqual(plan["targetWorkspace"], 4)
            self.assertEqual(plan["reusedCount"], 0)
            self.assertEqual(plan["launchCount"], 3)
            self.assertEqual(plan["commands"][0], ["hyprctl", "dispatch", "workspace", "4"])
            exec_cmds = [cmd[3] for cmd in plan["commands"] if len(cmd) >= 4 and cmd[2] == "exec"]
            self.assertTrue(any("ghostty --working-directory=/home/alex/Projects/acme-saas" in c for c in exec_cmds))


if __name__ == "__main__":
    unittest.main()

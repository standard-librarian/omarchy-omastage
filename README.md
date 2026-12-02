<div align="center">

# OmaStage

**Visual project workspace snapshots & session switcher for Hyprland on Omarchy 4.6+**

[![Omarchy 4.6+](https://img.shields.io/badge/Omarchy-4.6%2B-7aa2f7?style=flat-square)](https://omarchy.org)
[![Hyprland](https://img.shields.io/badge/Compositor-Hyprland-89dceb?style=flat-square)](https://hyprland.org)
[![CI](https://img.shields.io/github/actions/workflow/status/standard-librarian/omarchy-omastage/ci.yml?style=flat-square&label=validation)](https://github.com/standard-librarian/omarchy-omastage/actions)
[![License: MIT](https://img.shields.io/badge/License-MIT-a6e3a1?style=flat-square)](LICENSE)

Snapshot any Hyprland workspace — complete with a live `grim` preview thumbnail, normalized launch recipes, and the **actual project directory inside your running terminals** — then jump back or spin it up on a clean workspace with a single keystroke.

<br />

<img src="assets/preview.png" alt="OmaStage overlay showcasing saved Hyprland project workspaces" width="900" />

</div>

---

## Install

```bash
omarchy plugin add https://github.com/standard-librarian/omarchy-omastage.git
omarchy plugin enable standard-librarian.omastage
```

### Recommended Hyprland Keybind

Add this to `~/.config/hypr/bindings.conf` (or your Omarchy Hyprland keybinds file) to summon OmaStage from anywhere with `Super + Shift + S`:

```conf
bindd = SUPER SHIFT, S, OmaStage workspace switcher, exec, omarchy-shell shell toggle standard-librarian.omastage
```

---

## Why OmaStage?

- **Visual Workspace Cards** — Fullscreen Omarchy-native overlay (`OverlayWindow`, `BorderSurface`, `SizedImage`) styled strictly with your active theme's `Commons.Color` and `Style` tokens.
- **Real Terminal CWD Awareness** — Terminal emulators (`ghostty`, `kitty`, `alacritty`, `foot`, `wezterm`) keep their own process CWD at `$HOME`. OmaStage walks `/proc/<pid>/task/*/children` to inspect your active shell/editor (`zsh`, `bash`, `fish`, `nvim`, `tmux`) and captures the real repo directory.
- **Smart vs. Fresh Restore** — Press `Enter` for **Smart Restore** (focuses already-open matching windows and launches only what's missing) or `Shift+Enter` for **Fresh Restore** (opens every app on the next unused Hyprland workspace).
- **Zero Idle CPU** — No background polling timers. Snapshots are enumerated on demand when you open the overlay or invoke IPC.
- **Stdlib-Only Backend** — Pure Python 3 standard library scripts (`scripts/snapshot.py`, `scripts/restore.py`) with `--dry-run` planning and a full `unittest` suite.

---

## Keyboard Cheatsheet

| Key | Action |
| :--- | :--- |
| `←` `→` `↑` `↓` / `H` `J` `K` `L` / `Tab` | Navigate stage cards |
| `Enter` | **Smart Restore** — focus existing workspace/windows & launch missing apps |
| `Shift + Enter` | **Fresh Restore** — launch all stage apps on a clean workspace |
| `S` | Open quick-snapshot drawer to capture the active Hyprland workspace |
| `U` | Update (re-snapshot) the currently selected stage |
| `D` / `Delete` | Delete selected stage (inline 2-step confirmation) |
| `/` or `Ctrl + F` | Focus fuzzy search bar (matches stage name, tag, apps, and project path) |
| `Esc` | Layered dismiss: cancel delete → close drawer → clear filter → close overlay |

---

## Architecture

```text
omarchy-omastage/
├── manifest.json             # Omarchy 4.6 plugin manifest (kinds: overlay + service)
├── Service.qml               # On-demand process runner & IPC target (zero idle timers)
├── Overlay.qml               # Fullscreen Quickshell switcher overlay + quick-create drawer
├── components/
│   └── StageCard.qml         # SizedImage thumbnail, wireframe fallback, app icons, actions
├── scripts/
│   ├── snapshot.py           # Hyprland client capture, /proc CWD walker, grim thumbnails
│   └── restore.py            # Smart/fresh Hyprland dispatcher with --dry-run planner
└── tests/
    ├── test_stage.py         # Unit tests for CWD resolution, launch recipes, restore plans
    └── validate.sh           # Manifest, symlink, Qt 6.12 Color lint, and Python test gate
```

### How Terminal CWD Resolution Works

When you snapshot a workspace containing Ghostty, Kitty, Alacritty, Foot, or WezTerm:

1. `scripts/snapshot.py` queries `hyprctl activeworkspace -j` and `hyprctl clients -j` to gather mapped windows on the active workspace.
2. For each terminal window PID, `resolve_terminal_cwd()` traverses descendant processes via `/proc/<pid>/task/*/children` (falling back to `/proc/*/stat` PPID scans) up to 4 levels deep.
3. Descendant shells and TUIs (`zsh`, `bash`, `fish`, `nu`, `tmux`, `nvim`, `lazygit`, etc.) whose `/proc/<child>/cwd` points to a non-`$HOME` project directory are scored highest, capturing your actual repo path (e.g. `~/Projects/acme-saas`) rather than `$HOME`.
4. `build_launch_command()` emits native working-directory flags per terminal (`ghostty --working-directory=...`, `kitty --directory ...`, `alacritty --working-directory ...`, `foot --working-directory ...`, `wezterm start --cwd ...`) alongside floating window geometry (`float; size W H; move X Y`).
5. Snapshots are stored atomically as human-readable JSON + scaled PNG thumbnails under:

```text
~/.local/state/omarchy/omastage/<slug>/
├── stage.json
└── thumb.png
```

---

## CLI & IPC Control

OmaStage exposes both Quickshell IPC targets and direct CLI scripts:

```bash
# Toggle the overlay via Omarchy shell IPC
omarchy-shell shell toggle standard-librarian.omastage

# Preview a restore plan without touching Hyprland
python3 scripts/restore.py acme-saas-api --mode smart --dry-run

# List saved stages as JSON
python3 scripts/snapshot.py --list
```

---

## Dependencies

| Dependency | Required? | Purpose |
| :--- | :--- | :--- |
| Omarchy 4.6+ / Quickshell | Required | Plugin host & overlay shell |
| Hyprland (`hyprctl`) | Required | Query active workspace/clients and dispatch launches |
| Python 3.10+ | Required | Stdlib-only snapshot & restore scripts |
| `grim` | Optional | Live workspace preview thumbnails (falls back to wireframe cards if absent) |
| `magick` or `ffmpeg` | Optional | Downscales captured thumbnails to `960x540` for fast decode |

---

## Development & Validation

```bash
bash tests/validate.sh
```

Runs `omarchy-plugin-validate` (when available), standalone `jq` schema validation, symlink checks, Qt 6.12 `Commons.Color.*` / `Text.PlainText` QML linting, Python bytecode compilation, and the full `unittest` suite.

---

## Removal

```bash
omarchy plugin disable standard-librarian.omastage
omarchy plugin remove standard-librarian.omastage
# Optional: remove saved snapshots
rm -rf ~/.local/state/omarchy/omastage
```

---

## License

MIT — Copyright (c) 2026 Medhat Mohammed (`standard-librarian`). See [LICENSE](LICENSE).

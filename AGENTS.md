# AGENTS.md

Development contract for omapaste.

> **Product path:** Quattro-native QML plugin. Read [docs/omarchy-plugin.md](docs/omarchy-plugin.md) first. User docs: [README.md](README.md). Marketplace: [docs/omarchy-marketplace.md](docs/omarchy-marketplace.md).

## Fork & local workflow (Lucas's Omarchy PC)

This repository is Lucas's personal fork (`origin`: `LucasMouraFranco/omapaste`, `upstream`: `pkayokay/omapaste`). Lucas uses this plugin daily on the same machine where agents develop it, so keep the live install separate from in-progress work.

- **Canonical `main` checkout:** `/home/lucas/workspace/open-source/omapaste` (must stay clean on `main`).
- **Live plugin symlink:** `~/.config/omarchy/plugins/io.github.pkayokay.omapaste` points to `/home/lucas/workspace/open-source/omapaste` by default.
- **Work in worktrees only:** T3 Code starts every thread in an isolated git worktree. Never edit files or switch branches directly inside `/home/lucas/workspace/open-source/omapaste` while developing.

### Testing without interrupting the user

- **Safe at any time (headless):**
  - `node tests/qml-parity.mjs`
  - `bash tests/qml-shell-parity.sh`
  - `omarchy plugin validate "$(pwd)"` (validate the real worktree directory, not the symlink path)
  - `qs log -n -p "$OMARCHY_PATH/shell" -t 50`
- **Visual and interactive verification:** Test worktree changes on **`hypr-computer`** (the isolated background monitor on workspace 10) using temporary `XDG_STATE_HOME` and `XDG_CONFIG_HOME` paths so Lucas's keyboard, mouse, active workspace, live plugin, and real clipboard history DB are untouched.
- **Show proof of work:** When a change is ready, capture a short video or screenshots from `hypr-computer` demonstrating it working and share them in chat.
- **Ask first before touching the live desktop:** Do not run `omarchy restart shell`, `omarchy-shell shell summon/toggle`, `wtype`, or `wl-copy` against Lucas's live session unless he asks.

### Swapping to try a branch live (when Lucas asks)

When Lucas asks to try a worktree branch live on his desktop, flip the symlink atomically and reload the shell:

```bash
# Swap live plugin to the current worktree
ln -sfn "$(pwd)" ~/.config/omarchy/plugins/io.github.pkayokay.omapaste
omarchy restart shell

# Swap back to canonical main
ln -sfn /home/lucas/workspace/open-source/omapaste ~/.config/omarchy/plugins/io.github.pkayokay.omapaste
omarchy restart shell
```

Always switch the symlink back to `/home/lucas/workspace/open-source/omapaste` when done unless Lucas explicitly asks to leave the test branch active.

### Shipping so this PC always runs latest `main`

1. Push your branch, open a PR against `LucasMouraFranco/omapaste` (`main`), and merge once approved.
2. Update the live install to the newly merged `main`:

```bash
git -C /home/lucas/workspace/open-source/omapaste pull --ff-only
ln -sfn /home/lucas/workspace/open-source/omapaste ~/.config/omarchy/plugins/io.github.pkayokay.omapaste
omarchy restart shell
```

3. When syncing updates from `upstream/main`, merge instead of force-pushing `main` so fast-forward pulls keep working cleanly.

## QML daily loop

```bash
# edit Service.qml Overlay.qml History.js Config.js capture.sh paste.sh history.py
omarchy plugin validate "$(pwd)"
# after .pragma library JS changes:
omarchy restart shell
omarchy-shell shell summon io.github.pkayokay.omapaste '{}'
```

Live plugin checkout (dev):

```bash
ln -sfn "$(pwd)" ~/.config/omarchy/plugins/io.github.pkayokay.omapaste
omarchy plugin enable io.github.pkayokay.omapaste
```

Do **not** `pkill` Omarchy’s stock clipboard watchers.

## Where to change what (QML)

| Task | Files |
| --- | --- |
| Bar layout, keys, search, cards, drag | `Overlay.qml` |
| Clipboard watch / history write | `Service.qml` |
| History helpers (keep, filter, rename, drag/MIME guards) | `History.js` |
| History SQLite list/save | `history.py` |
| Config defaults / parse | `Config.js` |
| Capture from clipboard | `capture.sh` |
| Paste / copy / focus / ignore window | `paste.sh` |
| Manifest | `manifest.json` |

## Runtime files

| Path | What |
| --- | --- |
| `~/.config/omapaste/qml-config.json` | Keep default, caps, paste keys, secret skip |
| `~/.local/state/omapaste/history.sqlite` | Clip history (SQLite) |
| `~/.local/state/omapaste/qml-images/` | Image payloads |
| `~/.config/hypr/bindings.lua` | Optional Super+Shift+V |

## Testing

```bash
node tests/qml-parity.mjs
bash tests/qml-shell-parity.sh
omarchy plugin validate "$(pwd)"
```

When you add behavior, add a test next to it (JS helpers in `History.js` / `Config.js`, shell cases in `tests/qml-shell-parity.sh`).

## Invariants

- **Follow Omarchy theme chrome.** Use `Style.cornerRadius` and `BorderSurface` / `Border.surfaceSpec` so square (`rounding = 0`) and rounded themes both match native Omarchy overlays.
- **Search is 28px.** Opening it replaces History in-place and must not push the card row down.
- **Keep Super+Ctrl+V for Omarchy.**
- **No automatic demo seeding.** Fresh empty history stays empty until real copies happen (demo seeding is strictly opt-in via `OMAPASTE_SEED_DEMO=1`).
- **Copying / dragging sets ignore-hash + ignore-until** so re-copy does not spam history; omapaste image path/URI text is never stored as a clip.
- **Drag unmaps the overlay** so drops reach apps below.

## Style

- Match neighboring QML/JS. Small functions, no speculative helpers.
- Commit messages are one sentence (`Cover core behavior with unit tests.`).
- Do not push unless asked.

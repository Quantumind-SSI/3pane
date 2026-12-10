# ide-three-pane

A three-pane agentic IDE built on tmux, packaged for any macOS or Linux machine.

```
+---------------------+  +---------------------+
|                     |  |  harness A (top)    |
|   editor (nvim)     |  |  e.g. opencode      |
|                     |  +---------------------+
|                     |  |  harness B (bottom) |
|                     |  |  e.g. omp           |
+---------------------+  +---------------------+
```

One code editor on the left, two agent harnesses stacked on the right, in any
git repository. One tmux session per directory. Agents edit files on disk;
the editor pane shows those edits live and can diff any file against git
HEAD.

## What is included

| File | Installs to | Purpose |
| ---- | ----------- | ------- |
| `bin/ide` | `~/.local/bin/ide` | Session launcher. Per-directory tmux sessions, remembers tool choices, interactive `--pick` menu, project discovery under `$HOME`. |
| `bin/ide-focus` | `~/.local/bin/ide-focus` | Jump to a pane by role, number, or tool name. |
| `bin/ide-mouse` | `~/.local/bin/ide-mouse` | Toggle tmux mouse mode. |
| `bin/ide-tools` | `~/.local/bin/ide-tools` | Tool installer for the whole catalog. Installs a harness or editor that is not on the machine yet, preferring vendor installers that need no root. |
| `config/tmux.conf` | `~/.tmux.conf` | Pane borders with titles, mouse support, vim-style pane binds, Alt+hjkl without prefix, base index 1. |
| `config/nvim/init.lua` | `~/.config/nvim/init.lua` | Editor pane: tmux-aware `<C-h/j/k/l>` navigation, live reload of agent edits, `:IdeDiff` review against git HEAD. |
| `opencode/opencode.jsonc` | `~/.config/opencode/opencode.jsonc` | Generated at install time. Cloudflare MCP servers always included; mlx provider only on Apple Silicon; persona-constitution and lummenna MCP servers only when their repositories exist under `$HOME`. |
| `opencode/skills/` | `~/.config/opencode/skills/` | 12 opencode skills (Cloudflare platform, wrangler, agents SDK, durable objects, and more). |
| `opencode/maintenance/compact-event-store.sh` | `~/.config/opencode/maintenance/` | Reclaims disk space in the opencode event store. Verifies integrity and projections before and after; refuses to run while opencode is running. |
| `docs/neovim-guide.md` | `~/.local/share/ide-three-pane/docs/neovim-guide.md` | Complete neovim user guide. Open it inside neovim with `:IdeGuide`. || `extras/mlx/` | opt-in, see below | `mlx-serve` (local OpenAI-compatible inference server), `mlx-bench`, and the detokenizer fix helpers. Apple Silicon + MLX only. |

## Install

Clone and run the installer (recommended):

```sh
git clone https://github.com/QuantumindSSI/ide-three-pane.git
cd ide-three-pane
./install.sh
```

Or without cloning:

```sh
curl -fsSL https://github.com/QuantumindSSI/ide-three-pane/archive/refs/heads/main.tar.gz | tar -xz -C /tmp && bash /tmp/ide-three-pane-main/install.sh
```

The installer is idempotent. Files that would be overwritten and differ from
the packaged version are backed up to
`${XDG_DATA_HOME:-~/.local/share}/ide-three-pane/backups/<timestamp>/`.

### Options

| Flag | Effect |
| ---- | ------ |
| `--bin-dir DIR` | Install the bin scripts into DIR (default `~/.local/bin`). |
| `--with-mlx` | Also install the mlx extras. Requires an MLX venv at `~/.local/share/mlx-server/.venv` and an mlx-community model to be useful. |
| `--no-opencode` | Skip the opencode config, skills, and maintenance scripts. |
| `--no-nvim` | Skip the nvim config and the user guide. |
| `--no-tmux` | Skip the tmux config. |
| `--no-path` | Never touch any shell rc file. |
| `--no-pick` | Skip the interactive pane selection; flags still apply. |
| `--no-install-tools` | Never install a missing harness or editor; report the gap with the manual install command instead. |
| `--install-tools` | Install missing tools automatically (the default). |
| `--editor SPEC` | Default for the left pane, written to `~/.config/ide/config`. |
| `--top SPEC` | Default for the top-right pane. |
| `--bottom SPEC` | Default for the bottom-right pane. |

The installer appends `~/.local/bin` to your PATH (zsh: `~/.zshrc`, bash:
`~/.bashrc`) only when it is missing, using a marked block you can delete.
tmux, and any pane tool that is not installed yet, are installed during
setup (see "Installing harnesses and editors" below); `--no-install-tools`
turns that off, and anything still missing then only produces a warning
with an install hint, never a failure.

### Pane defaults: harness and editor detection

The installer detects which agent harnesses and editors are installed
(opencode, omp, hermes, claude, codex, gemini, aider, crush, goose; nvim,
vim, helix, emacs, nano, micro), reports them, and asks which to use for the
three panes. The choices are written to `~/.config/ide/config` as defaults
the `ide` launcher reads on every start.

- Interactive (terminal) installs prompt per pane: editor left, harness A
  top right, harness B bottom right. Entries that are not installed are
  marked, and picking one installs it on the spot; `c` enters a custom
  command such as `aider --model sonnet`; Enter keeps the current default.
- Non-interactive installs (piped, CI) skip the prompts, install the
  builtin defaults for the slots nothing selected (`nvim` / `opencode` /
  `omp`), and honour flags when they are given:
  `--editor nvim --top opencode --bottom hermes`.
- `--no-pick` skips the prompts in an interactive run too; explicit flags
  are still honoured.

After installing: restart any running opencode so it reads the new config,
then `tmux source-file ~/.tmux.conf`, then open a project with `ide [dir]`.

## Installing harnesses and editors

Every tool the panes can use is installed by `ide-tools`, which the
installer ships and the `ide` launcher calls on demand. A pane tool you
request but that is missing gets installed during setup, so the first
session starts with working panes. `tmux` is always ensured, because the
launcher cannot run without it.

```sh
ide-tools list              # every catalog entry with its state
ide-tools missing           # only what is not installed
ide-tools plan crush        # the install command that would run
ide-tools ensure crush      # install crush if it is missing
ide-tools install crush     # (re)install even when present
ide-tools which hx          # resolve an alias to a binary path
```

`ensure` prints the binary path it resolved, one line per tool. Vendor
installers that need no root come first wherever the tool documents one;
Homebrew, npm, pipx, and the system package managers (apt, dnf, pacman,
apk, with sudo) are the fallbacks. The exact command each tool would run
is always visible up front with `ide-tools plan NAME`, and
`IDE_TOOLS_DRY_RUN=1` prints the plans without running anything.
`IDE_TOOLS_METHOD=npm` forces a method when the entry offers one.

| Tool | First choice | Alternatives |
| ---- | ------------ | ------------ |
| opencode | `curl -fsSL https://opencode.ai/install \| bash` | `brew install anomalyco/tap/opencode`, `npm i -g opencode-ai` |
| omp | `curl -fsSL https://omp.sh/install \| sh` | `brew install can1357/tap/omp` |
| hermes | `curl -fsSL https://hermes-agent.nousresearch.com/install.sh \| bash -s -- --skip-browser` | |
| claude | `curl -fsSL https://claude.ai/install.sh \| bash` | `brew install --cask claude-code`, `npm i -g @anthropic-ai/claude-code` |
| codex | `curl -fsSL https://chatgpt.com/codex/install.sh \| CODEX_NON_INTERACTIVE=1 sh` | `brew install --cask codex`, `npm i -g @openai/codex` |
| gemini | `npm i -g @google/gemini-cli` | `brew install gemini-cli` |
| aider | `curl -LsSf https://aider.chat/install.sh \| sh` | `pipx install aider-chat` |
| crush | `npm i -g @charmland/crush` | `brew install charmbracelet/tap/crush` |
| goose | `curl -fsSL https://github.com/aaif-goose/goose/releases/download/stable/download_cli.sh \| CONFIGURE=false bash` | `brew install block-goose-cli` |
| nvim, vim, helix (hx), emacs, nano, micro | System package manager (`brew`, `apt`, `dnf`, `pacman`, `apk`); micro also has `curl https://get.micro.run \| bash` | |

The opencode installer URL installs OpenCode 1, which is the line the
generated `~/.config/opencode/opencode.jsonc` targets; for OpenCode 2 use
`IDE_TOOLS_METHOD=npm ide-tools install opencode` with the `@opencode/cli`
package, or point the recipe at `https://opencode.ai/v2/install`. gemini-cli
now serves enterprise Gemini Code Assist licences (the free tier moved to
Antigravity CLI in June 2026).

To opt out entirely, pass `--no-install-tools` to the installer or to the
`ide` launcher: a missing tool is then reported with its install command
instead of being fetched.

## Usage

```sh
ide [dir]                # open the 3-pane session (remembered/default tools)
ide --pick [dir]         # choose editor + 2 harnesses interactively, remember
ide --editor SPEC --top SPEC --bottom SPEC [dir]
ide --forget [dir]       # forget remembered tools for a directory
ide --tools              # list known editors and harnesses
ide --list               # list every git repo discovered under ~
ide --no-install-tools   # never install a missing tool; report it instead
```

A SPEC is a catalog name (`nvim`, `hx`, `opencode`, `omp`, `claude`,
`codex`, `aider`, ...) or a full command such as `"aider --model sonnet"`.
Only terminal programs run inside a pane. A SPEC naming a tool that is not
installed yet is installed with `ide-tools` first, unless
`--no-install-tools` is given.

### Keys

| Key | Action |
| --- | ------ |
| mouse click | Focus any pane |
| `Ctrl-b` then `h/j/k/l` | Move focus directionally |
| `Ctrl-b` then `N` / `E` / `O` | Jump to editor / harness A / harness B |
| `Ctrl-b` then `m` | Toggle mouse mode |
| `Alt-h/j/k/l` | Same moves without prefix (macOS Terminal: enable "Use Option as Meta") |
| `ide-focus <tool\|1\|2\|3\|next>` | Jump from a shell or via `:!ide-focus opencode` in nvim |

### nvim extras

| Command | Action |
| ------- | ------ |
| `:IdeDiff` | Side-by-side diff of the current file against git HEAD |
| `:IdeDiffOff` | Close the diff view |
| `:IdeEditor` / `:IdeTop` / `:IdeBottom` | Jump to the other panes |
| `:IdeGuide` | Open the bundled neovim user guide |
| `-` | Back out of a file into the directory listing |

Agent edits are re-read every second and on every pane re-entry, buffer
switch, or typing pause. Unsaved local edits are never clobbered.

## The neovim guide

`docs/neovim-guide.md` is a complete neovim user guide: the survival card,
every mode, motions, operators and text objects, search and replace with
regular expressions, undo, buffers, windows, tabs, visual mode, registers,
marks, the netrw file explorer, this setup's keys and commands, the
agent-edit review workflow, cross-file search, and the help system. The
installer puts it at
`~/.local/share/ide-three-pane/docs/neovim-guide.md`, and neovim opens it
with `:IdeGuide`.

## Machine-specific notes

- **opencode.jsonc is generated, not copied.** The installer includes the
  cloudflare and cloudflare-docs MCP servers always, the mlx provider only on
  Apple Silicon, and the persona-constitution and lummenna MCP servers only
  when `$HOME/mcp-servers/CTO-MCP` and `$HOME/lummenna` (each with a `.venv`)
  exist. Skipped blocks are reported during install; clone the repositories
  and re-run to enable them.
- **mlx extras** assume a venv at `~/.local/share/mlx-server/.venv` with
  `mlx-lm` installed, an mlx-community model under `~/.lmstudio/models`, and
  16GB or more of unified memory for 7B 4-bit models.
- **Skills** are copied as-is into `~/.config/opencode/skills/` and are
  picked up by opencode on its next start.

## Verify

```sh
./test.sh
```

Runs syntax checks, shellcheck, a full install into a temporary HOME, file
presence and permission checks, JSON validation of the generated config, an
`ide --tools` smoke test, ide-tools checks (list, plan, dry run, ensure
no-op, unknown-name rejection, and the `--no-install-tools` refusal), an
idempotency check, and an em dash scan. Exits 0 only when every check
passes.

`./e2e.sh` goes further: it installs into a throwaway HOME, launches a real
three-pane tmux session under `expect`, drives nvim (`:IdeDiff`,
`:IdeDiffOff`, autoread), `ide-focus`, `ide-mouse`, the remembered-tools
memory, and the ide-tools dry-run paths. Requires tmux, nvim, expect and
git.

## Uninstall

Remove the installed files: `~/.local/bin/ide`, `~/.local/bin/ide-focus`,
`~/.local/bin/ide-mouse`, `~/.local/bin/ide-tools`, `~/.tmux.conf`,
`~/.config/nvim/init.lua`, `~/.config/opencode/`, and the PATH block in
your shell rc. Restored previous versions are in the backup directory the
installer printed. Tools installed by `ide-tools` stay on the machine;
remove them with `ide-tools list` as a guide and your package manager.

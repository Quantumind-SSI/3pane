#!/bin/bash
#
# install.sh: install the three-pane agentic IDE on any machine.
#
# Installs:
#   bin/ide, ide-focus, ide-mouse   -> $BIN_DIR        (default ~/.local/bin)
#   bin/ide-tools                   -> $BIN_DIR
#   config/tmux.conf                -> ~/.tmux.conf
#   config/nvim/init.lua            -> ~/.config/nvim/init.lua
#   docs/neovim-guide.md            -> ~/.local/share/ide-three-pane/docs/
#   opencode/                       -> ~/.config/opencode/
#     opencode.jsonc is generated here, with machine-specific MCP and
#     provider blocks included only when their prerequisites exist.
#     skills/ and maintenance/ are copied as-is.
#
# Harness detection: installed agent harnesses (opencode, omp, hermes,
# claude, codex, gemini, aider, crush, goose) and editors (nvim, vim, helix,
# emacs, nano, micro) are detected, reported, and offered for the three
# panes. Interactive runs ask which to use and write the choices to
# ~/.config/ide/config as defaults for the ide launcher; non-interactive
# runs honour --editor/--top/--bottom and otherwise install the builtin
# defaults for the slots nothing selected (nvim / opencode / omp).
#
# Tool installation: nothing is left for the user to install by hand.
# bin/ide-tools ships first and then installs every prerequisite this
# project needs: the system tools (curl, git, tmux, and the optional
# fzf, expect, shellcheck) and, the moment a pane choice is made, the
# pane tool itself plus any runtime it needs. A Node-based harness gets
# Node.js bootstrapped into ~/.local first, a pipx-based one gets Python
# and pipx, and a tool that only ships a package-manager formula gets
# Homebrew, which installs itself when it is missing. Recipes prefer
# vendor installers that need no root (curl | bash) and fall back to
# Homebrew, npm, pipx, or a system package manager, and a recipe that
# fails is followed by the next one. tmux is always ensured because the
# launcher cannot run without it. Pass --no-install-tools to report
# every gap with its manual install command instead of fetching
# anything.
#
# Options:
#   --bin-dir DIR   install the bin scripts into DIR (default ~/.local/bin)
#   --with-mlx      also install the mlx extras (mlx-serve, mlx-bench and the
#                   detokenizer fix helpers). Apple Silicon + MLX only.
#   --no-opencode   skip the opencode config, skills and maintenance scripts
#   --no-nvim       skip the nvim config
#   --no-tmux       skip the tmux config
#   --no-path       never touch any shell rc file
#   --no-pick       skip the interactive pane selection (flags still apply)
#   --no-install-tools  never install a missing harness or editor; report
#                   the gap with the manual install command instead
#   --install-tools install missing tools automatically (the default)
#   --editor SPEC   default for the left pane, e.g. "nvim" or "hx ."
#   --top SPEC      default for the top-right pane, e.g. "opencode"
#   --bottom SPEC   default for the bottom-right pane, e.g. "hermes"
#   -h | --help     this message
#
# Existing files that differ are backed up to
#   ${XDG_DATA_HOME:-~/.local/share}/ide-three-pane/backups/<timestamp>/
# before anything is overwritten. The installer is idempotent: re-running it
# skips files that are already identical.

set -eu

BIN_DIR="$HOME/.local/bin"
WITH_MLX=0
DO_OPENCODE=1
DO_NVIM=1
DO_TMUX=1
DO_PATH=1
DO_PICK=1
INSTALL_TOOLS=1
EDITOR_SPEC=""
TOP_SPEC=""
BOTTOM_SPEC=""
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/ide-three-pane/backups/$STAMP"

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd -P)"
OPENCODE_DIR="$HOME/.config/opencode"
NVIM_DIR="$HOME/.config/nvim"
GUIDE_DIR="$HOME/.local/share/ide-three-pane/docs"
IDE_CONFIG_DIR="$HOME/.config/ide"
IDE_CONFIG_FILE="$IDE_CONFIG_DIR/config"
TMP_JSON=""

usage() {
  awk 'NR > 1 { if (/^set -eu$/) exit; sub(/^# ?/, ""); print }' "$0"
}

cleanup() {
  if [ -n "$TMP_JSON" ] && [ -f "$TMP_JSON" ]; then
    rm -f "$TMP_JSON"
  fi
}
trap cleanup EXIT

# ---------------------------------------------------------------- utilities

# JSON string escape for paths interpolated into the generated config.
json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# install_file SRC DST MODE: copy SRC to DST, backing up a differing DST.
# MODE is a chmod argument or empty for "leave as the source mode".
install_file() {
  local src="$1" dst="$2" mode="$3" name
  if [ ! -f "$src" ]; then
    echo "install: source missing: $src" >&2
    return 1
  fi
  mkdir -p "$(dirname "$dst")"
  if [ -f "$dst" ]; then
    if cmp -s "$src" "$dst"; then
      if [ -n "$mode" ]; then
        chmod "$mode" "$dst"
      fi
      echo "install: up to date: $dst"
      return 0
    fi
    name=$(printf '%s' "$dst" | sed 's|^/||; s|/|_|g')
    mkdir -p "$BACKUP_DIR"
    cp "$dst" "$BACKUP_DIR/$name"
    cp "$src" "$dst"
    if [ -n "$mode" ]; then
      chmod "$mode" "$dst"
    fi
    echo "install: updated $dst (previous copy: $BACKUP_DIR/$name)"
    return 0
  fi
  cp "$src" "$dst"
  if [ -n "$mode" ]; then
    chmod "$mode" "$dst"
  fi
  echo "install: installed $dst"
}

# copy_tree SRC_PARENT NAME DST: merge directory NAME from SRC_PARENT into
# DST. A tar pipe overwrites file contents in place and never nests, unlike
# cp -R when the destination directory already exists.
copy_tree() {
  local src_parent="$1" name="$2" dst="$3"
  if [ ! -d "$src_parent/$name" ]; then
    echo "install: source missing: $src_parent/$name" >&2
    return 1
  fi
  mkdir -p "$dst"
  (cd "$src_parent" && tar cf - "$name") | (cd "$dst" && tar xf -)
  echo "install: merged $src_parent/$name into $dst/$name"
}

warn_missing() {
  local bin="$1" hint="$2"
  if ! command -v "$bin" >/dev/null 2>&1; then
    echo "install: WARNING: $bin not found. $hint" >&2
  fi
}

# system_tool_hint TOOL: the manual install command reported when a
# system prerequisite is missing and tools may not be fetched.
system_tool_hint() {
  case "$1" in
    tmux)
      echo "the ide launcher cannot run without it (macOS: brew install tmux; Debian/Ubuntu: sudo apt install tmux)"
      ;;
    git)
      echo "the launcher finds git projects and diffs files with it (macOS: brew install git; Debian/Ubuntu: sudo apt install git)"
      ;;
    curl)
      echo "every vendor installer below downloads with it (macOS: brew install curl; Debian/Ubuntu: sudo apt install curl)"
      ;;
    fzf)
      echo "optional: the project picker falls back to a numbered menu without it (macOS: brew install fzf; Debian/Ubuntu: sudo apt install fzf)"
      ;;
    expect)
      echo "optional: ./e2e.sh drives the interactive tests with it (macOS: it ships with the system; Debian/Ubuntu: sudo apt install expect)"
      ;;
    shellcheck)
      echo "optional: ./test.sh lints the scripts with it (macOS: brew install shellcheck; Debian/Ubuntu: sudo apt install shellcheck)"
      ;;
    *)
      echo "install $1 with your package manager"
      ;;
  esac
}

# system_tools: the prerequisites this project needs on every machine.
system_tools() {
  printf '%s\n' \
    'curl|curl' \
    'git|git' \
    'tmux|tmux' \
    'fzf|fzf' \
    'expect|expect' \
    'shellcheck|shellcheck'
}

# ensure_system_tools: install every system prerequisite with ide-tools
# before any pane choice is made, so the pane installs that follow can
# download with curl, the launcher can find git projects, and tmux can
# start a session at all. The three hard requirements are handled
# first; the optional three are installed when a recipe exists and only
# ever produce a warning when they cannot be.
ensure_system_tools() {
  local tool
  for tool in curl git tmux; do
    if command -v "$tool" >/dev/null 2>&1; then
      continue
    fi
    if [ "$INSTALL_TOOLS" -eq 1 ]; then
      ensure_tool system "$tool" "$tool" || :
    else
      warn_missing "$tool" "$(system_tool_hint "$tool")"
    fi
  done
  for tool in fzf expect shellcheck; do
    if command -v "$tool" >/dev/null 2>&1; then
      continue
    fi
    if [ "$INSTALL_TOOLS" -eq 1 ]; then
      ensure_tool system "$tool" "$tool" || :
    else
      warn_missing "$tool" "optional: $(system_tool_hint "$tool")"
    fi
  done
  echo "install: system prerequisites ready: $(ready_harnesses "$(system_tools)")"
  return 0
}

# ensure_tool KIND NAME BIN: make sure BIN is usable. A tool that is not
# installed yet is installed with ide-tools (unless --no-install-tools
# was given), and the install directory is prepended to PATH so the
# rest of this run can find the binary. Returns 1 when the tool is
# still missing afterwards.
ensure_tool() {
  local kind="$1" name="$2" bin="$3" path dir
  if command -v "$bin" >/dev/null 2>&1; then
    return 0
  fi
  if [ "$INSTALL_TOOLS" -eq 1 ] && [ -x "$BIN_DIR/ide-tools" ] \
    && "$BIN_DIR/ide-tools" known "$name" >/dev/null 2>&1; then
    echo "install: $name is not installed; installing it now with ide-tools." >&2
    if path=$("$BIN_DIR/ide-tools" ensure "$name" | tail -n 1) && [ -n "$path" ]; then
      dir=$(dirname "$path")
      case ":$PATH:" in
        *":$dir:"*) ;;
        *) PATH="$dir:$PATH"; export PATH ;;
      esac
      return 0
    fi
    echo "install: ide-tools could not install $name." >&2
    return 1
  fi
  echo "install: $kind '$name' needs '$bin', which is not installed." >&2
  if [ -x "$BIN_DIR/ide-tools" ]; then
    if "$BIN_DIR/ide-tools" known "$name" >/dev/null 2>&1; then
      echo "install: install it with: ide-tools install $name" >&2
    else
      echo "install: '$name' is not in the ide-tools catalog; run 'ide-tools list'." >&2
    fi
  fi
  return 1
}

# ide config helpers: set_ide_config writes a line; config_get reads one.
config_get() {
  [ -f "$IDE_CONFIG_FILE" ] || return 0
  awk -F= -v k="$1" '$1 == k { v=$0; sub(/^[^=]*=/, "", v); print v; exit }' \
    "$IDE_CONFIG_FILE"
}

# add_to_path BIN_DIR: append a guarded PATH entry to the shell rc when
# BIN_DIR is not already on PATH. Unknown shells get a manual instruction.
add_to_path() {
  local bin_dir="$1" rc
  case ":$PATH:" in
    *":$bin_dir:"*)
      echo "install: $bin_dir is already on PATH"
      return 0
      ;;
  esac
  case "${SHELL##*/}" in
    zsh) rc="$HOME/.zshrc" ;;
    bash) rc="$HOME/.bashrc" ;;
    *)
      echo "install: add $bin_dir to your PATH manually (unrecognised shell: ${SHELL:-unset})" >&2
      return 0
      ;;
  esac
  if [ -f "$rc" ] && grep -q "added by ide-three-pane installer" "$rc" 2>/dev/null; then
    echo "install: $rc already has the installer PATH entry"
    return 0
  fi
  printf '\n# added by ide-three-pane installer\nexport PATH="%s:$PATH"\n' "$bin_dir" >> "$rc"
  echo "install: appended PATH entry to $rc (open a new shell to pick it up)"
}

# ------------------------------------------------- harness and editor menus

editors() {
  printf '%s\n' \
    'nvim|nvim .' \
    'vim|vim .' \
    'helix|hx .' \
    'emacs|emacs -nw .' \
    'nano|nano .' \
    'micro|micro .'
}

harnesses() {
  printf '%s\n' \
    'opencode|opencode' \
    'omp|omp' \
    'hermes|hermes' \
    'claude|claude' \
    'codex|codex' \
    'gemini|gemini' \
    'aider|aider' \
    'crush|crush' \
    'goose|goose'
}

# resolve_spec SPEC editor|harness: fail unless SPEC is a catalog name or
# a command whose binary exists. A missing catalog tool is installed on
# the spot with ide-tools unless --no-install-tools was given.
resolve_spec() {
  local spec="$1" kind="$2" catalog line base
  if [ "$kind" = editor ]; then catalog=$(editors); else catalog=$(harnesses); fi
  line=$(printf '%s\n' "$catalog" | awk -F'|' -v s="$spec" '$1 == s { print; exit }')
  if [ -n "$line" ]; then
    base=$(printf '%s' "$line" | cut -d'|' -f2- | awk '{ print $1 }')
    ensure_tool "$kind" "$spec" "$base" || return 1
    return 0
  fi
  base=$(printf '%s' "$spec" | awk '{ print $1 }')
  if [ -z "$base" ]; then
    echo "install: empty $kind command." >&2
    return 1
  fi
  ensure_tool "$kind" "$base" "$base" || return 1
}

# ready_harnesses NAME...: print the catalog entries whose binary exists.
ready_harnesses() {
  local catalog="$1" line name cmd base
  printf '%s\n' "$catalog" | while IFS='|' read -r name cmd; do
    [ -n "$name" ] || continue
    base=$(printf '%s' "$cmd" | awk '{ print $1 }')
    if command -v "$base" >/dev/null 2>&1; then
      printf '%s ' "$name"
    fi
  done
}

# ensure_default_spec KIND SPEC: install the tool behind a kept default.
# SPEC is a catalog name or a custom command; a failure is reported by
# the caller instead of aborting the prompts, because Enter means "keep
# what is there", not "I vouch for this tool".
ensure_default_spec() {
  local kind="$1" spec="$2" catalog line name base
  if [ "$kind" = editor ]; then catalog=$(editors); else catalog=$(harnesses); fi
  line=$(printf '%s\n' "$catalog" | awk -F'|' -v s="$spec" '$1 == s { print; exit }')
  if [ -n "$line" ]; then
    name=$(printf '%s' "$line" | cut -d'|' -f1)
    base=$(printf '%s' "$line" | cut -d'|' -f2- | awk '{ print $1 }')
  else
    name="$spec"
    base=$(printf '%s' "$spec" | awk '{ print $1 }')
  fi
  if [ -z "$base" ]; then
    return 0
  fi
  ensure_tool "$kind" "$name" "$base"
}

# prompt_slot KIND TITLE DEFAULT_SPEC: interactive menu over the catalog.
# Installed tools are marked; a pick of a missing tool is installed on
# the spot unless --no-install-tools was given. Prints the chosen SPEC
# (catalog name or custom command) on stdout. Enter keeps the default,
# installing it when it is not on the machine yet; c) enters a custom
# command; EOF returns 2 (cancel).
prompt_slot() {
  local kind="$1" title="$2" default_spec="$3"
  local catalog line name cmd base i ans count
  if [ "$kind" = editor ]; then catalog=$(editors); else catalog=$(harnesses); fi
  echo "" >&2
  echo "$title (current default: ${default_spec:-none}):" >&2
  i=0
  while IFS='|' read -r name cmd; do
    [ -n "$name" ] || continue
    i=$((i + 1))
    base=$(printf '%s' "$cmd" | awk '{ print $1 }')
    if command -v "$base" >/dev/null 2>&1; then
      printf '  %2d  %-9s %-16s installed\n' "$i" "$name" "$cmd" >&2
    else
      printf '  %2d  %-9s %-16s not installed\n' "$i" "$name" "$cmd" >&2
    fi
  done <<EOF
$catalog
EOF
  printf '  c) custom command\n' >&2
  printf 'choice [number, c, or Enter for %s]> ' "${default_spec:-nothing}" >&2
  read -r ans || return 2
  case "$ans" in
    '')
      ensure_default_spec "$kind" "$default_spec" || \
        echo "install: keeping default $default_spec, which is not installed." >&2
      printf '%s\n' "$default_spec"
      return 0
      ;;
    c | C)
      printf 'command> ' >&2
      read -r ans || return 2
      base=$(printf '%s' "$ans" | awk '{ print $1 }')
      if [ -z "$base" ]; then
        echo "install: empty command." >&2
        return 1
      fi
      ensure_tool "$kind" "$base" "$base" || return 1
      printf '%s\n' "$ans"
      return 0
      ;;
    *[!0-9]*)
      echo "install: answer with a number, c, or Enter." >&2
      return 1
      ;;
  esac
  count=$(printf '%s\n' "$catalog" | grep -c .)
  if [ "$ans" -lt 1 ] || [ "$ans" -gt "$count" ]; then
    echo "install: no entry $ans (1 to $count)." >&2
    return 1
  fi
  line=$(printf '%s\n' "$catalog" | sed -n "${ans}p")
  base=$(printf '%s' "$line" | cut -d'|' -f2- | awk '{ print $1 }')
  if ! command -v "$base" >/dev/null 2>&1; then
    if ! ensure_tool "$kind" "$(printf '%s' "$line" | cut -d'|' -f1)" "$base"; then
      echo "install: pick an installed tool, or re-run without --no-install-tools." >&2
      return 1
    fi
  fi
  printf '%s\n' "$(printf '%s' "$line" | cut -d'|' -f1)"
}

# set_ide_config KEY VALUE: store a pane default in the ide launcher's
# global config, preserving every other line already there. The ide launcher
# precedence is: flag > env > this file > builtins.
set_ide_config() {
  local key="$1" value="$2" tmp
  mkdir -p "$IDE_CONFIG_DIR"
  tmp="$IDE_CONFIG_DIR/.config.tmp.$$"
  if [ -f "$IDE_CONFIG_FILE" ]; then
    awk -F= -v k="$key" '$1 != k' "$IDE_CONFIG_FILE" > "$tmp"
  else
    : > "$tmp"
  fi
  printf '%s=%s\n' "$key" "$value" >> "$tmp"
  mv "$tmp" "$IDE_CONFIG_FILE"
  echo "install: pane default $key=$value written to $IDE_CONFIG_FILE"
}

# choose_defaults: detect installed tools, report them, then honour flags or
# prompt per pane (only when stdin is a terminal and --no-pick was not
# given). Returns 2 when the user cancelled mid-prompt.
choose_defaults() {
  local spec status
  echo "install: installed harnesses detected: $(ready_harnesses "$(harnesses)")"
  if [ -n "$EDITOR_SPEC" ]; then
    resolve_spec "$EDITOR_SPEC" editor || return 1
    set_ide_config "EDITOR" "$EDITOR_SPEC"
  elif [ "$DO_PICK" -eq 1 ] && [ -t 0 ]; then
    spec=$(prompt_slot editor "editor for the left pane" "nvim") || return "$?"
    if [ -n "$spec" ]; then
      set_ide_config "EDITOR" "$spec"
    fi
  fi
  if [ -n "$TOP_SPEC" ]; then
    resolve_spec "$TOP_SPEC" harness || return 1
    set_ide_config "TOP" "$TOP_SPEC"
  elif [ "$DO_PICK" -eq 1 ] && [ -t 0 ]; then
    spec=$(prompt_slot harness "harness A for the top-right pane" "opencode") || return "$?"
    if [ -n "$spec" ]; then
      set_ide_config "TOP" "$spec"
    fi
  fi
  if [ -n "$BOTTOM_SPEC" ]; then
    resolve_spec "$BOTTOM_SPEC" harness || return 1
    set_ide_config "BOTTOM" "$BOTTOM_SPEC"
  elif [ "$DO_PICK" -eq 1 ] && [ -t 0 ]; then
    spec=$(prompt_slot harness "harness B for the bottom-right pane" "omp") || return "$?"
    if [ -n "$spec" ]; then
      set_ide_config "BOTTOM" "$spec"
    fi
  fi
}

# ensure_pane_defaults: a non-interactive install with no flags leaves
# every slot unset, so the ide launcher falls back to its builtins
# (nvim / opencode / omp). Make sure those defaults exist on a machine
# where nothing was chosen, so the first "ide" run has working panes.
ensure_pane_defaults() {
  local key name bin
  for key in EDITOR TOP BOTTOM; do
    if [ -n "$(config_get "$key")" ]; then
      continue
    fi
    case "$key" in
      EDITOR) name=nvim; bin=nvim ;;
      TOP) name=opencode; bin=opencode ;;
      BOTTOM) name=omp; bin=omp ;;
    esac
    ensure_tool "default" "$name" "$bin" || :
  done
  return 0
}

# ------------------------------------------------- opencode config assembly

# write_opencode_config OUT: assemble opencode.jsonc. Every machine-specific
# block is included only when its prerequisite exists, so the generated file
# is valid on any machine. Optional blocks are always emitted with a leading
# comma, which is safe because the entries before them are unconditional.
write_opencode_config() {
  local out="$1" home
  home="$(json_escape "$HOME")"
  {
    printf '{\n'
    printf '  "$schema": "https://opencode.ai/config.json"'

    if [ -f "$HOME/mcp-servers/CTO-MCP/persona_constitution/data/DIRECTIVES.md" ]; then
      printf ',\n  "instructions": [\n    "%s"\n  ]' \
        "$home/mcp-servers/CTO-MCP/persona_constitution/data/DIRECTIVES.md"
      echo "install: opencode: instructions block included (persona constitution found)" >&2
    else
      echo "install: opencode: instructions block skipped (no persona constitution under ~/mcp-servers/CTO-MCP)" >&2
    fi

    if [ "$(uname -s)" = "Darwin" ] && [ "$(uname -m)" = "arm64" ]; then
      printf ',\n  "provider": {\n    "mlx": {\n      "npm": "@ai-sdk/openai-compatible",\n      "name": "MLX (local)",\n      "options": {\n        "baseURL": "http://127.0.0.1:8080/v1"\n      },\n      "models": {\n        "%s": {\n          "name": "Qwen2.5-Coder-7B MLX 4bit (local)",\n          "limit": { "context": 32768, "output": 8192 },\n          "modalities": { "input": ["text"], "output": ["text"] },\n          "tool_call": true\n        }\n      }\n    }\n  }' \
        "$home/.lmstudio/models/mlx-community/Qwen2.5-Coder-7B-Instruct-4bit"
      echo "install: opencode: mlx provider included (Apple Silicon)" >&2
    else
      echo "install: opencode: mlx provider skipped (not Apple Silicon)" >&2
    fi

    printf ',\n  "mcp": {\n'
    printf '    "cloudflare": {\n      "type": "remote",\n      "url": "https://mcp.cloudflare.com/mcp",\n      "enabled": true,\n      "oauth": {},\n      "timeout": 15000\n    },\n'
    printf '    "cloudflare-docs": {\n      "type": "remote",\n      "url": "https://docs.mcp.cloudflare.com/mcp",\n      "enabled": true,\n      "oauth": false,\n      "timeout": 15000\n    }'

    if [ -x "$HOME/mcp-servers/CTO-MCP/.venv/bin/python" ] && [ -f "$HOME/mcp-servers/CTO-MCP/persona_constitution/server.py" ]; then
      printf ',\n    "persona-constitution": {\n      "type": "local",\n      "command": [\n        "%s",\n        "%s"\n      ],\n      "enabled": true,\n      "timeout": 15000\n    }' \
        "$home/mcp-servers/CTO-MCP/.venv/bin/python" \
        "$home/mcp-servers/CTO-MCP/persona_constitution/server.py"
      echo "install: opencode: persona-constitution MCP included" >&2
    else
      echo "install: opencode: persona-constitution MCP skipped (clone CTO-MCP to ~/mcp-servers/CTO-MCP and create its .venv to enable)" >&2
    fi

    if [ -x "$HOME/lummenna/.venv/bin/python" ]; then
      printf ',\n    "lummenna": {\n      "type": "local",\n      "command": [\n        "%s",\n        "-m",\n        "lummenna.integrations.mcp_server"\n      ],\n      "cwd": "%s",\n      "enabled": true,\n      "timeout": 60000,\n      "environment": {\n        "LUMMENNA_DEVICE": "generic",\n        "LUMMENNA_STORE_PATH": "%s",\n        "LUMMENNA_MODEL_PATH": "%s",\n        "PYTHONDONTWRITEBYTECODE": "1"\n      }\n    }' \
        "$home/lummenna/.venv/bin/python" \
        "$home/lummenna" \
        "$home/lummenna/.lummenna/store" \
        "$home/lummenna/.lummenna/models"
      echo "install: opencode: lummenna MCP included" >&2
    else
      echo "install: opencode: lummenna MCP skipped (clone lummenna to ~/lummenna and create its .venv to enable)" >&2
    fi

    printf '\n  }\n}\n'
  } > "$out"
}

# --------------------------------------------------------------------- main

main() {
  local status
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h | --help)
        usage
        return 0
        ;;
      --bin-dir)
        [ "$#" -ge 2 ] || { echo "install: --bin-dir needs a value." >&2; return 1; }
        BIN_DIR="$2"
        shift
        ;;
      --bin-dir=*)
        BIN_DIR="${1#--bin-dir=}"
        ;;
      --with-mlx) WITH_MLX=1 ;;
      --no-opencode) DO_OPENCODE=0 ;;
      --no-nvim) DO_NVIM=0 ;;
      --no-tmux) DO_TMUX=0 ;;
      --no-path) DO_PATH=0 ;;
      --no-pick) DO_PICK=0 ;;
      --no-install-tools) INSTALL_TOOLS=0 ;;
      --install-tools) INSTALL_TOOLS=1 ;;
      --editor)
        [ "$#" -ge 2 ] || { echo "install: --editor needs a value." >&2; return 1; }
        EDITOR_SPEC="$2"
        shift
        ;;
      --editor=*)
        EDITOR_SPEC="${1#--editor=}"
        ;;
      --top)
        [ "$#" -ge 2 ] || { echo "install: --top needs a value." >&2; return 1; }
        TOP_SPEC="$2"
        shift
        ;;
      --top=*)
        TOP_SPEC="${1#--top=}"
        ;;
      --bottom)
        [ "$#" -ge 2 ] || { echo "install: --bottom needs a value." >&2; return 1; }
        BOTTOM_SPEC="$2"
        shift
        ;;
      --bottom=*)
        BOTTOM_SPEC="${1#--bottom=}"
        ;;
      *)
        echo "install: unknown option $1" >&2
        usage >&2
        return 1
        ;;
    esac
    shift
  done

  BIN_DIR="${BIN_DIR%/}"
  for required in bin config opencode; do
    if [ ! -d "$SOURCE_DIR/$required" ]; then
      echo "install: run this script from the repository root ($required/ missing next to install.sh)" >&2
      return 1
    fi
  done

  echo "install: source: $SOURCE_DIR"
  echo "install: backups: $BACKUP_DIR"

  # 1) bin scripts
  install_file "$SOURCE_DIR/bin/ide" "$BIN_DIR/ide" "755"
  install_file "$SOURCE_DIR/bin/ide-focus" "$BIN_DIR/ide-focus" "755"
  install_file "$SOURCE_DIR/bin/ide-mouse" "$BIN_DIR/ide-mouse" "755"
  install_file "$SOURCE_DIR/bin/ide-tools" "$BIN_DIR/ide-tools" "755"

  # 2) tmux config
  if [ "$DO_TMUX" -eq 1 ]; then
    install_file "$SOURCE_DIR/config/tmux.conf" "$HOME/.tmux.conf" ""
  fi

  # 3) nvim config and user guide
  if [ "$DO_NVIM" -eq 1 ]; then
    install_file "$SOURCE_DIR/config/nvim/init.lua" "$NVIM_DIR/init.lua" ""
    install_file "$SOURCE_DIR/docs/neovim-guide.md" "$GUIDE_DIR/neovim-guide.md" ""
  fi

  # 4) system prerequisites, then pane defaults: detect installed
  # tools, honour flags, ask on a TTY
  ensure_system_tools
  status=0
  choose_defaults || status=$?
  if [ "$status" -eq 2 ]; then
    echo "install: pane default selection cancelled; runtime defaults apply."
  elif [ "$status" -ne 0 ]; then
    return "$status"
  fi

  # 5) opencode config, skills, maintenance
  if [ "$DO_OPENCODE" -eq 1 ]; then
    mkdir -p "$OPENCODE_DIR"
    TMP_JSON="$(mktemp "${TMPDIR:-/tmp}/ide-opencode.XXXXXX")"
    write_opencode_config "$TMP_JSON"
    install_file "$TMP_JSON" "$OPENCODE_DIR/opencode.jsonc" ""
    copy_tree "$SOURCE_DIR/opencode" "skills" "$OPENCODE_DIR"
    copy_tree "$SOURCE_DIR/opencode" "maintenance" "$OPENCODE_DIR"
    install_file "$SOURCE_DIR/opencode/package.json" "$OPENCODE_DIR/package.json" ""
    install_file "$SOURCE_DIR/opencode/package-lock.json" "$OPENCODE_DIR/package-lock.json" ""
  fi

  # 6) mlx extras
  if [ "$WITH_MLX" -eq 1 ]; then
    install_file "$SOURCE_DIR/extras/mlx/mlx-serve" "$BIN_DIR/mlx-serve" "755"
    install_file "$SOURCE_DIR/extras/mlx/mlx-bench" "$BIN_DIR/mlx-bench" "755"
    install_file "$SOURCE_DIR/extras/mlx/apply-detok-fix.py" "$HOME/.local/share/mlx-server/apply-detok-fix.py" "755"
    install_file "$SOURCE_DIR/extras/mlx/hf-parallel-fetch.py" "$HOME/.local/share/mlx-server/hf-parallel-fetch.py" "755"
  fi

  # 6) PATH
  if [ "$DO_PATH" -eq 1 ]; then
    add_to_path "$BIN_DIR"
  fi

  # 7) unchosen pane defaults and final checks
  ensure_pane_defaults
  warn_missing "nvim" "the editor pane defaults to it (macOS: brew install neovim; Debian/Ubuntu: sudo apt install neovim)."
  warn_missing "opencode" "the top-right harness defaults to it (curl -fsSL https://opencode.ai/install | bash)."

  echo ""
  echo "Done."
  echo "  Restart any running opencode so it reads the new config."
  echo "  Reload tmux config with: tmux source-file ~/.tmux.conf"
  echo "  Then open a project with: ide [dir]   (or: ide --pick)"
  return 0
}

main "$@"

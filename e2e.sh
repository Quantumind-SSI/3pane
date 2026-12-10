#!/bin/bash
#
# e2e.sh: end-to-end test from installation to usage.
#
# Everything runs in an isolated temporary HOME on a dedicated tmux socket,
# so the real setup and any live tmux sessions are never touched:
#
#   1. installs the repo into a temporary HOME with pane default flags
#   2. verifies every installed file, including ide-tools
#   3. launches the 3-pane session with expect: real attach, then detach
#      with Ctrl-b d
#   4. verifies the tmux session: 3 panes, titles, commands, focus, and
#      that the panes see the temporary HOME
#   5. exercises the live reload: a file created outside appears in the
#      editor pane's netrw listing
#   6. exercises the nvim pane: open a file, edit it, :IdeDiff,
#      :IdeDiffOff, then autoread of an on-disk change
#   7. exercises ide-focus from inside nvim via :!ide-focus top-right
#   8. exercises ide-mouse: toggle off and back on
#   9. relaunches with specs to test the already-running path and the
#      per-directory memory, then ide --forget
#  10. exercises ide-tools: catalog listing, a dry-run install plan, the
#      ensure no-op for an installed tool, and the ide launcher's
#      --no-install-tools refusal for a missing tool
#  11. kills the dedicated tmux server and removes the temporary HOME
#
# Requires: tmux, nvim, expect, git. Spawns real harness TUIs for a few
# seconds inside the throwaway session. Nothing is downloaded when every
# requested tool is already installed: the install runs pass
# --no-install-tools and the ide-tools steps run in dry-run mode.

set -eu

ROOT="$(cd "$(dirname "$0")" && pwd -P)"
FAILED=0
E2E_HOME=""
WRAP_DIR=""
SOCKET="ide-e2e-$$"

fail() { echo "FAIL: $*"; FAILED=1; }
ok()   { echo "ok: $*"; }

cleanup() {
  if [ -n "$SOCKET" ]; then
    tmux -L "$SOCKET" kill-server 2>/dev/null || :
  fi
  # Harness processes in the killed panes can still be writing for a
  # moment; give them a second before removing the tree.
  sleep 1
  if [ -n "$E2E_HOME" ] && [ -d "$E2E_HOME" ]; then
    rm -rf "$E2E_HOME"
  fi
  if [ -n "$WRAP_DIR" ] && [ -d "$WRAP_DIR" ]; then
    rm -rf "$WRAP_DIR"
  fi
}
trap cleanup EXIT

for bin in tmux nvim expect git; do
  command -v "$bin" >/dev/null 2>&1 || {
    echo "e2e: $bin is required (macOS: brew install $bin; expect ships with macOS)"
    exit 1
  }
done

E2E_HOME="$(mktemp -d "${TMPDIR:-/tmp}/ide-e2e-home.XXXXXX")"
WRAP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ide-e2e-wrap.XXXXXX")"
E2E_PROJ="$E2E_HOME/e2e-proj"
SESSION="e2e-proj"
LOG="$E2E_HOME/e2e.log"

# A tmux wrapper that pins every call to the dedicated socket, so the test
# never touches the user's live tmux server. The spawned ide, nvim,
# ide-focus and ide-mouse all resolve tmux through this wrapper.
REAL_TMUX="$(command -v tmux)"
{
  printf '#!/bin/bash\n'
  printf 'exec "%s" -L "%s" "$@"\n' "$REAL_TMUX" "$SOCKET"
} > "$WRAP_DIR/tmux"
chmod +x "$WRAP_DIR/tmux"
E2E_PATH="$WRAP_DIR:$E2E_HOME/.local/bin:$PATH"

mkdir -p "$E2E_PROJ"
(cd "$E2E_PROJ" && git init -q && printf 'hello\n' > README.md && git add -A && git commit -qm init)

echo "== 1. install into the temporary HOME =="
if HOME="$E2E_HOME" bash "$ROOT/install.sh" --editor nvim --top opencode --bottom hermes --no-install-tools --no-path >"$LOG" 2>&1; then
  ok "install exit 0"
else
  fail "install exited non-zero; log follows:"
  cat "$LOG"
  exit 1
fi
INSTALLED=".local/bin/ide .local/bin/ide-focus .local/bin/ide-mouse .local/bin/ide-tools .tmux.conf .config/nvim/init.lua .config/opencode/opencode.jsonc .local/share/ide-three-pane/docs/neovim-guide.md .config/ide/config"
for file in $INSTALLED; do
  if [ -f "$E2E_HOME/$file" ]; then
    ok "present: $file"
  else
    fail "missing after install: $file"
  fi
done

echo "== 2. launch the 3-pane session (expect: attach, then Ctrl-b d) =="
EXPECT="$(mktemp "${TMPDIR:-/tmp}/ide-e2e-expect.XXXXXX")"
cat > "$EXPECT" <<EOF
set timeout 90
spawn env -u TMUX -u TMUX_PANE HOME=$E2E_HOME PATH=$E2E_PATH $E2E_HOME/.local/bin/ide $E2E_PROJ
expect "ide: $SESSION <- nvim / opencode / hermes"
sleep 4
send "\002d"
expect eof
EOF
if expect "$EXPECT" >"$LOG" 2>&1; then
  ok "attach and detach cycle completed"
else
  fail "launch failed; log follows:"
  cat "$LOG"
fi
rm -f "$EXPECT"
if tmux -L "$SOCKET" has-session -t "$SESSION" 2>/dev/null; then
  ok "tmux session $SESSION exists on the dedicated socket"
else
  fail "no tmux session after launch; log follows:"
  cat "$LOG"
  exit 1
fi
# tmux keeps inherited variables (HOME) in the server's global
# environment: a session environment only holds update-environment
# additions, so -t lists nothing and reports "unknown variable". The
# global HOME is exactly what the pane processes inherit, which is what
# this check is after.
if [ "$(tmux -L "$SOCKET" show-environment -g HOME 2>/dev/null)" = "HOME=$E2E_HOME" ]; then
  ok "session HOME is the temporary HOME"
else
  fail "session HOME is not the temporary HOME"
fi

echo "== 3. session state =="
panes="$(tmux -L "$SOCKET" list-panes -t "$SESSION:work" -F '#{pane_index}|#{pane_title}|#{pane_current_command}|#{pane_id}')"
printf '%s\n' "$panes" | sed 's/^/  /'
if [ "$(printf '%s\n' "$panes" | grep -c .)" -eq 3 ]; then
  ok "3 panes"
else
  fail "expected 3 panes"
fi
check_pane() {
  local index="$1" want_title="$2" want_cmd="$3" row title cmd
  row=$(printf '%s\n' "$panes" | awk -F'|' -v i="$index" '$1 == i')
  title=$(printf '%s' "$row" | cut -d'|' -f2)
  cmd=$(printf '%s' "$row" | cut -d'|' -f3)
  # Harnesses write their own pane titles ("OpenCode") on start, so the
  # title check is case-insensitive; pane_current_command is the signal
  # that the right program runs in the right pane.
  if ! printf '%s' "$title" | grep -qiE "^${want_title}$"; then
    fail "pane $index title: $title (want $want_title)"
  fi
  if ! printf '%s' "$cmd" | grep -qE "$want_cmd"; then
    fail "pane $index command: $cmd (want $want_cmd)"
  fi
}
check_pane 1 nvim '^nvim$'
check_pane 2 opencode '^opencode$'
check_pane 3 hermes '^(hermes|python([0-9.]*)?)$'
ok "pane titles and commands"
P1=$(printf '%s\n' "$panes" | awk -F'|' '$1 == 1 { print $4 }')
P2=$(printf '%s\n' "$panes" | awk -F'|' '$1 == 2 { print $4 }')
if [ "$(tmux -L "$SOCKET" display-message -p -t "$SESSION:work.1" -F '#{pane_active}')" = "1" ]; then
  ok "pane 1 (editor) has focus after launch"
else
  fail "pane 1 does not have focus after launch"
fi

echo "== 4. live reload: a file created outside appears in the listing =="
printf 'agent created this\n' > "$E2E_PROJ/agent-edit-test.txt"
sleep 3
if tmux -L "$SOCKET" capture-pane -p -t "$P1" | grep -q "agent-edit-test.txt"; then
  ok "netrw listing refreshed with the new file"
else
  fail "agent-edit-test.txt did not appear in the editor pane listing"
fi

echo "== 5. nvim pane: open a file, edit it, :IdeDiff, :IdeDiffOff =="
tmux -L "$SOCKET" send-keys -t "$P1" ":e README.md" Enter
sleep 1
tmux -L "$SOCKET" send-keys -t "$P1" "GoReviewed-by-agent" Escape
sleep 0.5
tmux -L "$SOCKET" send-keys -t "$P1" ":IdeDiff" Enter
sleep 1.5
tmux -L "$SOCKET" send-keys -t "$P1" ":ls" Enter
sleep 0.5
if tmux -L "$SOCKET" capture-pane -p -t "$P1" | grep -q "HEAD README.md"; then
  ok "IdeDiff opened the HEAD diff buffer"
else
  fail "IdeDiff buffer not found in :ls"
fi
tmux -L "$SOCKET" send-keys -t "$P1" Enter
sleep 0.3
tmux -L "$SOCKET" send-keys -t "$P1" ":IdeDiffOff" Enter
sleep 1
tmux -L "$SOCKET" send-keys -t "$P1" ":ls" Enter
sleep 0.5
if tmux -L "$SOCKET" capture-pane -p -t "$P1" | grep -q "HEAD README.md"; then
  fail "IdeDiffOff did not close the diff buffer"
else
  ok "IdeDiffOff closed the diff buffer"
fi
tmux -L "$SOCKET" send-keys -t "$P1" Enter
sleep 0.3

echo "== 6. autoread: an on-disk change appears in the open buffer =="
tmux -L "$SOCKET" send-keys -t "$P1" ":e!" Enter
sleep 0.5
printf '\nagent-appended-line\n' >> "$E2E_PROJ/README.md"
sleep 3
if tmux -L "$SOCKET" capture-pane -p -t "$P1" | grep -q "agent-appended-line"; then
  ok "autoread reloaded the buffer from disk"
else
  fail "agent-appended-line did not appear in the buffer"
fi

echo "== 7. ide-focus from inside nvim =="
tmux -L "$SOCKET" send-keys -t "$P1" ":!ide-focus top-right" Enter
sleep 1.5
if [ "$(tmux -L "$SOCKET" display-message -p -t "$P2" -F '#{pane_active}')" = "1" ]; then
  ok "ide-focus moved focus to pane 2"
else
  fail "pane 2 is not active after :!ide-focus top-right"
fi
tmux -L "$SOCKET" send-keys -t "$P1" Enter
sleep 0.3
tmux -L "$SOCKET" select-pane -t "$P1"

echo "== 8. ide-mouse: toggle off and back on =="
PATH="$WRAP_DIR:$PATH" "$E2E_HOME/.local/bin/ide-mouse"
if [ "$(tmux -L "$SOCKET" show-options -gv mouse)" = "off" ]; then
  ok "mouse toggled off"
else
  fail "mouse is not off after ide-mouse"
fi
PATH="$WRAP_DIR:$PATH" "$E2E_HOME/.local/bin/ide-mouse"
if [ "$(tmux -L "$SOCKET" show-options -gv mouse)" = "on" ]; then
  ok "mouse toggled back on"
else
  fail "mouse is not on after the second ide-mouse"
fi

echo "== 9. relaunch with specs: already-running path and memory =="
if HOME="$E2E_HOME" PATH="$E2E_PATH" "$E2E_HOME/.local/bin/ide" --editor nvim --top opencode --bottom omp "$E2E_PROJ" >"$LOG" 2>&1; then
  ok "relaunch exit 0"
else
  ok "relaunch exited non-zero (expected: no terminal to attach from outside the test)"
fi
if grep -q "already runs" "$LOG"; then
  ok "already-running session detected and kept"
else
  fail "relaunch did not report the already-running session; log follows:"
  cat "$LOG"
fi
# The memory file stores absolute paths, so the project name is not at
# the start of the line.
if grep -q "e2e-proj" "$E2E_HOME/.config/ide/dirs" 2>/dev/null; then
  ok "per-directory memory saved"
else
  fail "no memory entry in .config/ide/dirs; file follows:"
  cat "$E2E_HOME/.config/ide/dirs" 2>/dev/null || echo "(no file)"
fi
if HOME="$E2E_HOME" "$E2E_HOME/.local/bin/ide" --forget "$E2E_PROJ" >"$LOG" 2>&1; then
  ok "ide --forget exit 0"
else
  fail "ide --forget exited non-zero"
fi
if grep -q "e2e-proj" "$E2E_HOME/.config/ide/dirs" 2>/dev/null; then
  fail "memory entry still present after --forget"
else
  ok "memory entry removed"
fi

echo "== 10. ide-tools: catalog, dry-run plan, ensure, and refusal =="
E2E_TOOLS="$E2E_HOME/.local/bin/ide-tools"
if "$E2E_TOOLS" list >"$LOG" 2>&1 && grep -q "opencode" "$LOG"; then
  ok "ide-tools list prints the catalog"
else
  fail "ide-tools list failed; log follows:"
  cat "$LOG"
fi
if "$E2E_TOOLS" known node python3 pipx brew >/dev/null 2>&1; then
  ok "ide-tools catalog carries the runtime bootstraps"
else
  fail "ide-tools does not know one of node, python3, pipx, brew"
fi
if IDE_TOOLS_DRY_RUN=1 "$E2E_TOOLS" plan crush >"$LOG" 2>&1 && grep -q "crush" "$LOG"; then
  ok "ide-tools plan prints a recipe without running it"
else
  fail "ide-tools plan crush failed; log follows:"
  cat "$LOG"
fi
if IDE_TOOLS_DRY_RUN=1 "$E2E_TOOLS" ensure crush >"$LOG" 2>&1 && grep -qi "dry run" "$LOG"; then
  ok "ide-tools dry run reports the planned install"
else
  fail "ide-tools dry run failed; log follows:"
  cat "$LOG"
fi
if "$E2E_TOOLS" ensure tmux >"$LOG" 2>&1 && grep -q "installed" "$LOG"; then
  ok "ide-tools ensure is a no-op for an installed tool"
else
  fail "ide-tools ensure tmux failed; log follows:"
  cat "$LOG"
fi
if "$E2E_TOOLS" plan no-such-tool >"$LOG" 2>&1; then
  fail "ide-tools plan should reject an unknown tool"
else
  ok "ide-tools plan rejects an unknown tool"
fi
if command -v crush >/dev/null 2>&1; then
  echo "skip: crush is installed, cannot test the launcher refusal"
elif HOME="$E2E_HOME" PATH="$E2E_PATH" "$E2E_HOME/.local/bin/ide" --top crush --no-install-tools "$E2E_PROJ" >"$LOG" 2>&1; then
  fail "ide --top crush --no-install-tools should exit non-zero when crush is missing"
else
  if grep -q "ide-tools install crush" "$LOG"; then
    ok "ide refuses a missing tool with its manual install command"
  else
    fail "launcher refusal did not mention ide-tools; log follows:"
    cat "$LOG"
  fi
fi

echo ""
if [ "$FAILED" -eq 0 ]; then
  echo "E2E: ALL CHECKS PASSED"
  exit 0
fi
echo "E2E: SOME CHECKS FAILED"
exit 1

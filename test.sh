#!/bin/bash
#
# test.sh: verify this repository before installing or pushing.
#
# Runs, in order:
#   1. bash -n syntax check on every shell script
#   2. shellcheck on every shell script (skipped with a notice if absent)
#   3. a full install into a temporary HOME
#   4. file-presence and permission checks on everything installed
#   5. JSON validation of the generated opencode.jsonc (python3 or node)
#   6. a smoke test of the installed ide launcher (ide --tools)
#   7. ide-tools checks: list, plan, dry run, an ensure no-op for an
#      installed tool, unknown-name rejection, and the
#      --no-install-tools refusal to fetch a missing tool
#   8. an idempotency check: a second install run must exit 0
#   9. an em dash scan of first-party files (skills/ is third-party content
#      and is excluded)
#
# Exits 0 only when every check passes.

set -eu

ROOT="$(cd "$(dirname "$0")" && pwd -P)"
FAILED=0
TEST_HOME=""
FLAG_HOME=""
TEST_LOG=""

fail() {
  echo "FAIL: $*"
  FAILED=1
}

ok() {
  echo "ok: $*"
}

cleanup() {
  if [ -n "$TEST_LOG" ] && [ -f "$TEST_LOG" ]; then
    rm -f "$TEST_LOG"
  fi
  if [ -n "$TEST_HOME" ] && [ -d "$TEST_HOME" ]; then
    rm -rf "$TEST_HOME"
  fi
  if [ -n "$FLAG_HOME" ] && [ -d "$FLAG_HOME" ]; then
    rm -rf "$FLAG_HOME"
  fi
}
trap cleanup EXIT

SCRIPTS="install.sh bin/ide bin/ide-focus bin/ide-mouse bin/ide-tools opencode/maintenance/compact-event-store.sh extras/mlx/mlx-serve extras/mlx/mlx-bench"

echo "== 1. syntax =="
for script in $SCRIPTS; do
  if [ ! -f "$ROOT/$script" ]; then
    fail "missing: $script"
    continue
  fi
  case "$(head -1 "$ROOT/$script")" in
    *python*)
      if command -v python3 >/dev/null 2>&1; then
        if python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "$ROOT/$script"; then
          ok "python3 ast $script"
        else
          fail "python syntax: $script"
        fi
      else
        echo "skip: python3 not installed, cannot check $script"
      fi
      ;;
    *)
      if bash -n "$ROOT/$script"; then
        ok "bash -n $script"
      else
        fail "syntax: $script"
      fi
      ;;
  esac
done

echo "== 2. shellcheck =="
if command -v shellcheck >/dev/null 2>&1; then
  for script in $SCRIPTS; do
    if [ ! -f "$ROOT/$script" ]; then
      fail "missing: $script"
      continue
    fi
    # the shellcheck binary parses only sh/bash/dash/ksh; python and
    # zsh scripts are checked by their own tools (step 1 parses the
    # python ones)
    # are checked by their own tools (step 1 parses the python ones).
    case "$(head -1 "$ROOT/$script")" in
      *python*)
        echo "skip: shellcheck does not parse python ($script)"
        ;;
      */zsh)
        echo "skip: shellcheck does not parse zsh ($script)"
        ;;
      *)
        if shellcheck -S warning "$ROOT/$script"; then
          ok "shellcheck $script"
        else
          fail "shellcheck: $script"
        fi
        ;;
    esac
  done
else
  echo "skip: shellcheck not installed (macOS: brew install shellcheck; Debian/Ubuntu: sudo apt install shellcheck)"
fi

echo "== 3. install into a temporary HOME =="
TEST_HOME="$(mktemp -d "${TMPDIR:-/tmp}/ide-test-home.XXXXXX")"
TEST_LOG="$(mktemp "${TMPDIR:-/tmp}/ide-test-log.XXXXXX")"
if HOME="$TEST_HOME" bash "$ROOT/install.sh" >"$TEST_LOG" 2>&1; then
  ok "install.sh exit 0"
else
  fail "install.sh exited non-zero; log follows:"
  cat "$TEST_LOG"
fi
if grep -q "install: system prerequisites ready:" "$TEST_LOG"; then
  ok "installer reports the system prerequisites it ensured"
else
  fail "installer did not report the system prerequisites; log follows:"
  cat "$TEST_LOG"
fi

echo "== 4. installed files =="
INSTALLED=".local/bin/ide .local/bin/ide-focus .local/bin/ide-mouse .local/bin/ide-tools .tmux.conf .config/nvim/init.lua .config/opencode/opencode.jsonc .config/opencode/package.json .config/opencode/package-lock.json .config/opencode/maintenance/compact-event-store.sh .local/share/ide-three-pane/docs/neovim-guide.md .config/opencode/skills/turnstile-spin/SKILL.md .config/opencode/skills/cloudflare/SKILL.md"
for file in $INSTALLED; do
  if [ -f "$TEST_HOME/$file" ]; then
    ok "present: $file"
  else
    fail "missing after install: $file"
  fi
done
for file in .local/bin/ide .local/bin/ide-focus .local/bin/ide-mouse .local/bin/ide-tools; do
  if [ -x "$TEST_HOME/$file" ]; then
    ok "executable: $file"
  else
    fail "not executable: $file"
  fi
done

echo "== 5. generated opencode.jsonc is valid JSON =="
if command -v python3 >/dev/null 2>&1; then
  if python3 -m json.tool "$TEST_HOME/.config/opencode/opencode.jsonc" >/dev/null 2>&1; then
    ok "python3 json.tool"
  else
    fail "opencode.jsonc is not valid JSON"
  fi
elif command -v node >/dev/null 2>&1; then
  if node -e 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))' "$TEST_HOME/.config/opencode/opencode.jsonc"; then
    ok "node JSON.parse"
  else
    fail "opencode.jsonc is not valid JSON"
  fi
else
  fail "no python3 or node available to validate JSON"
fi

echo "== 6. ide launcher smoke test =="
if HOME="$TEST_HOME" "$TEST_HOME/.local/bin/ide" --tools >/dev/null 2>&1; then
  ok "ide --tools exit 0"
else
  fail "ide --tools failed under the temporary HOME"
fi

echo "== 7. nvim loads the installed config =="
if command -v nvim >/dev/null 2>&1; then
  if HOME="$TEST_HOME" nvim --headless "+IdeGuide" "+qa" >"$TEST_LOG" 2>&1; then
    if grep -qE "E[0-9]+:|Lua chunk" "$TEST_LOG"; then
      fail "nvim reported errors loading the installed init.lua; log follows:"
      cat "$TEST_LOG"
    else
      ok "nvim loads init.lua and IdeGuide without errors"
    fi
  else
    fail "nvim --headless failed; log follows:"
    cat "$TEST_LOG"
  fi
else
  echo "skip: nvim not installed"
fi

echo "== 8. pane default flags write the ide launcher config =="
FLAG_HOME="$(mktemp -d "${TMPDIR:-/tmp}/ide-test-flags.XXXXXX")"
if HOME="$FLAG_HOME" bash "$ROOT/install.sh" --editor nvim --top omp --bottom hermes --no-install-tools --no-path >"$TEST_LOG" 2>&1; then
  ok "install.sh with pane default flags exit 0"
  for expected in "EDITOR=nvim" "TOP=omp" "BOTTOM=hermes"; do
    if grep -qx "$expected" "$FLAG_HOME/.config/ide/config"; then
      ok "config contains $expected"
    else
      fail ".config/ide/config missing or wrong: expected $expected"
      cat "$FLAG_HOME/.config/ide/config" 2>/dev/null
    fi
  done
else
  fail "install.sh with pane default flags exited non-zero; log follows:"
  cat "$TEST_LOG"
fi

echo "== 9. interactive pane selection (expect, Enter keeps defaults) =="
if command -v expect >/dev/null 2>&1; then
  TTY_HOME="$(mktemp -d "${TMPDIR:-/tmp}/ide-test-tty.XXXXXX")"
  EXPECT_SCRIPT="$(mktemp "${TMPDIR:-/tmp}/ide-test-expect.XXXXXX")"
  cat > "$EXPECT_SCRIPT" <<EOF
set timeout 30
spawn env HOME=$TTY_HOME bash $ROOT/install.sh --no-path
expect "editor for the left pane" { send "\r" }
expect "top-right pane" { send "\r" }
expect "bottom-right pane" { send "\r" }
expect eof
EOF
  if expect "$EXPECT_SCRIPT" >"$TEST_LOG" 2>&1; then
    ok "interactive install exit 0"
    for expected in "EDITOR=nvim" "TOP=opencode" "BOTTOM=omp"; do
      if grep -qx "$expected" "$TTY_HOME/.config/ide/config"; then
        ok "config contains $expected"
      else
        fail ".config/ide/config missing or wrong: expected $expected"
        cat "$TTY_HOME/.config/ide/config" 2>/dev/null
      fi
    done
  else
    fail "interactive install exited non-zero; log follows:"
    cat "$TEST_LOG"
  fi
  rm -f "$EXPECT_SCRIPT"
  rm -rf "$TTY_HOME"
else
  echo "skip: expect not installed, cannot test the interactive prompt path"
fi

echo "== 10. invalid pane default is rejected =="
if HOME="$FLAG_HOME" bash "$ROOT/install.sh" --top no-such-harness --no-nvim --no-tmux --no-opencode --no-path >"$TEST_LOG" 2>&1; then
  fail "--top no-such-harness should exit non-zero"
else
  ok "unknown --top value exits non-zero"
fi

echo "== 11. ide-tools installs the tool catalog =="
TOOLS="$TEST_HOME/.local/bin/ide-tools"
if [ -x "$TOOLS" ]; then
  ok "ide-tools installed and executable"
else
  fail "ide-tools missing after install"
fi
if "$TOOLS" list >"$TEST_LOG" 2>&1 && grep -q "opencode" "$TEST_LOG"; then
  ok "ide-tools list prints the catalog"
else
  fail "ide-tools list failed; log follows:"
  cat "$TEST_LOG"
fi
if "$TOOLS" plan crush >"$TEST_LOG" 2>&1 && grep -q "crush" "$TEST_LOG"; then
  ok "ide-tools plan prints a recipe without running it"
else
  fail "ide-tools plan crush failed; log follows:"
  cat "$TEST_LOG"
fi
if IDE_TOOLS_DRY_RUN=1 "$TOOLS" ensure crush >"$TEST_LOG" 2>&1; then
  if grep -qi "dry run" "$TEST_LOG"; then
    ok "ide-tools dry run reports the planned install"
  else
    fail "ide-tools dry run printed no plan; log follows:"
    cat "$TEST_LOG"
  fi
else
  fail "ide-tools dry run failed; log follows:"
  cat "$TEST_LOG"
fi
if "$TOOLS" plan no-such-tool >"$TEST_LOG" 2>&1; then
  fail "ide-tools plan should reject an unknown tool"
else
  ok "ide-tools plan rejects an unknown tool"
fi
if "$TOOLS" known crush >/dev/null 2>&1; then
  ok "ide-tools known accepts a catalog name"
else
  fail "ide-tools known rejected a catalog name"
fi
if "$TOOLS" known no-such-tool >/dev/null 2>&1; then
  fail "ide-tools known should reject an unknown tool"
else
  ok "ide-tools known rejects an unknown tool"
fi
for runtime in node python3 pipx brew; do
  if "$TOOLS" known "$runtime" >/dev/null 2>&1; then
    ok "ide-tools catalog carries the $runtime runtime"
  else
    fail "ide-tools does not know the $runtime runtime"
  fi
done
if "$TOOLS" plan node >"$TEST_LOG" 2>&1; then
  ok "ide-tools plan reports a Node.js runtime recipe"
else
  fail "ide-tools plan node failed; log follows:"
  cat "$TEST_LOG"
fi
# Every catalog entry must have at least one usable recipe: a broken
# recipes table is what leaves a user with a manual install step.
for entry in nvim vim helix emacs nano micro opencode omp hermes claude \
  codex gemini aider crush goose node python3 pipx brew tmux git curl \
  expect fzf shellcheck; do
  if "$TOOLS" plan "$entry" >"$TEST_LOG" 2>&1; then
    ok "ide-tools has a plan for $entry"
  else
    fail "ide-tools has no plan for $entry; log follows:"
    cat "$TEST_LOG"
  fi
done
# A script payload may contain pipe characters; recipe_lines must not
# truncate it. micro is only checked when it is missing, because an
# installed entry prints its resolved path instead of the recipe.
if ! "$TOOLS" which micro >/dev/null 2>&1; then
  if "$TOOLS" plan micro 2>&1 | grep -q "curl https://get.micro.run | bash"; then
    ok "ide-tools keeps pipe characters inside a script payload"
  else
    fail "ide-tools truncated the micro script recipe; log follows:"
    "$TOOLS" plan micro
  fi
fi
if command -v tmux >/dev/null 2>&1; then
  if "$TOOLS" ensure tmux >"$TEST_LOG" 2>&1 && grep -q "installed" "$TEST_LOG"; then
    ok "ide-tools ensure is a no-op for an installed tool"
  else
    fail "ide-tools ensure tmux failed; log follows:"
    cat "$TEST_LOG"
  fi
else
  echo "skip: tmux not installed, cannot test the ensure no-op path"
fi

echo "== 12. --no-install-tools keeps the installer hermetic =="
if command -v crush >/dev/null 2>&1; then
  echo "skip: crush is installed, cannot test the missing-tool rejection"
elif HOME="$FLAG_HOME" bash "$ROOT/install.sh" --top crush --no-install-tools --no-nvim --no-tmux --no-opencode --no-path --no-pick >"$TEST_LOG" 2>&1; then
  fail "--top crush --no-install-tools should exit non-zero when crush is missing"
else
  if grep -q "ide-tools install crush" "$TEST_LOG"; then
    ok "missing tool is reported with its manual install command"
  else
    fail "missing-tool report did not mention ide-tools; log follows:"
    cat "$TEST_LOG"
  fi
fi

echo "== 13. idempotency =="
if HOME="$TEST_HOME" bash "$ROOT/install.sh" >"$TEST_LOG" 2>&1; then
  if grep -q "up to date" "$TEST_LOG"; then
    ok "second run exits 0 and reports up to date"
  else
    fail "second run exited 0 but reported no up to date lines; log follows:"
    cat "$TEST_LOG"
  fi
else
  fail "second install run exited non-zero; log follows:"
  cat "$TEST_LOG"
fi

echo "== 14. em dash scan (first-party files) =="
# printf with octal escapes: bash 3.2 (macOS default) does not support \u escapes.
EMDASH="$(printf '\342\200\224')"
if grep -rl "$EMDASH" "$ROOT" 2>/dev/null | grep -v "/skills/" >"$TEST_LOG"; then
  fail "em dash (U+2014) found in:"
  cat "$TEST_LOG"
else
  ok "no em dashes in first-party files"
fi

echo ""
if [ "$FAILED" -eq 0 ]; then
  echo "ALL CHECKS PASSED"
  exit 0
fi
echo "SOME CHECKS FAILED"
exit 1

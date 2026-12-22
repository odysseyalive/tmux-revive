#!/usr/bin/env bash
# The panel against the real Claude Code installed here: catches a change in how it draws a
# question before it reaches a panel (the fixtures in test/panel.sh are screens captured once).
# It starts `claude` (Haiku, safe mode, only the AskUserQuestion tool) in a tmux server of its
# own, has it ask one question and then two on tabs, and checks that the panel's own
# question_free and lines_state find the question and its free-text choice, empty and written
# in, the cursor on it and off it, and none on the review. Then Esc, and everything it started
# is stopped. SKIPPED, exit 77, when claude isn't installed or isn't logged in. A few hundred tokens.
#   bash test/panel-live.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export LC_ALL=${LC_ALL:-C.UTF-8}

if ! command -v claude >/dev/null 2>&1; then echo "SKIPPED: claude is not installed"; exit 77; fi
command -v tmux >/dev/null 2>&1 || { echo "SKIPPED: tmux is not installed"; exit 77; }
VER=$(timeout 20 claude --version 2>/dev/null | head -1)
[[ -n $VER ]] || { echo "SKIPPED: claude --version gave nothing"; exit 77; }
echo "claude: $VER"

T=$(mktemp -d "${TMPDIR:-/tmp}/panel-live.XXXXXX") || exit 1
SOCK="panel-live-$$"
mkdir -p "$T/work" "$T/state"
tm() { timeout 10 tmux -L "$SOCK" -f /dev/null "$@"; }
cleanup() {
	local p
	# The agent, and whatever it started: each pane is a session of its own.
	for p in $(tm list-panes -a -F '#{pane_pid}' 2>/dev/null); do pkill -TERM -s "$p" 2>/dev/null; kill -TERM "$p" 2>/dev/null; done
	tm kill-server 2>/dev/null
	sleep 1
	for p in ${PIDS:-}; do pkill -KILL -s "$p" 2>/dev/null; kill -KILL "$p" 2>/dev/null; done
	rm -rf "$T"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

pass=0 fail=0
check() {
	if eval "$2"; then pass=$((pass + 1)); printf '  ok    %s\n' "$1"
	else fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; printf '        got: %s\n' "$(parse)"; screen | grep -v '^$' | tail -14 | sed 's/^/        | /'; fi
}
screen() { tm capture-pane -p -t live 2>/dev/null; }
# parse -> "LSTATE QFREEN QON QEMPTY|QFTXT|": the panel's own reading of the screen now.
parse() {
	screen >"$T/screen.txt"
	timeout 10 bash -c 'eval "$(grep -E "^(Q_RE|W_RE)=" "$1")"
	source <(sed -n "/^lines_state() {/,/^}/p;/^question_free() {/,/^}/p" "$1")
	mapfile -t QL <"$2"; lines_state QL; QFREE=0 QFREEN=""; question_free
	echo "$LSTATE $QFREEN $QON $QEMPTY|$QFTXT|"' _ "$ROOT/scripts/panel.sh" "$T/screen.txt"
}
# wait_for ERE SECS: the screen shows it
wait_for() {
	local end=$((SECONDS + $2))
	while ((SECONDS < end)); do screen | grep -qE -- "$1" && return 0; sleep 0.5; done
	return 1
}
keys() { tm send-keys -t live "$@"; sleep 1; }

ASKS='You are a test fixture. When asked, call the AskUserQuestion tool exactly as told and do nothing else.'
ONE='Call AskUserQuestion once with one question: question "Pick a fruit?", header "Fruit", multiSelect false, options Apple (description "A sweet fruit") and Pear (description "A soft fruit").'
TWO='Call AskUserQuestion once with two questions. Q1: question "Which fruits?", header "Fruit", multiSelect true, options Apple (description "A sweet fruit"), Pear (description "A soft fruit"). Q2: question "Pick a color?", header "Color", multiSelect false, options Red (description "Warm"), Blue (description "Cool").'
tm new-session -d -s live -x 120 -y 50 -c "$T/work" \
	"cd $(printf %q "$T/work") && exec env -u TMUX XDG_STATE_HOME=$(printf %q "$T/state") timeout 600 claude --safe-mode --strict-mcp-config --tools AskUserQuestion --model haiku --system-prompt $(printf %q "$ASKS") $(printf %q "$ONE")" ||
	{ echo "FAIL: couldn't start a tmux server of its own"; exit 1; }
PIDS=$(tm list-panes -a -F '#{pane_pid}')

# Newer ones ask first whether to trust the folder: this one is ours, made above and empty.
# Its Yes is picked by where the cursor is, not by a count of rows.
if wait_for 'Trust this folder\?|Pick a fruit\?' 90 && screen | grep -q 'Trust this folder?'; then
	for _ in 1 2 3; do screen | grep -qE '❯ .*Yes, I trust' && break; keys Down; done
	screen | grep -qE '❯ .*Yes, I trust' || { echo "FAIL: couldn't pick Yes in claude's folder question"; screen | grep -v '^$' | tail -15; exit 1; }
	keys Enter
fi
if ! wait_for 'Pick a fruit\?' 90 || ! wait_for '[Ee]sc to cancel' 10; then
	if screen | grep -qiE 'log ?in|not logged|api key|select login|sign in|authenticat'; then
		echo "SKIPPED: claude isn't logged in"; screen | grep -v '^$' | tail -5; exit 77
	fi
	echo "FAIL: no question from claude within 90 s"; screen | grep -v '^$' | tail -15; exit 1
fi
wait_for '[0-9]\. Type something' 10

echo "one question:"
check "asking, its free-text choice found empty, the cursor off it" "[[ \$(parse) == 'asking 3 0 1|Type something else|' ]]"
keys Down; keys Down
check "the cursor on the empty choice" "[[ \$(parse) == 'asking 3 1 1|Type something else|' ]]"
keys -l 'live check'
check "written in, the cursor on it" "[[ \$(parse) == 'asking 3 1 0|live check|' ]]"
keys Up
check "written in, the cursor off it" "[[ \$(parse) == 'asking 3 0 0|live check|' ]]"
keys Escape
wait_for '^❯ *$' 30 || sleep 2
check "Esc: no longer asking" "[[ \$(parse) != asking* ]]"

echo "two questions on tabs:"
tm send-keys -t live -l "$TWO"; sleep 0.5; keys Enter
if ! wait_for '[Ss]pace to toggle' 90; then echo "FAIL: no second question from claude within 90 s"; screen | grep -v '^$' | tail -15; exit 1; fi
check "a multi-select tab: its free-text choice found empty, the cursor off it" "[[ \$(parse) == 'asking 3 0 1|Type something else|' ]]"
keys Down; keys Down
check "the cursor on it" "[[ \$(parse) == 'asking 3 1 1|Type something else|' ]]"
keys -l 'kiwi'
check "written in (ticked), the cursor on it" "[[ \$(parse) == 'asking 3 1 0|kiwi|' ]]"
keys Down
check "the cursor on Next, off it" "[[ \$(parse) == 'asking 3 0 0|kiwi|' ]]"
keys Up; keys Up; keys Right
wait_for 'Pick a color' 10
check "the next tab: its own free-text choice, empty" "[[ \$(parse) == 'asking 3 0 1|Type something else|' ]]"
keys Right
wait_for 'Submit answers' 10
check "the review after Submit: asking, no free-text choice" "[[ \$(parse) == 'asking  0 0||' ]]"
keys Escape

printf 'panel-live: %d passed, %d failed (%s)\n' "$pass" "$fail" "$VER"
((fail == 0))

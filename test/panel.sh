#!/usr/bin/env bash
# tmux-revive panel on a private tmux server (never touches yours): what it shows, that it
# fits the terminal, and that its keys work.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The panel under test: the bash one, or another that must draw the same (the Rust
# panel): PANEL=/path/to/tmux-revive-panel bash test/panel.sh. What
# linked computers and the daemon run (--rows, --asking...) is the bash one all the same.
# Where a ps stands in (fakeps, uidps), REVIVE_PANEL_PROCS=ps makes the Rust panel run it, as
# bash does, rather than read /proc (bash ignores it).
PANEL=${PANEL:-bash $ROOT/scripts/panel.sh}
T=$(mktemp -d "${TMPDIR:-/tmp}/panel-test.XXXXXX")
unset TMUX TMUX_PANE XDG_STATE_HOME # never your state dir (agents run with it set)
export REVIVE_DIR=$T/data AGENT_SAY_MAILBOX=$T/mail/mailbox.md REVIVE_PANEL_REFRESH=1 REVIVE_PANEL_SPLASH=0 REVIVE_PANEL_LOADBOX=0
# Host keys come from the test's own known_hosts, never yours, and never from ssh-keyscan.
export AGENT_SAY_KNOWN_HOSTS=$T/known_hosts AGENT_SAY_KEYSCAN=false
# Links made here go the way they did before the link key (its own checks are in agent-say.sh;
# the panel's requests over a link on the key are checked under "other computers").
export AGENT_SAY_TEST_NO_LINK_KEY=1
# Nor the ssh sessions open in your own terminals: they'd be offered in LINKS · SAVES, taking rows
# and room the checks count on. The checks of that look turn it back on.
export REVIVE_PANEL_OUTSIDE_SSH=0
# The peek starts hidden (P shows it); most checks look at it, so here it starts shown. The
# check of the default unsets this.
export REVIVE_PANEL_PEEK=1
# U updates this computer's tmux-revive: here through a stand-in installer (tmux-revive update
# runs REVIVE_SOURCE's), never the real one, which would install over yours. It logs each run,
# and with $T/local.fail says what a mv into a root-owned folder says.
mkdir -p "$T/src"
printf '#!/bin/sh
echo run >>%q
[ -e %q ] && { echo "mv: cannot move: Permission denied"; exit 1; }
echo "==> tmux-revive 1.0.0 -> 9.9.9, release v9.9.9"
echo "  agent-say name shop-dev          let agents in panes message each other"
' "$T/local-update.log" "$T/local.fail" >"$T/src/install.sh"
export REVIVE_SOURCE=$T/src
tm() { tmux -L "revive-panel-test-$$" -f /dev/null "$@"; }
pass=0 fail=0
check() {
	# An unset variable in a check is that check failing, never the suite stopping (set -u).
	local ok=0
	set +u
	eval "$2" && ok=1
	set -u
	# PANEL_ONCE_MARK=FILE: a PANEL that makes FILE when run with --once tags each check with
	# what it looked at since the last one, [once] or [live], to count the two apart.
	local tag=""
	if [[ -n ${PANEL_ONCE_MARK:-} ]]; then
		tag=" [live]"
		[[ -e $PANEL_ONCE_MARK ]] && tag=" [once]"
		rm -f "$PANEL_ONCE_MARK"
	fi
	if ((ok)); then
		printf '  \033[32mpass\033[0m %s%s\n' "$1" "$tag"; ((pass++))
	else
		printf '  \033[31mFAIL\033[0m %s%s\n' "$1" "$tag"; ((fail++))
	fi
}
cleanup() {
	tm kill-server 2>/dev/null
	tmux -L "revive-alert-$$" -f /dev/null kill-server 2>/dev/null
	tmux -L "revive-panel-remote-$$" -f /dev/null kill-server 2>/dev/null
	tmux -L "revive-panel-scroll-$$" -f /dev/null kill-server 2>/dev/null
	tmux -L "revive-panel-ten-$$" -f /dev/null kill-server 2>/dev/null
	tmux -L "revive-panel-detach-$$" -f /dev/null kill-server 2>/dev/null
	tmux -L "revive-panel-grant-$$" -f /dev/null kill-server 2>/dev/null
	tmux -L "revive-panel-old-$$" -f /dev/null kill-server 2>/dev/null
	tmux -L "revive-panel-boot-$$" -f /dev/null kill-server 2>/dev/null
	[[ -n ${dpid:-} ]] && kill "$dpid" 2>/dev/null
	((${#POLLERS[@]})) && kill "${POLLERS[@]}" 2>/dev/null
	rm -rf "$T"
}
trap cleanup EXIT
# Cut short (timeout's TERM, Ctrl-C, a closed terminal): still clean up the private servers.
trap 'exit 1' INT TERM HUP
plain() { sed 's/\x1b\[[0-9;]*m//g'; }
# poller STATE HOST: a stand-in for HOST's link poller (a process named as agent-say's), its pid
# in the link's folder as agent-say keeps it: that link works. Ended when the suite ends.
POLLERS=()
poller() {
	bash -c 'exec -a "agent-say _poll $0" sleep 100000' "$2" </dev/null >/dev/null 2>&1 &
	POLLERS+=($!)
	echo $! >"$1/links/$2/pid"
}
screen() { tm capture-pane -p -t work:panel; }
wait_screen() { for _ in $(seq 1 30); do screen | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
# wait_ok CHECK: CHECK (eval'd) comes true within 6 seconds.
wait_ok() { for _ in $(seq 1 30); do eval "$1" && return 0; sleep 0.2; done; return 1; }
# What a key did, or why it couldn't, flashes on the key bar; no box comes up over the panel
# for it. barred SCREEN TEXT: the key bar of SCREEN (a function printing a panel's screen) says
# TEXT, within 6 seconds. nobox SCREEN: no such box (its foot "Esc closes") is up, within 6.
NOTE_RE='║ Esc closes +║░'
barred() { local _; for _ in $(seq 1 30); do "$1" | tail -3 | grep -cF -- "$2" >/dev/null && return 0; sleep 0.2; done; return 1; }
# unbarred SCREEN TEXT: its key bar no longer says TEXT (a flash lasts 5 seconds), within 7.
unbarred() { local _; for _ in $(seq 1 35); do "$1" | tail -3 | grep -cF -- "$2" >/dev/null || return 0; sleep 0.2; done; return 1; }
nobox() { local _; for _ in $(seq 1 30); do "$1" | grep -cE "$NOTE_RE" >/dev/null || return 0; sleep 0.2; done; return 1; }
# One box over the panel at a time. nboxes SCREEN: how many boxes are on it (their top-left
# corners, below the panel's own top line). boxof SCREEN: the first one's rows, edge to edge.
# same_box SCREEN TEXT: boxof SCREEN is TEXT, and the only box, within 6 seconds.
nboxes() { "$1" | tail -n +2 | grep -o '╔' | wc -l; }
cat >"$T/boxof.py" <<'PY'
import sys
rows = sys.stdin.read().split("\n")[1:]
for y, t in enumerate(rows):
    x = t.find("╔")
    if x < 0: continue
    r = t.find("╗", x)
    for u in rows[y:]:
        print(u[x:r + 1])
        if u[x:x + 1] == "╚": break
    break
PY
boxof() { "$1" | python3 -I "$T/boxof.py"; }
same_box() { local _; for _ in $(seq 1 30); do [[ $(boxof "$1") == "$2" && $(nboxes "$1") == 1 ]] && return 0; sleep 0.2; done; return 1; }
# wcols TITLE < CAPTURE (capture-pane -e): the colours of the window titled TITLE's left and
# right edges, on its title line and its rows down to the next divider, one "LEFT RIGHT" for
# each different pair (34 the frame's blue, 96 bright cyan, 95 bright magenta). A capture only
# says a colour where it changes, so it's followed from the top.
cat >"$T/wcols.py" <<'PY'
import re, sys
title, fg, rows, on = sys.argv[1], "0", [], False
for line in sys.stdin.read().split("\n"):
    cells = []
    for m in re.finditer(r"\x1b\[([0-9;]*)m|(.)", line):
        if m.group(2) is not None:
            cells.append(fg)
            continue
        ps = (m.group(1) or "0").split(";")
        i = 0
        while i < len(ps):
            p = int(ps[i] or 0)
            if p in (0, 39): fg = "0"
            elif p == 38: i += 2 if ps[i + 1:i + 2] == ["5"] else 4
            elif 30 <= p <= 37 or 90 <= p <= 97: fg = str(p)
            i += 1
    text = re.sub(r"\x1b\[[0-9;]*m", "", line).rstrip()
    if on and text[:1] in ("╠", "╚"): break
    if not on and title in text and text[:1] == "╠": on = True
    if on: rows.append(cells[0] + " " + cells[len(text) - 1])
print("\n".join(sorted(set(rows))))
PY
wcols() { python3 "$T/wcols.py" "$1"; }
cat >"$T/cells.py" <<'PY'
import re, sys
# cells.py TEXT [WORD] < CAPTURE (capture-pane -e): on the first row holding TEXT, the looks of
# WORD's characters, one "FG BG BOLD UNDERLINE" for each different look. FG and BG: an SGR
# number, or 5;N for a 256-colour one; 0 the terminal's own. cells.py --box TITLE: the looks
# of the text rows inside the box titled TITLE, from its top border down to its ╟ divider,
# between its ║ edges.
def parse(line, st):
    cells = []
    for m in re.finditer(r"\x1b\[([0-9;:]*)m|(.)", line):
        if m.group(2) is not None:
            cells.append((m.group(2),) + tuple(st)); continue
        ps = (m.group(1) or "0").replace(":", ";").split(";"); i = 0
        while i < len(ps):
            p = int(ps[i] or 0)
            if p == 0: st[:] = ["0", "0", 0, 0]
            elif p == 1: st[2] = 1
            elif p == 22: st[2] = 0
            elif p == 4: st[3] = 1
            elif p == 24: st[3] = 0
            elif p == 39: st[0] = "0"
            elif p == 49: st[1] = "0"
            elif p in (38, 48):
                n = 2 if ps[i + 1] == "5" else 4
                st[0 if p == 38 else 1] = ";".join(ps[i + 1:i + 1 + n]); i += n
            elif 30 <= p <= 37 or 90 <= p <= 97: st[0] = str(p)
            elif 40 <= p <= 47 or 100 <= p <= 107: st[1] = str(p)
            i += 1
    return cells
st = ["0", "0", 0, 0]
rows = [parse(l, st) for l in sys.stdin.read().split("\n")]
texts = ["".join(c[0] for c in r) for r in rows]
sel = []
if sys.argv[1] == "--box":
    top = next(i for i, t in enumerate(texts) if sys.argv[2] in t)
    a = texts[top].rindex("╔", 0, texts[top].index(sys.argv[2])); b = texts[top].index("╗", a)
    for i in range(top + 1, len(rows)):
        if texts[i][a] == "╟": break
        sel += rows[i][a + 1:b]
else:
    r = next(i for i, t in enumerate(texts) if sys.argv[1] in t)
    a = texts[r].index(sys.argv[2]); sel = rows[r][a:a + len(sys.argv[2])]
seen = []
for c in sel:
    k = "%s %s %d %d" % c[1:]
    if k not in seen: seen.append(k)
print("\n".join(seen))
PY
cells() { python3 "$T/cells.py" "$@"; }

tm new-session -d -s work -x 130 -y 40 "bash --norc --noprofile"
# Every panel here has the stand-in installer, or U would run the real one: stop if not.
[[ $(tm show-environment -g REVIVE_SOURCE 2>/dev/null) == "REVIVE_SOURCE=$T/src" ]] || { echo "the private tmux has no stand-in installer; stopping" >&2; exit 1; }
tm split-window -d -t work "top -d 5"
sleep 0.5

echo "one frame"
# Inside the private server, so the panel reads its panes, not yours.
frame() { tm run-shell "REVIVE_PANEL_PEEK=0 COLUMNS=$1 LINES=${2:-40} REVIVE_PANEL_ART=${3:-} REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain; }
for size in "80 24" "100 40" "130 40" "200 60"; do
	read -r c l <<<"$size"
	shape=$(frame "$c" "$l" | awk '{w[length]=1; n++} END{for (k in w) printf "%s ", k; print "x " n}')
	check "it fills a ${c}x$l pane exactly ($shape)" "[[ '$shape' == '$c x $l' ]]"
done
for a in city mountains space circuit grid; do
	out=$(frame 120 45 "$a")
	check "the $a artwork draws and fits" "grep -q 'ART · ' <<<\"\$out\" && [[ \$(awk '{w[length]=1} END{for (k in w) n++; print n}' <<<\"\$out\") == 1 ]]"
done
# Calm artwork: from one frame to the next only a few cells of the art band change, and the
# scene beside the banner holds still.
artband() { tm run-shell "REVIVE_PANEL_PEEK=0 REVIVE_PANEL_TICK=$2 REVIVE_PANEL_ART=$1 COLUMNS=140 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once"; }
cat >"$T/calm.py" <<'PY'
import re, sys
T, top = sys.argv[1], int(sys.argv[2])
def grid(lines):
    rows = []
    for line in lines:
        row, col = [], ''
        for m in re.finditer(r'(\x1b\[[0-9;]*m)|(.)', line):
            if m.group(1): col = m.group(1)
            else: row.append((m.group(2), col))
        rows.append(row)
    return rows
def plain(line): return re.sub(r'\x1b\[[0-9;]*m', '', line)
frames = [open(f'{T}/f{t}', encoding='utf-8').read().split('\n') for t in range(4)]
bands, tails = [], []
for f in frames:
    i = next(n for n, l in enumerate(f) if 'ART · ' in plain(l))
    j = next(n for n, l in enumerate(f) if 'MESSAGES' in plain(l))
    bands.append(grid(f[i + 1:j]))
    tails.append([plain(l)[100:] for l in f[1:7]])  # the scene beside the banner
worst = max(sum(u != v for p, q in zip(a, b) for u, v in zip(p, q)) for a, b in zip(bands, bands[1:]))
still = all(t == tails[0] for t in tails)
print(f'worst={worst} banner_still={still}', file=sys.stderr)
sys.exit(0 if worst <= top and still else 1)
PY
calm() { # calm SCENE MAX
	local t
	for t in 0 1 2 3; do artband "$1" $t >"$T/f$t"; done
	python3 "$T/calm.py" "$T" "$2" 2>>"$T/calm.log"
}
check "night city: only a star and two windows change" "calm city 6"
check "mountains: only two stars change" "calm mountains 4"
check "circuit board: only three LEDs change" "calm circuit 6"
# Two clouds sliding a column as a whole touch every edge of their puffs at once.
check "neon grid: only two clouds drift" "calm grid 40"
check "deep space: the comet and two stars" "calm space 16"
cat >"$T/sun.py" <<'PY'
import re, sys
rows = [re.sub(r'\x1b\[[0-9;]*m', '', l) for l in sys.stdin.read().split('\n')]
band = rows[next(i for i, r in enumerate(rows) if 'ART · ' in r) + 1:]
hz = next(i for i, r in enumerate(band) if r.count('─') > 40)
sky = band[:hz]
# Each sun row between its own edges; a striped gap row uses the edges of the row above it
# (the sun narrows upward, so that span lies inside the gap).
top = next(i for i, r in enumerate(sky) if '█' in r)
span, bad = None, False
for r in sky[top:]:
    if '█' in r:
        span = (r.index('█'), r.rindex('█'))
    a, b = span
    bad |= any(ch in '*·.' for ch in r[a:b + 1])
sys.exit(1 if bad else 0)
PY
cat >"$T/dusk.py" <<'PY'
import re, sys
rows = [re.sub(r'\x1b\[[0-9;]*m', '', l) for l in sys.stdin.read().split('\n')]
band = rows[next(i for i, r in enumerate(rows) if 'ART · ' in r) + 1:]
hz = next(i for i, r in enumerate(band) if r.count('─') > 40)
sky = ''.join(r[2:-2] for r in band[:hz])
sys.exit(0 if not any(ch in sky for ch in '*·.') and ('▀' in sky or '▄' in sky) else 1)
PY
check "the sunset sky has clouds, not stars" "artband grid 1 | python3 $T/dusk.py && artband grid 5 | python3 $T/dusk.py"
check "and nothing shows through the sun" "artband grid 1 | python3 $T/sun.py"
out=$(frame 130)
check "a shell pane shows as a shell" "grep -q 'bash *· shell' <<<\"\$out\""
check "a program shows as running" "grep -q 'top *▸ running' <<<\"\$out\""
check "the command keys are listed" "grep -qF '[O]pen  [M]essage  [N]ame  [B]ridge  [U]pdate  [A]rt  [S]ave  [D]etach  [Q]uit' <<<\"\$out\" && ! grep -qF '[V]' <<<\"\$out\""
check "with no computer linked, no fold keys" "! grep -qF '[F]' <<<\"\$out\" && ! grep -qF '[f]' <<<\"\$out\""
# Under heavy load one frame can come back short, so allow three looks; a real regression
# misses every time, and then the frame is printed to show what was seen.
narrow_ok() { local i f; for i in 1 2 3; do f=$(frame 80); grep -q 'top *▸ running' <<<"$f" && return 0; done; printf '%s\n' "$f" | grep -E '\[[0-9]\]' >&2; return 1; }
check "a narrow terminal still finds programs (ps not cut to COLUMNS)" "narrow_ok"

echo "peek"
# A pane whose screen ends in a blank row, under a numbered line: the peek box's bottom rows
# must be the pane's bottom rows, and it gets the room the artwork would have had.
tm new-window -d -t work -n numbers "seq -f 'row-%g' 1 200; sleep 300"
sleep 0.7
nid=$(tm display -p -t work:numbers '#{pane_id}')
pane_tail=$(tm capture-pane -p -t "$nid" | tail -2 | sed 's/[[:space:]]*$//' | tr '\n' '|')
peek=$(tm run-shell "REVIVE_PANEL_SEL=$nid COLUMNS=120 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
box_tail=$(awk '/PEEK · /{on=1; next} on && /MESSAGES|ART · /{exit} on' <<<"$peek" | tail -2 | sed 's/^║ │ \{0,1\}//; s/[[:space:]]*[▲▼░▓]\{0,1\}║$//; s/[[:space:]]*$//' | tr '\n' '|')
check "the peek's bottom rows are the pane's bottom rows ($pane_tail)" "[[ '$box_tail' == '$pane_tail' ]]"
# The peek takes all the free rows: no artwork, no full view or collapse to choose.
check "the peek takes all the space, the artwork none" "grep -q 'PEEK · ' <<<\"\$peek\" && ! grep -q 'ART · ' <<<\"\$peek\" && [[ \$(wc -l <<<\"\$peek\") == 50 ]]"
check "the peek's title offers p to hide it, not x or c" "grep -q 'PEEK · .*\[p\] hide' <<<\"\$peek\" && ! grep -q 'full view\|collapse' <<<\"\$peek\""
check "the key bar no longer offers P" "! grep -q '\[P\]eek' <<<\"\$peek\""
hidden=$(tm run-shell "REVIVE_PANEL_PEEK=0 REVIVE_PANEL_SEL=$nid COLUMNS=120 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "hidden, only its title stays, offering [P]eek, its first tip centered under it, then the artwork" "grep -q 'PEEK · .*\[P\]eek' <<<\"\$hidden\" && grep -A2 'PEEK · ' <<<\"\$hidden\" | sed -n 2p | grep -c '^║  *Turn \[P\]eek on to preview a selected session\.  *║\$' >/dev/null && grep -A2 'PEEK · ' <<<\"\$hidden\" | sed -n 3p | grep -c 'ART · ' >/dev/null"
raw=$(tm run-shell "REVIVE_PANEL_SEL=$nid COLUMNS=120 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once")
check "with the focus in PANES, only the selected row has the faint background" "[[ \$(grep -cF $'\\e[48;5;236m' <<<\"\$raw\") == 1 ]] && grep -F $'\\e[48;5;236m' <<<\"\$raw\" | grep -c '▶' >/dev/null"
tm kill-window -t work:numbers

echo "keys"
tm new-window -d -t work -n panel "env REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
wait_screen 'C O N T R O L'
check "it labels its own pane" "screen | grep -c 'panel *✦ this panel' >/dev/null"
# Counted with grep -c, never grep -q at the end of a pipe (pipefail: a closed pipe fails it).
seen() { local n; n=$(screen | grep -cF -- "$1"); [[ $n == "${2:-1}" ]]; }
# The # cell is the pane's window.pane, as tmux's status bar numbers it: two panes in window
# 0 (the shell and top), the panel alone in window 1.
check "the # cell shows each pane's window.pane" "screen | grep -c '\[0\.0\] .*bash *· shell' >/dev/null && screen | grep -c '\[0\.1\] .*top *▸ running' >/dev/null && screen | grep -c '\[1\.0\] .*panel *✦ this panel' >/dev/null"
tm send-keys -t work:panel 1
check "a digit selects the first pane in that window" "wait_screen '[1.0] ▶'"
tm send-keys -t work:panel 0
check "in a window of two, the first of them" "wait_screen '[0.0] ▶'"
tm send-keys -t work:panel 7; sleep 0.5
check "a window with no panes leaves the selection where it was" "wait_screen '[0.0] ▶' && seen '] ▶'"
tm send-keys -t work:panel Down; wait_screen '[0.1] ▶' >/dev/null
tm send-keys -t work:panel n; sleep 0.5
tm send-keys -t work:panel 'top-watch' Enter
named() { for _ in $(seq 1 30); do tm list-panes -a -F '#{@agent}' | grep -cx "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
check "N renames the selected pane, and says so on the key bar" "named top-watch && wait_screen '▶ top-watch' && barred screen \"is now 'top-watch'\""
# Typed into N, h j k l are letters of the name, not moves.
tm send-keys -t work:panel n; wait_screen 'New name for' >/dev/null
tm send-keys -t work:panel -l 'hjkl-top'; tm send-keys -t work:panel Enter
check "a name with h, j, k and l in it goes through N whole" "named hjkl-top && wait_screen '▶ hjkl-top'"
tm send-keys -t work:panel n; wait_screen 'New name for' >/dev/null
tm send-keys -t work:panel -l 'top-watch'; tm send-keys -t work:panel Enter
named top-watch >/dev/null; wait_screen '▶ top-watch' >/dev/null
# O opens: the selected pane becomes tmux's active one.
tm send-keys -t work:panel O
check "O opens the selected pane, and says nothing: you're taken there" "for _ in \$(seq 1 30); do [[ \$(tm display -p -t work:0 '#{pane_index}') == 1 ]] && break; sleep 0.2; done; [[ \$(tm display -p -t work:0 '#{pane_index}') == 1 ]] && sleep 1.5 && nobox screen"
tm select-pane -t work:0.0
tm send-keys -t work:panel s
check "S saves" "wait_screen '(manual)'"
check "and says saved on the key bar, with no box over the panel" "barred screen saved && nobox screen"
check "the peek box shows the selected pane" "screen | grep -c 'PEEK · top-watch' >/dev/null"
# Every row is repainted right as p hides and shows it.
whole() { local s; s=$(screen); [[ ${s%%$'\n'*} == ╔* && ${s##*$'\n'} == *╝ ]] && seen 'PEEK · ' && seen 'MESSAGES'; }
check "the peek fills the space, the artwork gone" "seen '[p] hide' && seen 'ART · ' 0 && whole"
tm send-keys -t work:panel p
check "p hides the peek to its title, the artwork back" "wait_screen '[P]eek' && wait_screen 'ART · ' && seen '[p] hide' 0 && whole"
tm send-keys -t work:panel p
check "p shows it again" "wait_screen '[p] hide' && seen 'ART · ' 0 && whole"
tm send-keys -t work:panel p; wait_screen '[P]eek' >/dev/null
tm send-keys -t work:panel Down
check "the arrow keys move the selection" "wait_screen '[1.0] ▶'"
# The list goes round: Down past the last pane comes back to the first, Up past the first to the last.
tm send-keys -t work:panel Down
check "Down from the last pane selects the first" "wait_screen '[0.0] ▶'"
tm send-keys -t work:panel 0; wait_screen '[0.0] ▶' >/dev/null
tm send-keys -t work:panel Up
check "Up from the first pane selects the last" "wait_screen '[1.0] ▶' && seen '] ▶' && seen '[1.1]' 0"
# The vim keys: j is Down and k is Up, round the list the same way.
tm send-keys -t work:panel j
check "j moves the selection down (from the last, round to the first)" "wait_screen '[0.0] ▶' && seen '] ▶'"
tm send-keys -t work:panel k
check "k moves it up" "wait_screen '[1.0] ▶' && seen '] ▶'"
# Held arrows: quick to follow, nothing echoed, nothing scrolled.
tm send-keys -t work:panel Up Up
# rnow, usnow: the time in seconds with a fraction, and in µs (EPOCHREALTIME is bash 5's; date's %N
# stands in before it, as on a server's bash 4.2).
rnow() { echo "${EPOCHREALTIME:-$(date +%s.%6N)}"; }
usnow() { local t; t=$(rnow); echo "${t/./}"; }
quick() { local s; s=$(rnow); tm send-keys -t work:panel Down; for _ in $(seq 1 40); do screen | grep -cF "[$1] ▶" >/dev/null && break; sleep 0.05; done; awk -v a=$s -v b="$(rnow)" 'BEGIN{exit !(b - a < 1.0)}'; }
wait_screen '[0.0] ▶' >/dev/null
check "an arrow key moves the selection within a second" "quick 0.1"
for _ in 1 2 3 4 5 6; do tm send-keys -t work:panel Down Up; done; sleep 1.5
check "held arrows echo nothing onto the screen" "! screen | grep -cF '^[' >/dev/null"
check "and the frame never scrolls" "screen | head -1 | grep -c '^╔' >/dev/null"
tm send-keys -t work:panel m; sleep 0.5
check "M opens a box to write the message in, saying how to finish and back out" "wait_screen 'MESSAGE TO' && wait_screen 'Enter sends · Alt-Enter new line · Esc closes'"
tm send-keys -t work:panel -l 'never sent'; sleep 0.3
tm send-keys -t work:panel Escape
check "Esc backs out of a message" "barred screen 'message cancelled' && ! screen | grep -c 'MESSAGE TO' >/dev/null"
unbarred screen 'message cancelled' >/dev/null
tm send-keys -t work:panel m; wait_screen 'MESSAGE TO' >/dev/null # open first: Ctrl-C at the panel itself quits
tm send-keys -t work:panel -l 'never sent either'; sleep 0.3
tm send-keys -t work:panel C-c; sleep 1
check "Ctrl-C backs out too, and the panel stays open" "tm list-windows -F '#{window_name}' | grep -cx panel >/dev/null && barred screen 'message cancelled' && wait_screen 'C O N T R O L' && ! screen | grep -c 'MESSAGE TO' >/dev/null"
unbarred screen 'message cancelled' >/dev/null
check "nothing was sent" "! grep -qs 'never sent' $AGENT_SAY_MAILBOX"
# A paste into the box is text, its line breaks (CR, as a terminal sends them) included, never
# Enter: the box stays open. Long text scrolls, a long line wraps, PgUp goes back up.
{ for i in $(seq -w 1 40); do printf 'line %s\n' "$i"; done; for i in $(seq -f %04g 1 30); do printf 'w%s ' "$i"; done; } >"$T/paste.txt"
tm send-keys -t work:panel m; wait_screen 'Esc closes' >/dev/null
tm load-buffer -b ptest "$T/paste.txt"; tm paste-buffer -p -d -b ptest -t work:panel
check "a paste of many lines stays in the box, which scrolls to its end and wraps a long line" "wait_screen 'w0001' && screen | grep -c 'Esc closes' >/dev/null && screen | grep -cF '║ line 40' >/dev/null && ! screen | grep -cF '║ line 01' >/dev/null && ! screen | grep -c 'w0001.*w0030' >/dev/null"
tm send-keys -t work:panel PPage PPage PPage
check "PgUp goes back up to its first line" "wait_screen '║ line 01'"
tm send-keys -t work:panel Escape
check "and Esc still sends none of it, the box gone" "wait_ok '! screen | grep -c \"MESSAGE TO\" >/dev/null' && barred screen 'message cancelled' && ! screen | grep -cF '║ line' >/dev/null && ! grep -qs 'line 40' $AGENT_SAY_MAILBOX"
wait_screen 'C O N T R O L' >/dev/null
before=$(screen | grep -o 'ART · [a-z ]*' | head -1)
tm send-keys -t work:panel a
check "A switches the artwork ($before)" "for _ in \$(seq 1 20); do after=\$(screen | grep -o 'ART · [a-z ]*' | head -1); [[ -n \$after && \$after != '$before' ]] && break; sleep 0.2; done; [[ \$after != '$before' ]]"
check "and says nothing more: ART's title names it" "sleep 1.5 && nobox screen"
tm send-keys -t work:panel q; sleep 1
check "Q quits" "! tm list-windows -F '#{window_name}' | grep -cx panel >/dev/null"
# An arrow redraws from what was gathered: the links and saves aren't looked at again for it.
# A tmux that logs what it's asked shows it (the saves ask it for @revive-interval).
mkdir -p "$T/shim"
printf '#!/bin/sh\necho "$*" >>"%s/shim.log"\nexec %s "$@"\n' "$T" "$(command -v tmux)" >"$T/shim/tmux"
chmod +x "$T/shim/tmux"
tm new-window -d -t work -n navp "env PATH=$T/shim:$PATH REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=60 $PANEL"
nscreen() { tm capture-pane -p -t work:navp; }
wait_n() { for _ in $(seq 1 30); do nscreen | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
looks() { grep -c 'show-option -gqv @revive-interval' "$T/shim.log" 2>/dev/null; }
wait_n 'C O N T R O L' >/dev/null; sleep 0.5
tm send-keys -t work:navp 0; wait_n '[0.0] ▶' >/dev/null; sleep 0.3
l0=$(looks)
tm send-keys -t work:navp Down; wait_n '[0.1] ▶' >/dev/null
tm send-keys -t work:navp Down; wait_n '[1.0] ▶' >/dev/null
tm send-keys -t work:navp Up; wait_n '[0.1] ▶' >/dev/null; sleep 0.3
l1=$(looks)
check "an arrow redraws without looking at the links and saves again ($l0, $l1)" "(( l0 >= 1 && l1 == l0 ))"
tm send-keys -t work:navp a
check "any other key looks again" "for _ in \$(seq 1 20); do (( \$(looks) > l1 )) && break; sleep 0.2; done; (( \$(looks) > l1 ))"
tm kill-window -t work:navp

echo "help"
# Its own panel, with a stand-in browser opener and a stand-in installer: nothing here opens a
# browser or fetches anything.
mkdir -p "$T/stub"
printf '#!/bin/sh\nprintf "%%s\\n" "$1" >%s/opened\n' "$T" >"$T/stub/xdg-open"
chmod +x "$T/stub/xdg-open"
# The installer runs in a new tmux window, which takes the server's environment: the stand-in
# goes there too, so even if the panel failed to pass it along, the real one wouldn't run.
tm set-environment -g REVIVE_WORKFORCE_INSTALL_CMD "touch $T/installed"
tm set-environment -g REVIVE_E2E_INSTALL_CMD "touch $T/pw-installed"
tm set-environment -g REVIVE_CODEX_INSTALL_CMD "touch $T/cx-installed"
tm new-window -d -t work -n helpw "env PATH=$T/stub:$PATH REVIVE_WORKFORCE_INSTALL_CMD='touch $T/installed' REVIVE_E2E_INSTALL_CMD='touch $T/pw-installed' REVIVE_CODEX_INSTALL_CMD='touch $T/cx-installed' REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
hscreen() { tm capture-pane -p -t work:helpw; }
hwait() { for _ in $(seq 1 30); do hscreen | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
hgone() { for _ in $(seq 1 30); do hscreen | grep -cF -- "$1" >/dev/null || return 0; sleep 0.2; done; return 1; }
hpos() { hscreen | grep -o '[0-9]*-[0-9]* of [0-9]*' | tail -1; } # the bar's "first-last of all"
hwhole() { local s; s=$(hscreen); [[ ${s%%$'\n'*} == ╔* && ${s##*$'\n'} == *╝ ]]; }
hwait 'C O N T R O L'
check "the command bar offers ? for help" "hscreen | grep -cF '[?] help' >/dev/null"
tm send-keys -t work:helpw '?'
check "? opens the help page, with its banner" "hwait 'C H E A T   S H E E T' && hscreen | grep -c 'HELP · HOW TO USE REVIVE' >/dev/null"
check "in place of the pane list, under the panel's banner" "! hscreen | grep -c '✦ this panel\|PANES\|MESSAGES' >/dev/null &&hscreen | grep -c 'C O N T R O L' >/dev/null && hwhole"
# Left open, the page keeps the panel's clock: the agents' beacons take turns, live.
beacons() { local i seen=""; for i in 1 2 3 4 5 6; do seen+=$(tm capture-pane -p -e -t work:helpw | grep -o $'\e\\[38;5;22[67]m' | sort -u | tr -d '\n'); sleep 0.8; done; printf '%s' "$seen"; }
check "left open, its beacons blink in turn" "b=\$(beacons); [[ \$b == *'226m'* && \$b == *'227m'* ]]"
# A short pane, so there's a page to scroll through.
tm resize-window -t work:helpw -x 130 -y 24; sleep 1.5
p0=$(hpos)
check "it says how much of the page shows ($p0)" "[[ '$p0' == 1-* ]] && [[ \${p0##* } -gt \${p0%% *} ]]"
tm send-keys -t work:helpw Down
check "Down scrolls a line" "hwait '▲ 2-'"
tm send-keys -t work:helpw NPage; sleep 0.5
p1=$(hpos)
check "PgDn scrolls a page ($p1)" "(( \${p1%%-*} > 10 )) && hwhole"
tm send-keys -t work:helpw End; sleep 0.5
p2=$(hpos) last=${p2#*-} last=${last%% *}
check "End shows the bottom: the ads ($p2)" "[[ $last == \${p2##* } ]] && hscreen | grep -c 'Install e2e-proof-mcp' >/dev/null"
tm send-keys -t work:helpw Home
check "Home goes back to the top" "hwait ' 1-' && hscreen | grep -c 'C H E A T   S H E E T' >/dev/null"
# This short, there's no room to pin the ads under a few rows of words: they scroll with them.
check "too short to pin the ads, they scroll along with the words" "! hscreen | grep -c '╔═░▒▓' >/dev/null"
tm resize-window -t work:helpw -x 130 -y 40; sleep 1
tm send-keys -t work:helpw i
check "i asks before installing, showing what it would run" "hwait 'yes, run it' && hscreen | grep -c 'touch $T/installed' >/dev/null"
tm send-keys -t work:helpw n
check "n says no on the key bar, and nothing runs" "barred hscreen 'install cancelled · nothing was run' && sleep 1 && [[ ! -e $T/installed ]] && ! tm list-windows -F '#{window_name}' | grep -cx workforce >/dev/null"
check "and the help page stays open" "hscreen | grep -c 'HELP · HOW TO USE' >/dev/null && ! hscreen | grep -c 'yes, run it' >/dev/null"
tm send-keys -t work:helpw i; hwait 'yes, run it' >/dev/null
tm send-keys -t work:helpw y
installed() { for _ in $(seq 1 30); do [[ -e $T/installed ]] && return 0; sleep 0.2; done; return 1; }
check "y runs the installer in a new tmux window" "installed && tm list-windows -F '#{window_name}' | grep -cx workforce >/dev/null"
check "and says where on the key bar" "barred hscreen 'installing in the new tmux window: workforce' && hscreen | grep -c 'HELP · HOW TO USE' >/dev/null"
check "the help page still open" "hscreen | grep -c 'HELP · HOW TO USE' >/dev/null"
tm kill-window -t work:workforce 2>/dev/null
tm send-keys -t work:helpw e
check "e asks before installing e2e-proof-mcp, showing what it would run" "hwait \"This runs e2e-proof-mcp's installer\" && hscreen | grep -c 'touch $T/pw-installed' >/dev/null"
tm send-keys -t work:helpw y
pwinstalled() { for _ in $(seq 1 30); do [[ -e $T/pw-installed ]] && return 0; sleep 0.2; done; return 1; }
check "and y runs it in a new tmux window of its own" "pwinstalled && tm list-windows -F '#{window_name}' | grep -cx e2e-proof-mcp >/dev/null"
tm kill-window -t work:e2e-proof-mcp 2>/dev/null
tm send-keys -t work:helpw c
check "c asks before installing Codex Workforce, showing what it would run" "hwait \"This runs Codex Workforce's installer\" && hscreen | grep -c 'touch $T/cx-installed' >/dev/null"
tm send-keys -t work:helpw y
cxinstalled() { for _ in $(seq 1 30); do [[ -e $T/cx-installed ]] && return 0; sleep 0.2; done; return 1; }
check "and y runs it in a new tmux window of its own" "cxinstalled && tm list-windows -F '#{window_name}' | grep -cx codex-workforce >/dev/null"
tm kill-window -t work:codex-workforce 2>/dev/null
# Tall enough, the ads stay put at the bottom and only the words above them scroll.
tm resize-window -t work:helpw -x 160 -y 50; sleep 1.5
tm send-keys -t work:helpw Home; sleep 0.5
hfoot() { hscreen | grep -n '' | sed -n '/╔═░▒▓/,$p' | head -n -3; } # the ads, with their row numbers
f0=$(hfoot) q0=$(hpos)
check "a taller page pins the ads at the bottom, just above the bar ($q0)" "[[ -n \$f0 && \$q0 == 1-* ]] && hscreen | tail -5 | head -1 | grep -c '╚═*╝░' >/dev/null && hscreen | grep -c 'C H E A T   S H E E T' >/dev/null"
check "and its counter counts only the words above them" "(( \${q0##* } < \${p0##* } )) && [[ \$(hscreen | grep -o '[0-9]*-[0-9]* of [0-9]* ▼') ]]"
tm send-keys -t work:helpw j
check "j scrolls the words, and the ads stay on the same rows" "hwait '▲ 2-' && [[ \$(hfoot) == \"\$f0\" ]]"
tm send-keys -t work:helpw NPage; sleep 0.5
q1=$(hpos)
check "so does PgDn ($q1)" "(( \${q1%%-*} > 2 )) && [[ \$(hfoot) == \"\$f0\" ]] && hwhole && ! hscreen | grep -c 'C H E A T   S H E E T' >/dev/null"
tm send-keys -t work:helpw End; sleep 0.5
q2=$(hpos) last=${q2#*-} last=${last%% *}
check "End shows the last of the words, the ads still under them ($q2)" "[[ $last == \${q2##* } ]] && [[ \$(hfoot) == \"\$f0\" ]]"
tm send-keys -t work:helpw i
check "and their buttons still work there: i asks" "hwait 'yes, run it'"
tm send-keys -t work:helpw n
check "n says no" "barred hscreen 'install cancelled' && [[ \$(hfoot) == \"\$f0\" ]]"
tm resize-window -t work:helpw -x 90 -y 30; sleep 1.5
check "a resize redraws it to the new size" "hwhole && [[ \$(hscreen | head -1 | awk '{print length}') == 90 && \$(hscreen | wc -l) == 30 ]] && hscreen | grep -c 'HELP · HOW TO USE' >/dev/null"
tm resize-window -t work:helpw -x 130 -y 40; sleep 0.5
tm send-keys -t work:helpw x
check "x closes it, back to the panes" "hgone 'HELP · HOW TO USE' && hwait 'PANES' && hscreen | grep -c 'this panel' >/dev/null"
tm send-keys -t work:helpw '?'; hwait 'HELP · HOW TO USE' >/dev/null
tm send-keys -t work:helpw Escape
check "Esc closes it too" "hgone 'HELP · HOW TO USE' && hwait 'PANES'"
tm send-keys -t work:helpw q; sleep 1
# The page drawn by itself at a few widths: every line fills the frame exactly.
hframe() { tm run-shell "REVIVE_PANEL_HELP=1 COLUMNS=$1 LINES=200 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain; }
for c in 60 80 100 160; do
	out=$(hframe $c)
	w=$((c < 80 ? 80 : c)) # the panel is never narrower than 80
	check "the help page fits $c columns ($(awk '{w[length]=1} END{for (k in w) printf "%s ", k}' <<<"$out"))" "grep -q 'Claude Workforce' <<<\"\$out\" && [[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '$w ' ]]"
	# Fitting by being cut short doesn't count: nothing on the page itself ends in a …
	# Its two install buttons side by side where the box has room, one over the other where not.
	b=$(grep -c 'i   Claude Workforce' <<<"$out"); [[ $(grep -c 'i   Claude Workforce .*c   Codex Workforce' <<<"$out") == 1 ]] && b=side
	check "its Workforce buttons are both there at $c ($b)" "grep -q 'c   Codex Workforce' <<<\"\$out\" && [[ $c != 100 || $b == side ]]"
	check "and none of its lines is cut short at $c" "! sed -n '/HELP · HOW TO USE/,\$p' <<<\"\$out\" | grep -c '…' >/dev/null"
	# That's with the ads pinned under the words (200 lines leaves room). Too short for that,
	# everything scrolls together, and fits the same.
	out=$(tm run-shell "REVIVE_PANEL_HELP=1 COLUMNS=$c LINES=24 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
	check "and fits $c columns too short to pin the ads" "! grep -q '╔═░▒▓' <<<\"\$out\" && [[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '$w ' ]]"
done
# The pictures .art puts by the sections: beside the words on a wide page, above them on a
# narrow one, whole either way.
talk='██▄█▄██       ░░▒▒▓▓██►   ██▄█▄██' sat='█▒█▒█▒█▒█══███████══█▒█▒█▒█▒█'
out=$(hframe 160)
check "at 160 columns two agents talk beside the first section" "grep -q '[a-z][.,]* .*$talk' <<<\"\$out\""
check "and a satellite, alone, beside the second" "grep -q '\\(server\\|tmux\\)\\. .*$sat' <<<\"\$out\" && ! grep -q '░▒▓█▓▒░' <<<\"\$out\""
# The pictures start under their titles: the titles' rules run the whole way, nothing on them.
check "the pictures stay off their titles' rows" "! grep -qE '(Get your agents talking|Talk to your servers too).*(▄|▪)' <<<\"\$out\" && grep -q 'Talk to your servers too.*┄┄┄ *║\$' <<<\"\$out\""
# The words that scroll have a scroll bar at their right, and the key bar says j/k scroll too.
out=$(tm run-shell "REVIVE_PANEL_HELP=1 COLUMNS=160 LINES=40 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "a scroll bar shows there's more, and j/k are on the key bar" "grep -q '▲║\$' <<<\"\$out\" && grep -q '▼║\$' <<<\"\$out\" && grep -q '▓║\$' <<<\"\$out\" && grep -qF '[↑↓/j/k] scroll' <<<\"\$out\""
out=$(hframe 100)
check "at 100 they still fit beside the words" "grep -q '[a-z][.,]* .*$talk' <<<\"\$out\" && grep -q '\\(server\\|tmux\\)\\. .*$sat' <<<\"\$out\""
out=$(hframe 80)
check "at 80 they go above the words instead" "grep -q '^║  $talk  *║\$' <<<\"\$out\" && grep -q '^║   $sat  *║\$' <<<\"\$out\" && ! grep -q 'Got agents.*█▒█' <<<\"\$out\""
# The satellite's light blinks with the panel's clock: lit one tick in three, dark between.
lit() { tm run-shell "REVIVE_PANEL_TICK=$1 REVIVE_PANEL_HELP=1 COLUMNS=160 LINES=200 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | grep -c $'\e\\[38;5;196m'; }
check "the satellite's light comes on now and then, and is dark between" "[[ \$(lit 0) -ge 1 && \$(lit 1) == 0 && \$(lit 2) == 0 && \$(lit 3) -ge 1 ]]"
beacon() { tm run-shell "REVIVE_PANEL_TICK=$1 REVIVE_PANEL_HELP=1 COLUMNS=160 LINES=200 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | grep -c $'\e\\[38;5;'"$2"'m'; }
check "the two agents' beacons take turns" "[[ \$(beacon 0 226) -ge 1 && \$(beacon 0 227) == 0 && \$(beacon 1 226) == 0 && \$(beacon 1 227) -ge 1 ]]"
# A few suggestions to get going, not a reference: the keys are on the panel already.
out=$(hframe 160)
check "it has no key reference or column list" "! grep -qiE 'key reference|What the columns mean|Remember the old BBS|^║ +\\[[^]]+\\] {2,}[A-Z]' <<<\"\$out\" && grep -q 'shop-dev' <<<\"\$out\" && grep -qF '[B]ridge it' <<<\"\$out\""
# At 160x65 it all fits on one screen: every word above the ads, the ads whole at the bottom.
out=$(tm run-shell "REVIVE_PANEL_HELP=1 COLUMNS=160 LINES=65 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
hp=$(grep -o '[0-9]*-[0-9]* of [0-9]*' <<<"$out" | tail -1)
check "at 160x65 it fits on one screen ($hp), the ads whole at the bottom" "[[ \$hp == 1-* && \${hp%% of*} == 1-\${hp##* } ]] && tail -5 <<<\"\$out\" | head -1 | grep -c '╚═*╝░' >/dev/null && grep -q 'C H E A T   S H E E T' <<<\"\$out\""
# Its counter counts the words alone: the whole page (as a short one counts it) less the ads,
# which run from the blank row over their tops to the shadow under them.
all=$(tm run-shell "REVIVE_PANEL_HELP=1 COLUMNS=160 LINES=24 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain | grep -o '[0-9]*-[0-9]* of [0-9]*' | tail -1)
ads=$(($(wc -l <<<"$out") - $(grep -n '╔═░▒▓' <<<"$out" | head -1 | cut -d: -f1) - 1))
check "and its counter counts only the words ($hp; the whole page is $all, the ads $ads rows)" "(( \${hp##* } + ads == \${all##* } ))"

echo "context left"
# Stand-in agents (copies of bash named claude and codex) with the records the real ones keep:
# Claude Code's session record and transcript, and a Codex rollout file held open.
H=$T/home
mkdir -p "$H/.claude/sessions" "$H/.claude/projects/-w" "$H/.codex/sessions/2026/01/01" "$T/bin"
cp "$(command -v bash)" "$T/bin/claude"; cp "$(command -v bash)" "$T/bin/codex"
ro=$H/.codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-x.jsonl
{
	echo '{"type":"event_msg","payload":{"type":"token_count","info":null}}'
	echo '{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":200000},"model_context_window":250000}}}'
	echo '{"type":"event_msg","payload":{"type":"token_count","info":null}}'
} >"$ro"
tm new-window -d -t work -n cl "$T/bin/claude -c 'sleep 300; :'"
tm new-window -d -t work -n cx "$T/bin/codex -c 'exec 3<$ro; sleep 300; :'"
tm new-window -d -t work -n cl2 "$T/bin/claude -c 'sleep 300; :'"
sleep 0.5
clpid=$(tm display -p -t work:cl '#{pane_pid}')
printf '{"pid":%s,"sessionId":"s-1","status":"idle"}\n' "$clpid" >"$H/.claude/sessions/$clpid.json"
{
	echo '{"type":"assistant","message":{"model":"claude-haiku-4-5","usage":{"input_tokens":5,"cache_read_input_tokens":40000,"cache_creation_input_tokens":5000}}}'
	echo '{"type":"assistant","isSidechain":true,"message":{"model":"claude-haiku-4-5","usage":{"input_tokens":190000}}}'
	echo '{"type":"assistant","message":{"model":"<synthetic>","usage":{"input_tokens":0}}}'
	echo '{"type":"user","message":{"content":"the word \"usage\" in a message"}}'
} >"$H/.claude/projects/-w/s-1.jsonl"
cframe() { tm run-shell "HOME=$H REVIVE_PANEL_PEEK=0 COLUMNS=${1:-130} LINES=45 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain; }
out=$(cframe)
check "a CTX LEFT column follows MEM" "grep -q 'MEM  CTX LEFT' <<<\"\$out\""
check "Claude Code's context left, from its transcript's last turn (45k of 200k: 77% left)" "grep -q 'claude .*M  ███▓· *77%' <<<\"\$out\""
check "Codex's, from the rollout file it holds open (200k of 250k)" "grep -q 'codex .*M  █···· *20%' <<<\"\$out\""
check "an agent with no record shows a dash" "[[ \$(grep -c 'claude .*·····    –' <<<\"\$out\") == 1 ]]"
check "a shell shows nothing there" "grep 'bash *· shell' <<<\"\$out\" | grep -cv '–\\|%.*%' >/dev/null"
out=$(cframe 80)
check "it stays in the narrowest panel" "grep -q 'codex .* 20% *║' <<<\"\$out\" && [[ \$(awk '{w[length]=1} END{for (k in w) n++; print n}' <<<\"\$out\") == 1 ]]"
# The columns fill the row at any width: CTX LEFT ends at the panel's right edge, no row is
# wider than the panel, and GIT has whatever room is spare.
for c in 80 120 160 200; do
	out=$(cframe "$c")
	check "at $c columns CTX LEFT ends at the right edge, and no row is wider" "grep -q 'codex .* 20% ║\$' <<<\"\$out\" && [[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '$c ' ]]"
done
# A two-digit window widens the # column to its label, and every row still fits exactly, the
# names still in one column under NAME.
tm new-window -d -t work:12 -n twelve "sleep 300"; sleep 0.5
namecol() { awk '/ NAME /{print index($0, " NAME ") + 1} /\[12\.0\]/{print index($0, "---")}' <<<"$1" | sort -u | wc -l; }
for c in 80 120 160 200; do
	out=$(cframe "$c")
	check "at $c columns a [12.0] label fits, its name under NAME, every row exactly $c wide" "grep -q '║ \[12\.0\] ' <<<\"\$out\" && [[ \$(namecol \"\$out\") == 1 ]] && grep -q 'codex .* 20% ║\$' <<<\"\$out\" && [[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '$c ' ]]"
done
# An unnamed pane's NAME is ---: [12.0] already says where it is. With a second tmux session,
# [12.0] could be in either, so its session's name instead. Every row still exactly fits.
out=$(cframe 130)
check "an unnamed pane's NAME is ---, not its place again" "grep -q '\[12\.0\]   --- ' <<<\"\$out\" && ! grep -q 'work:12' <<<\"\$out\""
tm new-session -d -s other -x 80 -y 24 "sleep 300"; sleep 0.5
for c in 80 120 160 200; do
	out=$(cframe "$c")
	check "at $c columns with two sessions, an unnamed pane's NAME is its session, every row exactly $c wide" "grep -q '\[12\.0\]   work ' <<<\"\$out\" && grep -q '\[0\.0\] .. other ' <<<\"\$out\" && ! grep -q -- '\] *--- ' <<<\"\$out\" && [[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '$c ' ]]"
done
tm kill-session -t other
tm kill-window -t work:twelve
gitw() { cframe "$1" | awk '/ NAME .* GIT /{print index($0, " CPU") - index($0, " GIT"); exit}'; }
check "a panel 70 columns wider gives GIT all 70 ($(gitw 160) -> $(gitw 230))" "[[ -n \$(gitw 160) ]] && (( \$(gitw 230) == \$(gitw 160) + 70 ))"
echo '{"type":"assistant","message":{"model":"claude-opus-5-5","usage":{"input_tokens":500000}}}' >>"$H/.claude/projects/-w/s-1.jsonl"
out=$(cframe)
check "a Claude 5 model has a million-token window (500k: 50% left)" "grep -q 'claude .* 50%' <<<\"\$out\""
# A compaction after the last turn: what it kept is the context used, until the next turn. A
# subagent's compaction isn't the session's.
compacted() { printf '{"isSidechain":%s,"type":"system","subtype":"compact_boundary","compactMetadata":{"trigger":"manual","preTokens":500000,"postTokens":%s}}\n' "$1" "$2" >>"$H/.claude/projects/-w/s-1.jsonl"; }
compacted false 100000
compacted true 900000
out=$(cframe)
check "after a compaction, what it kept (100k of a million: 90% left)" "grep -q 'claude .* 90%' <<<\"\$out\""
echo '{"type":"assistant","message":{"model":"claude-haiku-4-5","usage":{"input_tokens":300000}}}' >>"$H/.claude/projects/-w/s-1.jsonl"
compacted false 50000
out=$(cframe)
check "a session past 200k before its compaction keeps its million-token window (50k: 95% left)" "grep -q 'claude .* 95%' <<<\"\$out\""
echo '{"type":"assistant","message":{"model":"claude-opus-5-5","usage":{"input_tokens":500000}}}' >>"$H/.claude/projects/-w/s-1.jsonl"
out=$(cframe)
check "the next turn counts again (500k: 50% left)" "grep -q 'claude .* 50%' <<<\"\$out\""
rows=$(tm run-shell "HOME=$H REVIVE_DIR=$REVIVE_DIR bash $ROOT/scripts/panel.sh --rows")
check "--rows gives each pane's context left on a line of its own, before its row" "grep -A2 '^#ctx %[0-9]* 20$' <<<\"\$rows\" | grep -c $'\x1fcodex\x1f' >/dev/null"
# Codex 0.167 on holds no rollout open (a daemon outside the pane writes it): its rollout is the
# one under its own CODEX_HOME (from its environment, not the panel's) for its folder, started
# since it did. One for another folder, though newer, is no one else's.
CX=$T/cxhome
mkdir -p "$CX/sessions/2026/01/02" "$T/cxw" "$T/cxo"
tm new-window -d -t work -n cx2 -c "$T/cxw" "env CODEX_HOME=$CX $T/bin/codex -c 'sleep 300; :'"
tm new-window -d -t work -n cx3 -c "$T/cxo" "env CODEX_HOME=$CX $T/bin/codex -c 'sleep 300; :'"
sleep 1.5
cxmeta() { printf '{"type":"session_meta","payload":{"id":"%s","timestamp":"%s","cwd":"%s","originator":"codex-tui"}}\n' "$1" "$(date -u +%Y-%m-%dT%H:%M:%S.123Z)" "$2"; }
cxtok() { printf '{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":%s},"model_context_window":%s}}}\n' "$1" "$2"; }
{ cxmeta a "$(cd "$T/cxw" && pwd -P)"; cxtok 100000 400000; } >"$CX/sessions/2026/01/02/rollout-2026-01-02T00-00-00-a.jsonl"
sleep 1
{ cxmeta b "$(cd "$T" && pwd -P)/elsewhere"; cxtok 150000 250000; } >"$CX/sessions/2026/01/02/rollout-2026-01-02T00-00-01-b.jsonl"
out=$(cframe 160)
check "Codex holding no rollout open: its own, by its CODEX_HOME and folder (100k of 400k: 75%)" "[[ \$(grep -c 'codex .* 75% ║' <<<\"\$out\") == 1 ]]"
check "a rollout for another folder isn't used: a dash" "[[ \$(grep -c 'codex .*·····    – ║' <<<\"\$out\") == 1 ]] && ! grep -q 'codex .* 40% ║' <<<\"\$out\""
# Its sign-in in its CODEX_HOME says which account it is: the address its id_token names
# (base64url, unpadded), up to the @, cut to 12, as a Claude Code's is.
b64u() { printf '%s' "$1" | base64 | tr '+/' '-_' | tr -d '=\n'; }
printf '{"auth_mode":"chatgpt","tokens":{"id_token":"%s.%s.sig"}}\n' "$(b64u '{"alg":"RS256"}')" "$(b64u '{"email":"codex.fixture@example.com","name":"??>"}')" >"$CX/auth.json"
rows=$(tm run-shell "HOME=$H REVIVE_DIR=$REVIVE_DIR bash $ROOT/scripts/panel.sh --rows")
check "a Codex's account, from the sign-in in its CODEX_HOME, on a line before its row" "[[ \$(grep -c '^#acct %[0-9]* codex\.fixtur\$' <<<\"\$rows\") == 2 ]] && grep -A4 '^#acct %[0-9]* codex\.fixtur\$' <<<\"\$rows\" | grep -c $'\x1fcodex\x1f' >/dev/null"
out=$(cframe 200)
check "and shows under ACCOUNT" "grep -q ' ACCOUNT ' <<<\"\$out\" && [[ \$(grep -c ' codex\.fixtur .* codex ' <<<\"\$out\") == 2 ]]"
rm -f "$CX/auth.json"
# A second codex in the same folder, started later, has the rollout started since it did; the
# first keeps its own. A `codex resume` has the older one it goes on writing.
sleep 2.5
tm new-window -d -t work -n cx4 -c "$T/cxw" "env CODEX_HOME=$CX $T/bin/codex -c 'sleep 300; :'"
mkdir -p "$T/cxr"
tm new-window -d -t work -n cx5 -c "$T/cxr" "env CODEX_HOME=$CX $T/bin/codex -c 'sleep 300; :' resume"
sleep 1.5
{ cxmeta c "$(cd "$T/cxw" && pwd -P)"; cxtok 50000 250000; } >"$CX/sessions/2026/01/02/rollout-2026-01-02T00-00-02-c.jsonl"
{ printf '{"type":"session_meta","payload":{"id":"r","timestamp":"2026-01-01T00:00:00.000Z","cwd":"%s"}}\n' "$(cd "$T/cxr" && pwd -P)"; cxtok 100000 250000; } >"$CX/sessions/2026/01/02/rollout-2026-01-01T00-00-00-r.jsonl"
out=$(cframe 160)
check "two codex in one folder: each its own rollout (75% and 80%), none twice" "[[ \$(grep -c 'codex .* 75% ║' <<<\"\$out\") == 1 && \$(grep -c 'codex .* 80% ║' <<<\"\$out\") == 1 ]]"
check "a codex resume: the older rollout it writes (60%)" "[[ \$(grep -c 'codex .* 60% ║' <<<\"\$out\") == 1 ]]"
tm kill-window -t work:cx2; tm kill-window -t work:cx3; tm kill-window -t work:cx4; tm kill-window -t work:cx5
# A Codex waiting on agents it started shows "Waiting for ..." over an empty prompt, nothing
# that reads as working: its rollout's wait_agent call with no output yet is WORKING. Once
# answered, or the turn interrupted, or the call from before it started: WAITING ON YOU.
mkdir -p "$T/cxa" "$CX/sessions/2026/01/03"
tm new-window -d -t work -n cxa -c "$T/cxa" "env CODEX_HOME=$CX $T/bin/codex -c 'sleep 300; :'"
sleep 1.5
cxa=$CX/sessions/2026/01/03/rollout-2026-01-03T00-00-00-w.jsonl
cxnow() { date -u +%Y-%m-%dT%H:%M:%S.123Z; }
cxwait() { printf '{"timestamp":"%s","type":"response_item","payload":{"type":"function_call","name":"wait_agent","namespace":"multi_agent_v1","arguments":"{\\"targets\\": [\\"01a1d584-4b35-73e1-9fae-fd6021602908\\"]}","call_id":"%s"}}\n' "${2:-$(cxnow)}" "$1" >>"$cxa"; }
cxout() { printf '{"timestamp":"%s","type":"response_item","payload":{"type":"function_call_output","call_id":"%s","output":"{\\"status\\":{},\\"timed_out\\":true}"}}\n' "$(cxnow)" "$1" >>"$cxa"; }
{ cxmeta w "$(cd "$T/cxa" && pwd -P)"; cxtok 50000 250000; printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_started"}}\n' "$(cxnow)"; } >"$cxa"
cxwait c1
# The agent it waits on writes a rollout of its own, for the same folder and newer: not the pane's.
sleep 1
{ printf '{"type":"session_meta","payload":{"id":"k","parent_thread_id":"w","timestamp":"%s","cwd":"%s","originator":"codex-tui","source":{"subagent":{"thread_spawn":{"parent_thread_id":"w","depth":1}}},"thread_source":"subagent"}}\n' "$(cxnow)" "$(cd "$T/cxa" && pwd -P)"; cxtok 200000 250000; } >"$CX/sessions/2026/01/03/rollout-2026-01-03T00-00-01-k.jsonl"
out=$(cframe 160)
check "a Codex waiting on its agents (a wait_agent call unanswered) is WORKING" "[[ \$(grep -c 'codex *. WORKING ' <<<\"\$out\") == 1 ]]"
check "its context left is its own (80%), not that of the agent it waits on (20%)" "grep -q 'codex *. WORKING .* 80% ║' <<<\"\$out\""
cxout c1
out=$(cframe 160)
check "the wait answered: WAITING ON YOU again" "[[ \$(grep -c 'codex *. WORKING ' <<<\"\$out\") == 0 ]] && grep -q 'codex *◆ WAITING ON YOU' <<<\"\$out\""
cxwait c2
out=$(cframe 160)
check "waiting again after a timed-out wait: WORKING" "[[ \$(grep -c 'codex *. WORKING ' <<<\"\$out\") == 1 ]]"
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"turn_aborted","reason":"interrupted"}}\n' "$(cxnow)" >>"$cxa"
out=$(cframe 160)
check "the turn interrupted while waiting: not WORKING" "[[ \$(grep -c 'codex *. WORKING ' <<<\"\$out\") == 0 ]]"
cxwait c3 2026-01-01T00:00:00.000Z
out=$(cframe 160)
check "a wait call from before the codex started isn't its own: not WORKING" "[[ \$(grep -c 'codex *. WORKING ' <<<\"\$out\") == 0 ]]"
# Stopped at its usage limit: its rollout's last turn complete with the error
# usage_limit_exceeded, as Codex 0.171 writes it (the message's time has no date; its token
# counts say when each limit resets, to the second, and its plan). LIMIT and when it lifts,
# though it was waiting on its agents before; READY TO RESUME once that's past, or its plan
# has changed since; as before once it goes on.
# limlabel EPOCH [LATER]: the STATE cell's words for a limit lifting then, as the panel says it
# LATER seconds from now: the time left, counting down in whole minutes rounded up (12m, 3h
# 20m, past a day 2d 4h). limre EPOCH: the words now or a minute on (a frame drawn a moment
# after), as an ERE.
limlabel() {
	local s=$(($1 - $(date +%s) - ${2:-0})) m d h t
	((s < 0)) && s=0
	m=$(((s + 59) / 60)) d=$((m / 1440)) h=$((m % 1440 / 60)) m=$((m % 60))
	if ((d)); then t=${d}d; ((h)) && t+=" ${h}h"
	elif ((h)); then t=${h}h; ((m)) && t+=" ${m}m"
	else t=${m}m; fi
	echo "◷ BACK IN $t"
}
limre() { echo "($(limlabel "$1")|$(limlabel "$1" 60))"; }
# cxmsg EPOCH: Codex's message for a limit lifting then ("Nov 25th, 2026 3:04 PM" another day).
cxmsg() {
	local d t=$(date -d "@$1" '+%-I:%M %p')
	if [[ $(date -d "@$1" +%F) != "$(date +%F)" ]]; then
		d=$(date -d "@$1" +%-d)
		case $d in 1 | 21 | 31) d+=st ;; 2 | 22) d+=nd ;; 3 | 23) d+=rd ;; *) d+=th ;; esac
		t="$(date -d "@$1" +%b) $d, $(date -d "@$1" +%Y) $t"
	fi
	printf 'You’ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/settings/usage to purchase more credits or try again at %s.' "$t"
}
cxlimit() { # cxlimit RESET-EPOCH [AT-ISO] [PLAN]: the turn ends at the limit (a fixture from a real rollout)
	printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","limit_name":null,"primary":{"used_percent":98.0,"window_minutes":300,"resets_at":%s},"secondary":{"used_percent":16.0,"window_minutes":10080,"resets_at":%s},"credits":{"has_credits":false,"unlimited":false,"balance":"0"},"individual_limit":null,"spend_control_reached":null,"plan_type":"%s","rate_limit_reached_type":null}}}\n' "${2:-$(cxnow)}" "$1" $(($1 + 50000)) "${3:-plus}" >>"$cxa"
	printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_complete","turn_id":"t","last_agent_message":null,"error":{"message":"%s","codex_error_info":"usage_limit_exceeded"}}}\n' "${2:-$(cxnow)}" "$(cxmsg "$1")" >>"$cxa"
}
lim=$((($(date +%s) + 7200) / 60 * 60 + 55)) # as the real one: 55 s into the minute its message names
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_started"}}\n' "$(cxnow)" >>"$cxa"
cxwait c4
cxout c4
cxlimit "$lim"
out=$(cframe 160)
check "a Codex stopped at its usage limit after waiting on its agents: LIMIT and when it lifts, not WORKING" "grep -qE 'codex     $(limre "$lim")' <<<\"\$out\" && ! grep -q 'codex *. WORKING ' <<<\"\$out\""
rows=$(tm run-shell "HOME=$H REVIVE_DIR=$REVIVE_DIR bash $ROOT/scripts/panel.sh --rows")
check "--rows: a line before its row with the seconds until it lifts, the row saying waiting" "grep -A3 '^#limit %[0-9]* 7[0-9][0-9][0-9] 0\$' <<<\"\$rows\" | grep -c $'\x1fcodex\x1fwaiting\x1f' >/dev/null"
# Another day (a weekly limit): the countdown in days and hours ("2d 23h"), on a wide panel and a
# narrow one alike, every row still exactly the frame's width.
far=$((($(date +%s) + 3 * 86400) / 3600 * 3600 + 295))
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_started"}}\n' "$(cxnow)" >>"$cxa"
cxlimit "$far"
out=$(cframe 160)
check "a limit lifting another day: the countdown in days and hours ($(limlabel "$far"))" "grep -qE 'codex     $(limre "$far")' <<<\"\$out\" && grep -q 'codex .*◷ BACK IN [0-9]d' <<<\"\$out\" && [[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '160 ' ]]"
out=$(cframe 100)
check "and on a narrow panel, whole ($(limlabel "$far"))" "grep -qE '$(limre "$far")' <<<\"\$out\" && [[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '100 ' ]]"
# Three days to the hour: days and hours only, never minutes.
far=$(($(date +%s) / 3600 * 3600 + 3 * 86400))
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_started"}}\n' "$(cxnow)" >>"$cxa"
cxlimit "$far"
out=$(cframe 100)
check "days out: days and hours, no minutes ($(limlabel "$far"))" "grep -qE '$(limre "$far")' <<<\"\$out\" && ! grep -q 'codex .*◷.*[0-9]m ' <<<\"\$out\""
# An older Codex's error event, its wait call still unanswered: the limit outranks the wait.
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_started"}}\n' "$(cxnow)" >>"$cxa"
cxwait c5
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"error","message":"%s"}}\n' "$(cxnow)" "$(cxmsg "$lim")" >>"$cxa"
out=$(cframe 160)
check "a usage limit outranks a wait on its agents still unanswered" "grep -qE 'codex     $(limre "$lim")' <<<\"\$out\" && ! grep -q 'codex *. WORKING ' <<<\"\$out\""
# Its message's time only (no token counts), written three hours ago for two hours ago: the time
# is the next one after the message, not after now, so it has lifted.
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_started"}}\n' "$(cxnow)" >>"$cxa"
past=$(($(date +%s) - 7200))
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_complete","error":{"message":"%s","codex_error_info":"usage_limit_exceeded"}}}\n' "$(date -u -d '-3 hours' +%Y-%m-%dT%H:%M:%S.123Z)" "$(cxmsg "$past")" >>"$cxa"
out=$(cframe 160)
check "its time passed (written 3 h ago for 2 h ago): READY TO RESUME, in WAITING ON YOU's bold lime" "grep -q 'codex *◆ READY TO RESUME' <<<\"\$out\""
# Its plan now, from its sign-in, other than the one the rollout gave when it was hit: an upgrade.
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_started"}}\n' "$(cxnow)" >>"$cxa"
cxlimit "$lim"
printf '{"auth_mode":"chatgpt","tokens":{"id_token":"%s.%s.sig"}}\n' "$(b64u '{"alg":"RS256"}')" "$(b64u '{"email":"codex.fixture@example.com","https://api.openai.com/auth":{"chatgpt_plan_type":"plus"}}')" >"$CX/auth.json"
out=$(cframe 160)
check "the same plan in its sign-in: still LIMIT" "grep -qE 'codex     $(limre "$lim")' <<<\"\$out\""
printf '{"auth_mode":"chatgpt","tokens":{"id_token":"%s.%s.sig"}}\n' "$(b64u '{"alg":"RS256"}')" "$(b64u '{"email":"codex.fixture@example.com","https://api.openai.com/auth":{"chatgpt_plan_type":"pro"}}')" >"$CX/auth.json"
out=$(cframe 160)
check "its plan changed since (plus to pro): READY · NEW PLAN" "grep -q 'codex *◆ READY · NEW PLAN' <<<\"\$out\""
rows=$(tm run-shell "HOME=$H REVIVE_DIR=$REVIVE_DIR bash $ROOT/scripts/panel.sh --rows")
check "--rows: its #limit line says the plan changed" "grep -q '^#limit %[0-9]* [0-9]* 1\$' <<<\"\$rows\""
rm -f "$CX/auth.json"
# It goes on (a new turn): the limit is over, whatever its screen still shows.
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_started"}}\n' "$(cxnow)" >>"$cxa"
out=$(cframe 160)
check "a new turn after the limit: no LIMIT or READY" "! grep -q 'codex *◷ \|codex *◆ READY' <<<\"\$out\""
tm kill-window -t work:cxa
# Pi (1.10.0): its editor sits between two rules, its work border says "── ⠸ Working ──",
# and its dialogs end in "escape/ctrl+c cancel". A stand-in TUI (bash named pi) shows captured
# screens; its session file lives in an explicit session store, matched by its pane title.
piw=$T/piw; mkdir -p "$piw" "$T/pi-store"
piw=$(cd "$piw" && pwd -P)
cp "$(command -v bash)" "$T/bin/pi"
cat >"$T/pi-store/2026-01-02T03-04-05-678Z_pi-fixture-id.jsonl" <<PIJSON
{"type":"session","version":3,"id":"pi-fixture-id","timestamp":"2026-01-02T03:04:05.678Z","cwd":"$piw"}
{"type":"session_info","id":"x","parentId":null,"timestamp":"2026-01-02T03:04:06.000Z","name":"Pi fixture"}
PIJSON
touch -d '-2 hours' "$T/pi-store/2026-01-02T03-04-05-678Z_pi-fixture-id.jsonl"
printf '%s\n' 'Would you like to proceed? Do you want to run it?' '────────────────────────────────────────────────────────' '' '────────────────────────────────────────────────────────' '/tmp/pi' '250K (25.0%) • 10 tok/s  model • low' >"$T/pi-idle.txt"
printf '%s\n' 'x' '── ⠸ Working ────────────────────────────────────────────────────────' '' '────────────────────────────────────────────────────────' '/tmp/pi' '0.3%/1.0M (auto)  model • high' >"$T/pi-work.txt"
printf '%s\n' ' Trust project folder?' ' /tmp/pi' '' ' → Trust' '   Do not trust' '' ' ↑↓ navigate  enter select  escape/ctrl+c cancel' '' '────────────────────────────────────────────────────────' >"$T/pi-trust.txt"
printf '%s\n' '→ ✓ model [provider] · default' '    other model' '' '  Enter to select · Ctrl+S to set as default · Escape/Ctrl+C to cancel' '────────────────────────────────────────────────────────' '/tmp/pi' '0.3%/1.0M (auto)  model • high' >"$T/pi-model.txt"
pistate() { bash -c 'eval "$(grep -E "^(Q_RE|W_RE)=" "$1")"; source <(sed -n "/^lines_state() {/,/^}/p" "$1")
	mapfile -t SL <"$2"; lines_state SL; echo "$LSTATE"' _ "$ROOT/scripts/panel.sh" "$1"; }
check "a Pi at its prompt, its transcript asking a question, is waiting, not asking" "[[ \$(pistate $T/pi-idle.txt) == waiting ]]"
check "a Pi saying Working in its border is working" "[[ \$(pistate $T/pi-work.txt) == working ]]"
check "Pi's trust dialog (escape/ctrl+c cancel) is asking" "[[ \$(pistate $T/pi-trust.txt) == asking ]]"
check "Pi's model picker (Enter to select / Escape/Ctrl+C to cancel) is asking, not its prompt" "[[ \$(pistate $T/pi-model.txt) == asking ]]"
# Pi 1.12.0's own dialogs (captured; its folder and model made up): ctx.ui.select (qsel, and
# qlong: 14 choices, one wrapped, a scroll counter), confirm (qcon), input (qinp: "> typed" is
# its text box), editor (qedi: rules inside it), an idle Pi (an extension's status line under
# its footer, a question in its transcript), and the dialogs of Pi's example tools, which
# extensions copy (eq*: "> 2." its cursor, "Type something." opening a box of its own).
awk -v d="$T" '/^=== /{f = d "/piq-" $2 ".txt"; next} {print >f}' <<'PIQ'
=== qsel
 Pi is ready.

────────────────────────────────────────────────────────────

 Which fruit should I use for the demo?

   Apple
 → Banana
   Cherry
   Type something...

 ↑↓ navigate  enter select  escape/ctrl+c cancel

────────────────────────────────────────────────────────────
/tmp/pi
0.0%/200k (auto)                                      model
i3: 1 open
=== qlong
 Pi is ready.

────────────────────────────────────────────────────────────

 Long question. Long question. Long question. Long question. Long question. Long question. Long question.
 Long question. Long question. Long question. Long question. Long question. Long question. Long question.
 Long question. Long question. Long question. Long question. Long question. Long question.

 Second paragraph?

 → Option 1: words that go on words that go on
   Option 2: words that go on words that go on
   Option 3: words that go on words that go on words that go on words that go on words that go on words that
 go on words that go on words that go on words that go on words that go on words that go on words that go on
   Option 4: words that go on words that go on
   Option 5: words that go on words that go on
   Option 6: words that go on words that go on
   Option 7: words that go on words that go on
   Option 8: words that go on words that go on
   Option 9: words that go on words that go on
   Option 10: words that go on words that go on
  (1/14)

 ↑↓ navigate  enter select  escape/ctrl+c cancel

────────────────────────────────────────────────────────────
/tmp/pi
0.0%/200k (auto)                                      model
i3: 1 open
=== qcon
 Pi is ready.

────────────────────────────────────────────────────────────

 Delete it?
 This removes the file.

 → Yes
   No

 ↑↓ navigate  enter select  escape/ctrl+c cancel

────────────────────────────────────────────────────────────
/tmp/pi
0.0%/200k (auto)                                      model
i3: 1 open
=== qinp
 Pi is ready.

────────────────────────────────────────────────────────────

 Which fruit should I use for the demo?

> typed

 enter submit  escape/ctrl+c cancel

────────────────────────────────────────────────────────────
/tmp/pi
0.0%/200k (auto)                                      model
i3: 1 open
=== qedi
 Pi is ready.

────────────────────────────────────────────────────────────

 Edit the text

────────────────────────────────────────────────────────────
hello
world
────────────────────────────────────────────────────────────

 enter submit  shift+enter/ctrl+j newline  escape/ctrl+c cancel  ctrl+g external editor

────────────────────────────────────────────────────────────
/tmp/pi
0.0%/200k (auto)                                      model
i3: 1 open
=== idle
 Done. Would you like to run the full suite?

────────────────────────────────────────────────────────────

────────────────────────────────────────────────────────────
/tmp/pi
0.0%/200k (auto)                                      model
i3: 1 open
=== eq
 Pi is ready.

────────────────────────────────────────────────────────────
 Pick a fruit?

  1. Apple
     A sweet fruit
> 2. Pear
  3. Type something.

 ↑↓ navigate • Enter to select • Esc to cancel
────────────────────────────────────────────────────────────
/tmp/pi
0.0%/200k (auto)                                      model
=== eq-type
 Pi is ready.

────────────────────────────────────────────────────────────
 Pick a fruit?

  1. Apple
     A sweet fruit
  2. Pear
> 3. Type something. ✎

 Your answer:
 ──────────────────────────────────────────────────────────

 ──────────────────────────────────────────────────────────

 Enter to submit • Esc to go back
────────────────────────────────────────────────────────────
/tmp/pi
0.0%/200k (auto)                                      model
=== eqq
 Pi is ready.

────────────────────────────────────────────────────────────
 ←  □ Fruit   □ Color   ✓ Submit  →

 Pick a fruit?

  1. Apple
     A sweet fruit
> 2. Pear
  3. Type something.

 Tab/←→ navigate • ↑↓ select • Enter confirm • Esc cancel
────────────────────────────────────────────────────────────
/tmp/pi
0.0%/200k (auto)                                      model
=== eqq-type
 Pi is ready.

────────────────────────────────────────────────────────────
 ←  □ Fruit   □ Color   ✓ Submit  →

 Pick a fruit?

  1. Apple
     A sweet fruit
  2. Pear
> 3. Type something. ✎

 Your answer:
 ──────────────────────────────────────────────────────────

 ──────────────────────────────────────────────────────────

 Enter to submit • Esc to cancel

────────────────────────────────────────────────────────────
/tmp/pi
0.0%/200k (auto)                                      model
=== quote
Press Enter to submit, or Esc to cancel. Enter to select • Esc to cancel

────────────────────

────────────────────
/tmp/pi
0.3%/1.0M (auto)  model
i3: 1 open
PIQ
for f in qsel qlong qcon qinp qedi eq eq-type eqq eqq-type; do
	check "Pi 1.12's $f dialog is asking" "[[ \$(pistate $T/piq-$f.txt) == asking ]]"
done
check "an idle Pi, an extension's status line under its footer, its transcript asking, is waiting" "[[ \$(pistate $T/piq-idle.txt) == waiting ]]"
check "an idle Pi whose reply ends like a dialog's key hint (Enter to select • Esc to cancel) is waiting" "[[ \$(pistate $T/piq-quote.txt) == waiting ]]"
# An extension's list of its agents between Pi's bottom rule and its footer (an extension draws
# it under the editor or a dialog, as long as it likes): each screen the same with it.
pilist() { { tac "$1" | awk '!r && /^ *─/ {r = 1} r' | tac
	printf '%s\n' '↓ to select an agent' '  ● main' '  ○ coder  Fix the tests  waiting for the heavy queue      39s · ↓ 83.6k tokens' \
		'  ○ coder  Write the docs  finished     11m 31s · ↓ 5.7M tokens' '552K (52.6%) • 328 tok/s      model • high' 'i12: 1 open · 1 agent · 0 scripts'; } >"$2"; }
for f in qsel qlong qcon qinp qedi eq eq-type eqq eqq-type; do
	pilist "$T/piq-$f.txt" "$T/piq-l-$f.txt"
	check "Pi 1.12's $f dialog, an agent list under it, is asking" "[[ \$(pistate $T/piq-l-$f.txt) == asking ]]"
done
pilist "$T/piq-idle.txt" "$T/piq-l-idle.txt"
pilist "$T/piq-quote.txt" "$T/piq-l-quote.txt"
check "an idle Pi with an agent list, its transcript asking, or its reply ending like a key hint: waiting" "[[ \$(pistate $T/piq-l-idle.txt) == waiting && \$(pistate $T/piq-l-quote.txt) == waiting ]]"
pil=('↓ to select an agent' '  ● main'); for k in 1 2 3 4 5 6 7 8 9; do pil+=("  ○ coder$k  Task $k  running     ${k}m · ↓ 1.${k}k tokens"); done
printf '%s\n' 'Would you like to proceed? Do you want to run it?' "$(printf '─%.0s' {1..56})" '' "$(printf '─%.0s' {1..56})" "${pil[@]:0:4}" '/tmp/pi' '250K (25.0%) • 10 tok/s  model • low' >"$T/pi-idle-list.txt"
printf '%s\n' 'x' '── ⠸ Working ────────────────────────────────────────────────────────' '' "$(printf '─%.0s' {1..56})" "${pil[@]}" '/tmp/pi' '0.3%/1.0M (auto)  model • high' 'i12: 1 open · 9 agents' >"$T/pi-work-list.txt"
check "an idle Pi, its transcript asking would you like, a list under its editor: waiting" "[[ \$(pistate $T/pi-idle-list.txt) == waiting ]]"
check "a Pi working, a long list under its editor: working" "[[ \$(pistate $T/pi-work-list.txt) == working ]]"
printf '%s\n' 'Would you like to proceed?' "$(printf '─%.0s' {1..50})" '❯ ' "$(printf '─%.0s' {1..50})" '  ctx 45.3% · model' >"$T/piq-claude.txt"
check "a Claude Code at its prompt, a percent in its status line, is still waiting" "[[ \$(pistate $T/piq-claude.txt) == waiting ]]"
# piqs FILE: question_parts on it, each line "STYLE|LINE" (QBAND Q, B B, BWHT W...).
piqs() { bash -c 'e=$'"'"'\e'"'"' B=B BYEL=Y GRY=g DIM=d MAG=m BWHT=W BCYN=C BGRN=G QBAND=Q
	source <(sed -n "/^question_parts() {/,/^}/p" "$1")
	mapfile -t L <"$2"; question_parts
	for i in "${!L[@]}"; do printf "%s|%s\n" "${QSTYLE[i]}" "${L[i]}"; done' _ "$ROOT/scripts/panel.sh" "$1"; }
pirule=$(printf '─%.0s' {1..60})
check "Pi's select: history grey, rules magenta, its question bold yellow" "o=\$(piqs $T/piq-qsel.txt) && grep -qxF 'gd| Pi is ready.' <<<\"\$o\" && grep -qxF 'm|$pirule' <<<\"\$o\" && grep -qxF 'BY| Which fruit should I use for the demo?' <<<\"\$o\""
check "its → choice bright on the band, the others white, its key hints and footer grey" "o=\$(piqs $T/piq-qsel.txt) && grep -qxF 'QBW| → Banana' <<<\"\$o\" && grep -qxF 'W|   Apple' <<<\"\$o\" && grep -qxF 'W|   Type something...' <<<\"\$o\" && grep -qxF 'g| ↑↓ navigate  enter select  escape/ctrl+c cancel' <<<\"\$o\" && grep -qxF 'g|/tmp/pi' <<<\"\$o\" && grep -qxF 'g|i3: 1 open' <<<\"\$o\""
check "a long select: its scroll counter grey, a wrapped choice white like the one it goes on" "o=\$(piqs $T/piq-qlong.txt) && grep -qxF 'g|  (1/14)' <<<\"\$o\" && grep -qx 'W| go on words.*' <<<\"\$o\" && grep -qxF 'BY| Second paragraph?' <<<\"\$o\""
sed 's/^ → Option 1:/   Option 1:/; s/^   Option 3:/ → Option 3:/' "$T/piq-qlong.txt" >"$T/piq-qlong3.txt"
check "the highlighted choice wrapped: both its lines on the band" "o=\$(piqs $T/piq-qlong3.txt) && grep -qx 'QBW| → Option 3: .*' <<<\"\$o\" && grep -qx 'QBW| go on words.*' <<<\"\$o\" && grep -qx 'W|   Option 1: .*' <<<\"\$o\""
check "Pi's confirm, input and editor: the question yellow, the answer white or on the band" "o=\$(piqs $T/piq-qcon.txt) && grep -qxF 'BY| This removes the file.' <<<\"\$o\" && grep -qxF 'QBW| → Yes' <<<\"\$o\" && o=\$(piqs $T/piq-qinp.txt) && grep -qxF 'QBW|> typed' <<<\"\$o\" && grep -qxF 'g| enter submit  escape/ctrl+c cancel' <<<\"\$o\" && o=\$(piqs $T/piq-qedi.txt) && grep -qxF 'BY| Edit the text' <<<\"\$o\" && grep -qxF 'W|hello' <<<\"\$o\" && grep -qxF 'gd| Pi is ready.' <<<\"\$o\""
check "an example tool's > 2. on the band, its other choices white, descriptions and hints grey" "o=\$(piqs $T/piq-eq.txt) && grep -qxF 'QBW|> 2. Pear' <<<\"\$o\" && grep -qxF 'W|  3. Type something.' <<<\"\$o\" && grep -qxF 'g|     A sweet fruit' <<<\"\$o\" && grep -qxF 'g| ↑↓ navigate • Enter to select • Esc to cancel' <<<\"\$o\" && o=\$(piqs $T/piq-eqq-type.txt) && grep -qxF 'QBW|> 3. Type something. ✎' <<<\"\$o\" && grep -qxF 'BY| ←  □ Fruit   □ Color   ✓ Submit  →' <<<\"\$o\""
# piqfree FILE...: question_free on each in turn (QFREE kept between them, as answer() keeps it).
piqfree() { bash -c 'f=$1; shift; source <(sed -n "/^question_free() {/,/^}/p" "$f"); QFREE=0 QFREEN=""
	for s; do mapfile -t QL <"$s"; question_free; printf "%s|%s|%s " "$QFREE" "$QFREEN" "$QON"; done' _ "$ROOT/scripts/panel.sh" "$@"; }
printf '%s\n' "$(printf '─%.0s' {1..50})" ' Do you want to proceed?' ' ❯ 1. Yes' '   2. No' '   3. Type something.' '' ' Enter to select · Esc to cancel' >"$T/piq-cc.txt"
check "a Pi dialog has no free-text choice for the panel: letters go to Pi as typed, Enter as it is" "[[ \$(piqfree $T/piq-eq.txt $T/piq-eq-type.txt $T/piq-eqq.txt $T/piq-qinp.txt $T/piq-qsel.txt) == '0||0 0||0 0||0 0||0 0||0 ' ]]"
check "and the same with an agent list under the dialog" "[[ \$(piqfree $T/piq-cc.txt $T/piq-l-eq.txt $T/piq-l-eq-type.txt $T/piq-l-qinp.txt) == '1|3|0 0||0 0||0 0||0 ' ]]"
check "a dialog with an agent list: its question yellow, its choice on the band, the list grey like a footer" "o=\$(piqs $T/piq-l-eq-type.txt) && grep -qxF 'QBW|> 3. Type something. ✎' <<<\"\$o\" && grep -qxF 'g|  ● main' <<<\"\$o\" && grep -qxF 'g|552K (52.6%) • 328 tok/s      model • high' <<<\"\$o\" && grep -qxF 'm|$pirule' <<<\"\$o\""
check "and one a Claude Code question set is cleared by it; Claude Code's own still found" "[[ \$(piqfree $T/piq-cc.txt $T/piq-eq.txt $T/piq-cc.txt) == '1|3|0 0||0 1|3|0 ' ]]"
tm new-window -d -t work -n pi -c "$piw" "env PI_CODING_AGENT_SESSION_DIR=$T/pi-store $T/bin/pi -c 'cat $T/pi-idle.txt; sleep 300; :'"
sleep 0.4
piid=$(tm display -p -t work:pi '#{pane_id}')
tm select-pane -t "$piid" -T 'π - Pi fixture - piw'
piframe() { tm run-shell "HOME=$H REVIVE_PANEL_SEL=$piid REVIVE_PANEL_PEEK=0 COLUMNS=160 LINES=60 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain; }
out=$(piframe)
check "a Pi TUI is an agent row, with its context left from the footer (25% used: 75% left)" "grep -q 'pi *' <<<\"\$out\" && grep -q 'pi *◇ IDLE  *piw .* 75% ║' <<<\"\$out\""
check "a Pi waiting before the panel started, its session old: IDLE, not ---" "grep -q 'pi *◇ IDLE  *piw ' <<<\"\$out\" && ! grep -q 'pi *--- ' <<<\"\$out\""
touch "$T/pi-store/2026-01-02T03-04-05-678Z_pi-fixture-id.jsonl"
out=$(piframe)
check "its session written a moment ago: WAITING ON YOU, not ---" "grep -q 'pi *◆ WAITING ON YOU *piw ' <<<\"\$out\" && ! grep -q 'pi *--- ' <<<\"\$out\""
# Its context figure in its own shape, with an extension's status line under the footer (its
# own bare percent), and Pi's cache-hit rate before it: 12.5% used, 87% left.
printf '%s\n' 'Would you like to proceed?' "$(printf '─%.0s' {1..56})" '' "$(printf '─%.0s' {1..56})" '/tmp/pi' \
	'↑3.1k R12k CH85.3% 12.5%/1.0M (auto)  model' 'i3: build 40% done' >"$T/pi-ctx.txt"
sed 's|CH85.3% 12.5%/1.0M|?/1.0M|' "$T/pi-ctx.txt" >"$T/pi-ctxq.txt"
check "a Pi at its prompt, a status line under its footer, is waiting; and with no figure yet" "[[ \$(pistate $T/pi-ctx.txt) == waiting && \$(pistate $T/pi-ctxq.txt) == waiting ]]"
tm respawn-pane -k -t "$piid" -c "$piw" "env PI_CODING_AGENT_SESSION_DIR=$T/pi-store $T/bin/pi -c 'cat $T/pi-ctx.txt; sleep 300; :'"
sleep 0.4
tm select-pane -t "$piid" -T 'π - Pi fixture - piw'
out=$(piframe)
check "its CTX LEFT from the footer over a status line, not its cache-hit rate or the status's percent (87%)" "grep -q 'pi .* 87% ║' <<<\"\$out\""
tm respawn-pane -k -t "$piid" -c "$piw" "env PI_CODING_AGENT_SESSION_DIR=$T/pi-store $T/bin/pi -c 'cat $T/pi-ctxq.txt; sleep 300; :'"
sleep 0.4
tm select-pane -t "$piid" -T 'π - Pi fixture - piw'
out=$(piframe)
check "?/1.0M (not known yet): no figure, not the status line's 40%" "grep -q 'pi .* piw ' <<<\"\$out\" && ! grep -q 'pi .* 60% ║' <<<\"\$out\""
# A Pi at its prompt with work of its own running is WORKING, and takes input: a subagent it
# started (pi --mode rpc or json, pi -p), or a script its bash tool started (a shell run with -c
# and no input). Its MCP servers don't count, one started through sh -c (its input a pipe) and
# what runs under them neither. Stand-ins: perl naming itself, shells with or without input.
printf '%s\n' "perl -e '\$0=\"pi --mode rpc --session-id kid\"; sleep 3011' &" >"$T/pikid-sub"
printf '%s\n' "bash -c 'sleep 3011; :' </dev/null &" >"$T/pikid-sh"
printf '%s\n' "perl -e '\$0=\"node /x/some-mcp/dist/index.js\"; sleep 3011' &" "sh -c 'bash -c \"sleep 3011; :\" </dev/null; :' < <(sleep 3011) &" >"$T/pikid-mcp"
printf '%s\n' "perl -e '\$0=\"pi --mode json --session-id kid2\"; system(\"bash -c \\\"sleep 3011; :\\\" </dev/null\")' &" >"$T/pikid-nest"
pikids() {
	pkill -f 'session-id kid' 2>/dev/null; pkill -f '/x/some-mcp/' 2>/dev/null; pkill -f 'sleep 3011' 2>/dev/null
	[[ -n ${1:-} ]] || return 0
	tm respawn-pane -k -t "$piid" -c "$piw" "env PI_CODING_AGENT_SESSION_DIR=$T/pi-store $T/bin/pi -c 'cat $T/pi-idle.txt; . $T/pikid-$1; sleep 300; :'"
	sleep 0.6
	tm select-pane -t "$piid" -T 'π - Pi fixture - piw'
	touch "$T/pi-store/2026-01-02T03-04-05-678Z_pi-fixture-id.jsonl"
}
pikids sub
out=$(piframe)
check "a Pi at its prompt with a subagent running: WORKING, its context left still shown" "grep -q 'pi *. WORKING  *piw .* 75% ║' <<<\"\$out\""
pikids sh
out=$(piframe)
check "a Pi at its prompt with a script of its own running (a shell, -c, no input): WORKING" "grep -q 'pi *. WORKING  *piw ' <<<\"\$out\""
pikids mcp
out=$(piframe)
check "only MCP servers under it, one through sh -c and a shell under that: WAITING ON YOU, not WORKING" "pgrep -f '/x/some-mcp/' >/dev/null && grep -q 'pi *◆ WAITING ON YOU *piw ' <<<\"\$out\""
pikids nest
out=$(piframe)
check "a subagent running a script of its own: WORKING" "grep -q 'pi *. WORKING  *piw ' <<<\"\$out\""
# A message it sent another session, not answered: WORKING while its subagent runs, then
# WAITING ON AGENT once that has ended.
pikids sub
tm set-option -p -t "$piid" @agent pi-asks
printf '## [pi-asks -> qa-work %s] #p1\nwhat now?\n\n' "$(date -u -d '-1 minute' +%Y-%m-%dT%H:%M:%SZ)" >"$T/pi-mbox"
pimframe() { tm run-shell "HOME=$H REVIVE_PANEL_SEL=$piid REVIVE_PANEL_PEEK=0 COLUMNS=160 LINES=60 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$T/pi-mbox $PANEL --once" | plain; }
out=$(pimframe)
check "a message not answered, its subagent running: WORKING, not WAITING ON AGENT" "grep -q 'pi-asks .*pi *. WORKING ' <<<\"\$out\" && ! grep -q 'WAITING ON AGENT' <<<\"\$out\""
pkill -f 'session-id kid'; sleep 0.3
out=$(pimframe)
check "the subagent ended: WAITING ON AGENT" "grep -q 'pi-asks .*pi *◆ WAITING ON AGENT' <<<\"\$out\""
pikids
tm kill-window -t work:pi

# OpenCode (v2.4.6): a stand-in TUI (a copy of bash named opencode) showing screens captured
# from the real one, its session named in its pane's title ("OC | <title>"), and on the PATH a
# stand-in opencode command answering what the panel asks its server (opencode session list,
# opencode api), with JSON as the real one gives it.
ocw=$T/ocw
mkdir -p "$ocw" "$T/ocbin"
ocw=$(cd "$ocw" && pwd -P)
cp "$(command -v bash)" "$T/bin/opencode"
ocrule=$(printf '▀%.0s' {1..60})
# Waiting at its prompt (a box, its bottom edge ╹▀▀▀), its last answer asking you something:
# still waiting, not asking.
printf '%s\n' '     So: caligula to burn, or the live session? Would you like to run the burn now?' '' \
	'     Build · DeepSeek V4.1 Flash 1017 · 1m 3s · 134.3 tok/s' '' '  ┃' '  ┃' '  ┃' '  ┃  Build · DeepSeek V4.1 Flash 1017 OpenCode Go' \
	"  ╹$ocrule" '  ~/Downloads                                   35.7K (4%)  ctrl+p commands    ~/Downloads' >"$T/oc-idle.txt"
# Working: "esc interrupt" in its footer.
printf '%s\n' '     The failure is a brittle probe assertion, not a regression.' '' '     ⠦ 2 commands, 1 edit, 3 thoughts, 1 read' '' \
	'     Press ctrl+b to move running work to the background' '' '  ┃' '  ┃' '  ┃' '  ┃  Build · DeepSeek V4.1 Flash 1017 OpenCode Go' \
	"  ╹$ocrule" '   ■■⬝⬝⬝⬝⬝⬝ esc interrupt          ↓ 1 shell · 362.6K (36%)  ctrl+p commands    ~/lab/w:main' >"$T/oc-work.txt"
# Asking: its permission ask over the prompt, no box edge under it.
printf '%s\n' '  ┃  ⠙ ls' '  ┃' '     Press ctrl+b to move running work to the background' '  ┃' '  ┃  △ Permission required' '  ┃' '  ┃  $ ls' '  ┃' '  ┃' \
	'  ┃   Allow once   Always allow   Reject                                 ctrl+f fullscreen  ⇆ select  enter confirm' '  ┃' >"$T/oc-ask.txt"
ocstate() { bash -c 'eval "$(grep -E "^(Q_RE|W_RE)=" "$1")"; source <(sed -n "/^lines_state() {/,/^}/p" "$1")
	mapfile -t SL <"$2"; lines_state SL; echo "$LSTATE"' _ "$ROOT/scripts/panel.sh" "$1"; }
check "an OpenCode at its prompt, its answer asking you something, is waiting, not asking" "[[ \$(ocstate $T/oc-idle.txt) == waiting ]]"
check "an OpenCode saying esc interrupt is working" "[[ \$(ocstate $T/oc-work.txt) == working ]]"
check "an OpenCode's permission ask (Allow once, Always allow, Reject) is asking" "[[ \$(ocstate $T/oc-ask.txt) == asking ]]"
oclim() { # oclim LIMITED RESET-EPOCH: experimental.usage.limits, its weekly window LIMITED
	printf '{"location":{"directory":"/h"},"data":{"workspace":{"id":"org_1","name":"Personal","usageURL":"https://opencode.ai/x"},"go":{"rolling":{"percent":6,"limited":false,"resetsAt":%s000},"weekly":{"percent":%s,"limited":%s,"resetsAt":%s000},"monthly":{"percent":37,"limited":false,"resetsAt":%s000}},"budgets":[]}}\n' \
		$(($2 - 3600)) "$([[ $1 == true ]] && echo 100 || echo 74)" "$1" "$2" $(($2 + 86400)) >"$T/oc-limits.json"
}
cat >"$T/ocbin/opencode" <<OCBIN
#!/usr/bin/env bash
d=\$(pwd -P)
echo "\$*" >>"$T/oc-calls.log"
case "\$*" in
"session list --format json") printf '[{"id":"ses_fix1","title":"Fix the tests","updated":%s,"created":1,"projectId":"p","directory":"%s"},{"id":"ses_tw1","title":"Twice","updated":2,"created":1,"projectId":"p","directory":"%s"},{"id":"ses_tw2","title":"Twice","updated":1,"created":1,"projectId":"p","directory":"%s"},{"id":"ses_or1","title":"Another model","updated":%s,"created":1,"projectId":"p","directory":"%s"},{"id":"ses_far","title":"Elsewhere","updated":1,"created":1,"projectId":"p","directory":"/elsewhere"}]\n' "\$(cat "$T/oc-upd")" "\$d" "\$d" "\$d" "\$(cat "$T/oc-upd")" "\$d" ;;
"api experimental.session.contextUsage --param sessionID=ses_fix1") echo '{"data":{"sessionID":"ses_fix1","compacted":false,"window":{"measured":362305,"limit":1000000,"compactionTrigger":850000,"reserve":150000,"model":{"id":"m1","providerID":"opencode-go"}}}}' ;;
"api experimental.session.contextUsage --param sessionID=ses_or1") echo '{"data":{"sessionID":"ses_or1","compacted":false,"window":{"measured":1000,"limit":10000,"model":{"id":"m2","providerID":"acme"}}}}' ;;
"api experimental.session.contextUsage --param sessionID="*) echo '{"_tag":"SessionNotFoundError"}'; echo 'HTTP 404 Not Found' >&2; exit 1 ;;
"api experimental.usage.limits") cat "$T/oc-limits.json" ;;
*) exit 1 ;;
esac
OCBIN
chmod +x "$T/ocbin/opencode"
oclim false $(($(date +%s) + 7200))
# ocupd SECS: the session "Fix the tests" last updated SECS ago, as its server says it (in ms).
ocupd() { echo $((($(date +%s) - $1) * 1000 + 485)) >"$T/oc-upd"; }
ocupd 7200
for w in idle work ask; do tm new-window -d -t work -n "oc$w" -c "$ocw" "$T/bin/opencode -c 'cat $T/oc-$w.txt; sleep 300; :'"; done
tm new-window -d -t work -n ocmodel -c "$ocw" "$T/bin/opencode -c 'cat $T/oc-idle.txt; sleep 300; :'"
tm select-pane -t work:ocidle -T 'OC | Fix the tests'; tm select-pane -t work:ocwork -T 'OC | Twice'; tm select-pane -t work:ocask -T 'OC | Elsewhere'; tm select-pane -t work:ocmodel -T 'OC | Another model'
# Its command starts OpenCode's background service when none runs: a panel asks it nothing
# then. A ps that hides every service from it (this computer may run a real one).
mkdir -p "$T/ocps"
printf '#!/usr/bin/env bash\n%q "$@" | grep -v "opencode serve"\n' "$(command -v ps)" >"$T/ocps/ps"
chmod +x "$T/ocps/ps"
sleep 0.5
ocframe() { tm run-shell "HOME=$H PATH=$T/ocbin:\$PATH REVIVE_PANEL_PEEK=0 COLUMNS=${1:-160} LINES=60 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain; }
rm -f "$T/oc-calls.log"
out=$(tm run-shell "HOME=$H PATH=$T/ocps:$T/ocbin:\$PATH REVIVE_PANEL_PROCS=ps REVIVE_PANEL_PEEK=0 COLUMNS=160 LINES=60 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "no OpenCode service running: its command isn't run (it would start one), a dash" "[[ ! -e $T/oc-calls.log ]] && grep -q 'opencode *--- *ocw .*    – ║' <<<\"\$out\""
# A stand-in service: opencode serve --service, as ps shows the real one.
tm new-window -d -t work -n ocsvc "exec -a 'opencode serve --service' sleep 300"
sleep 0.3
out=$(ocframe)
check "an OpenCode TUI is an agent row: waiting, working and asking as its screen says" "grep -q 'opencode *◇ IDLE  *ocw' <<<\"\$out\" && grep -q 'opencode *. WORKING *ocw' <<<\"\$out\" && grep -q 'opencode *? NEEDS ANSWER *ocw' <<<\"\$out\""
check "its context left, from its server, the session its pane's title names (362k of 1M: 64%)" "[[ \$(grep -c 'opencode .* 64% ║' <<<\"\$out\") == 1 ]] && grep -q 'opencode *◇ IDLE  *ocw .* 64% ║' <<<\"\$out\""
# Already waiting when the panel starts (it never saw the turn end): since its session was last
# updated, as its server's session list says. Two hours ago is IDLE, a minute ago WAITING ON YOU,
# never --- (issue i3).
check "an OpenCode waiting before the panel started, its session updated two hours ago: IDLE, not ---" "grep -q 'opencode *◇ IDLE  *ocw ' <<<\"\$out\" && ! grep -q 'opencode *--- ' <<<\"\$out\""
ocupd 60
out=$(ocframe)
check "its session updated a minute ago: WAITING ON YOU, not ---" "grep -q 'opencode *◆ WAITING ON YOU *ocw ' <<<\"\$out\" && ! grep -q 'opencode *--- ' <<<\"\$out\""
check "two sessions of its title in its folder, or none: a dash" "[[ \$(grep -c 'opencode .*·····    – ║' <<<\"\$out\") == 2 ]]"
check "its account, the workspace its server names, under ACCOUNT" "[[ \$(grep -c ' Personal .* opencode ' <<<\"\$out\") == 4 ]]"
oclim true $(($(date +%s) + 3 * 86400))
out=$(ocframe)
check "its plan's weekly limit holding it, waiting: LIMIT and when it lifts ($(limlabel $(($(date +%s) + 3 * 86400))))" "grep -qE 'opencode *$(limre $(($(date +%s) + 3 * 86400))).*64%' <<<\"\$out\" && grep -q 'opencode *. WORKING ' <<<\"\$out\""
check "a session on another connection while the Go window is limited: WAITING ON YOU, not LIMIT" "grep -qE 'opencode *◆ WAITING ON YOU .*90%' <<<\"\$out\" && ! grep -qE 'opencode *◷.*90%' <<<\"\$out\""
for w in idle work ask model; do tm kill-window -t "work:oc$w"; done
# Seen working, then waiting, inside the 30 s its server's answer is kept for: it began to wait
# when the panel saw it, not when its session was updated before that turn (two hours ago).
oclim false $(($(date +%s) + 7200))
ocupd 7200
tm new-window -d -t work -n ocflip -c "$ocw" "$T/bin/opencode -c 'cat $T/oc-work.txt; read -r; clear; cat $T/oc-idle.txt; sleep 300; :'"
tm select-pane -t work:ocflip -T 'OC | Fix the tests'
tm new-session -d -s oclive -x 160 -y 60 "env HOME=$H PATH=$T/ocbin:\$PATH REVIVE_PANEL_PEEK=0 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL"
ocls() { tm capture-pane -p -t oclive; }
wait_oc() { for _ in $(seq 1 40); do ocls | grep -cE -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
wait_oc 'opencode *. WORKING *ocw' >/dev/null
tm send-keys -t work:ocflip Enter
check "an OpenCode the panel saw end its turn: WAITING ON YOU, though its session was updated two hours ago" "wait_oc 'opencode *◆ WAITING ON YOU *ocw' && sleep 2 && ocls | grep -cE 'opencode *◆ WAITING ON YOU *ocw' >/dev/null && ! ocls | grep -c 'opencode *◇ IDLE' >/dev/null"
tm kill-session -t oclive
# One krull-opencode started (CTX LEFT was a dash): always with
# --standalone, its own private server its child, so with no shared service to ask, and its
# provider, model and context window only in its environment (OPENCODE_CONFIG_CONTENT). How full
# it is comes from OpenCode's database, his figures here. Stand-ins for the TUI (with and
# without krull's mark, its own pid in KRULL_SESSION_OWNER_PID) over a database made for them.
if command -v sqlite3 >/dev/null; then
	tm kill-window -t work:ocflip
	tm kill-window -t work:ocsvc
	krw=$T/krw krd=$T/krhome/.local/share/opencode
	mkdir -p "$krw" "$krd" "$T/krold/opencode"
	krw=$(cd "$krw" && pwd -P)
	krms() { echo $((($(date +%s) - $1) * 1000 + 646)); }
	krsql() { sqlite3 "$krd/opencode.db" "$1"; }
	krsql "create table session_v2 (id text primary key, parent_id text, title text, directory text not null, time_updated integer not null, time_archived integer);
		create table session_message (id integer primary key, session_id text not null, type text not null, seq integer not null, data text not null);"
	# krses ID TITLE [PARENT [ARCHIVED]]; krmsg ID SEQ TYPE DATA; krans ID SEQ INPUT [CACHE-READ CACHE-WRITE]: an answer
	krses() { krsql "insert into session_v2 values ('$1', ${3:-null}, '${2//"'"/"''"}', '$krw', $(krms 60), ${4:-null})"; }
	krmsg() { krsql "insert into session_message (session_id, type, seq, data) values ('$1', '$3', $2, '$4')"; }
	krans() { krmsg "$1" "$2" assistant '{"time":{"created":1},"model":{"id":"claude-sonnet-4-6","providerID":"krull","variant":"default"},"tokens":{"input":'"$3"',"output":5346,"reasoning":0,"cache":{"read":'"${4:-0}"',"write":'"${5:-0}"'}}}'; }
	# His: the answer still being written has no tokens yet. A subagent's session and an archived
	# one of its title aren't it (opencode session list gives neither).
	krses ses_kr1 "Patrician port to web app"
	krses ses_kr1c "Patrician port to web app" "'ses_kr1'"
	krses ses_kr1a "Patrician port to web app" null 5
	krans ses_kr1 3 1000
	krans ses_kr1 5 68296
	krmsg ses_kr1 6 assistant '{"time":{"created":1},"model":{"id":"claude-sonnet-4-6","providerID":"krull"}}'
	krses ses_kr2 "Don't panic; it's 50%"
	krans ses_kr2 2 1000 260000 1144
	krses ses_kr3 "Compaction failed"
	krans ses_kr3 2 524288
	krmsg ses_kr3 3 compaction '{"status":"failed","tokens":{"input":9}}'
	krses ses_kr4 "Compaction done"
	krans ses_kr4 2 524288
	krmsg ses_kr4 3 compaction '{"status":"completed","tokens":{"input":9}}'
	krses ses_kr5 "Compaction done, then an answer"
	krans ses_kr5 2 524288
	krmsg ses_kr5 3 compaction '{"status":"completed"}'
	krans ses_kr5 4 104858
	krses ses_kr6 "Twice"
	krses ses_kr7 "Twice"
	krans ses_kr6 2 104858
	krans ses_kr7 2 104858
	# OpenCode cuts a title of more than 40 characters in the pane's title: 37 of them and "…".
	krses ses_kr8 "Patrician 3 reverse engineering and Hanseatic League accuracy"
	krans ses_kr8 2 209715
	krses ses_kr9 "Überprüfung der Häfen von Lübeck bis Königsberg"
	krans ses_kr9 2 314573
	krses ses_kr10 "Port the harbour screen to the new canvas, first try"
	krses ses_kr11 "Port the harbour screen to the new canvas, second try"
	krans ses_kr10 2 104858
	krans ses_kr11 2 104858
	krses ses_kr12 "Draw the trade routes between the por…"
	krses ses_kr13 "Draw the trade routes between the ports of the League"
	krans ses_kr12 2 419430
	krans ses_kr13 2 104858
	krses ses_kr14 "Forty characters is a title shown whole."
	krans ses_kr14 2 104858
	printf '%s\n' '{' '  "providers": { "krull": {' '    "options": { "apiKey": "kr-secret" },' \
		'    "models": { "claude-sonnet-4-6": { "limit": { "context": 1048576, "output": 8192 } } }' '  } }' '}' >"$T/kr.json"
	sed 's/claude-sonnet-4-6/another-model/' "$T/kr.json" >"$T/kr-other.json"
	# krull.sh KRULL CONFIG: a TUI at its prompt, its private server under it
	cat >"$T/krull.sh" <<'KR'
cat "$3"
[[ -z $2 ]] || { OPENCODE_CONFIG_CONTENT=$(<"$2"); export OPENCODE_CONFIG_CONTENT; }
[[ $1 == krull ]] && export KRULL_SESSION_OWNER_PID=$$
(exec -a 'opencode serve --stdio --port 0' sleep 300) &
exec -a 'opencode --standalone' sleep 300
KR
	# krtui NAME TITLE [KRULL [CONFIG [ENV...]]]
	krtui() {
		tm new-window -d -t work -n "$1" -c "$krw" "env -u XDG_DATA_HOME -u XDG_CONFIG_HOME HOME=$T/krhome ${5:-} bash $T/krull.sh '${3:-krull}' '${4-$T/kr.json}' $T/oc-idle.txt"
		tm select-pane -t "work:$1" -T "$2"
		tm set-option -p -t "work:$1" @agent "$1"
	}
	krtui kr-one 'OC | Patrician port to web app'
	krtui kr-quote "OC | Don't panic; it's 50%"
	krtui kr-failed 'OC | Compaction failed'
	krtui kr-done 'OC | Compaction done'
	krtui kr-after 'OC | Compaction done, then an answer'
	krtui kr-twice 'OC | Twice'
	krtui kr-cut 'OC | Patrician 3 reverse engineering and H…'
	krtui kr-cutu 'OC | Überprüfung der Häfen von Lübeck bis …'
	krtui kr-cut2 'OC | Port the harbour screen to the new ca…'
	krtui kr-cutx 'OC | Draw the trade routes between the por…'
	krtui kr-forty 'OC | Forty characters is a title shown who…'
	krtui kr-home 'OpenCode'
	krtui kr-nodb 'OC | Patrician port to web app' krull "$T/kr.json" "XDG_DATA_HOME=$T/nowhere"
	# A database of another shape (an older OpenCode's).
	sqlite3 "$T/krold/opencode/opencode.db" "create table session (id text)"
	krtui kr-schema 'OC | Patrician port to web app' krull "$T/kr.json" "XDG_DATA_HOME=$T/krold"
	# Since Dec 20 krull-opencode runs on the shared service: krull's model and window in the
	# global config it writes them to (opencode.json), none in its environment (issue i1 again,
	# a pane after 1.2.82). Its own config's window comes first; an opencode.jsonc
	# (comments, which krull-opencode won't write into) isn't read.
	mkdir -p "$T/krcfg/opencode" "$T/krcfgc/opencode" "$T/krcfgb/opencode"
	sed 's/1048576/2097152/' "$T/kr.json" >"$T/krcfg/opencode/opencode.json"
	cp "$T/krcfg/opencode/opencode.json" "$T/krcfgc/opencode/opencode.jsonc"
	cp "$T/krcfg/opencode/opencode.json" "$T/krcfgb/opencode/opencode.json"
	cp "$T/krcfg/opencode/opencode.json" "$T/krcfgb/opencode/opencode.jsonc"
	krtui kr-global 'OC | Patrician port to web app' krull '' "XDG_CONFIG_HOME=$T/krcfg"
	krtui kr-gboth 'OC | Patrician port to web app' krull "$T/kr.json" "XDG_CONFIG_HOME=$T/krcfg"
	krtui kr-gjsonc 'OC | Patrician port to web app' krull '' "XDG_CONFIG_HOME=$T/krcfgc"
	krtui kr-gpair 'OC | Patrician port to web app' krull '' "XDG_CONFIG_HOME=$T/krcfgb"
	krtui kr-gnone 'OC | Patrician port to web app' krull ''
	# Not krull's: the window in its own config is enough; none there, or another model's, isn't.
	krtui oc-inline 'OC | Patrician port to web app' none
	krtui oc-plain 'OC | Patrician port to web app' none ''
	krtui oc-other 'OC | Patrician port to web app' none "$T/kr-other.json"
	sleep 0.5
	rm -f "$T/oc-calls.log"
	krrow() { grep -F " $1 " <<<"$out"; } # krrow NAME: its row in the last frame
	out=$(tm run-shell "HOME=$H PATH=$T/ocps:$T/ocbin:\$PATH REVIVE_PANEL_PROCS=ps REVIVE_PANEL_PEEK=0 COLUMNS=160 LINES=80 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
	check "a krull OpenCode, no service running: its context left from OpenCode's database (68296 of 1048576: 93%)" "krrow kr-one | grep -q 'opencode .* 93% ║'"
	check "and since when it waits, from there too (updated a minute ago: WAITING ON YOU)" "krrow kr-one | grep -q 'opencode *◆ WAITING ON YOU '"
	check "cached tokens count, and a title with quotes in it is found (75%)" "krrow kr-quote | grep -q 'opencode .* 75% ║'"
	check "a compaction that failed changes nothing (50%)" "krrow kr-failed | grep -q 'opencode .* 50% ║'"
	check "one completed, no answer since: a dash, not the count from before it" "krrow kr-done | grep -q 'opencode .*    – ║'"
	check "an answer after it: that answer's (90%)" "krrow kr-after | grep -q 'opencode .* 90% ║'"
	check "two sessions of its title, or none named: a dash" "krrow kr-twice | grep -q 'opencode .*    – ║' && krrow kr-home | grep -q 'opencode .*    – ║'"
	check "a title cut by OpenCode (past 40 characters, 37 and …) is found, with letters past ASCII too (80%, 70%)" "krrow kr-cut | grep -q 'opencode .* 80% ║' && krrow kr-cutu | grep -q 'opencode .* 70% ║'"
	check "two sessions whose titles are cut to the same: a dash" "krrow kr-cut2 | grep -q 'opencode .*    – ║'"
	check "one whose whole title is that comes before one cut to it (60%)" "krrow kr-cutx | grep -q 'opencode .* 60% ║'"
	check "a title of 40 characters is never cut: no match, a dash" "krrow kr-forty | grep -q 'opencode .*    – ║'"
	check "a krull OpenCode on the shared service, its window in the global config: shown (68296 of 2097152: 97%)" "krrow kr-global | grep -q 'opencode .* 97% ║'"
	check "the window in its own environment comes before the global config's (93%)" "krrow kr-gboth | grep -q 'opencode .* 93% ║'"
	check "an opencode.jsonc alone, or beside opencode.json, or no config at all: a dash" "krrow kr-gjsonc | grep -q 'opencode .*    – ║' && krrow kr-gpair | grep -q 'opencode .*    – ║' && krrow kr-gnone | grep -q 'opencode .*    – ║'"
	check "no database, or one of another shape: a dash, nothing said" "krrow kr-nodb | grep -q 'opencode .*    – ║' && krrow kr-schema | grep -q 'opencode .*    – ║' && ! grep -qi 'sqlite\|no such\|unable to open' <<<\"\$out\""
	check "--standalone with the window in its own config, not krull's: shown too" "krrow oc-inline | grep -q 'opencode .* 93% ║'"
	check "--standalone with no window there, or only another model's: a dash" "krrow oc-plain | grep -q 'opencode .*    – ║' && krrow oc-other | grep -q 'opencode .*    – ║'"
	check "the opencode command not run for any of them" "[[ ! -e $T/oc-calls.log ]]"
	# With the shared service running, which knows neither its model nor its window, and has an
	# account and a limit holding it that a local model doesn't use.
	for w in oc-inline oc-plain oc-other kr-cut kr-cutu kr-cut2 kr-cutx kr-forty kr-gboth kr-gjsonc kr-gpair kr-gnone; do tm kill-window -t "work:$w"; done
	tm new-window -d -t work -n ocsvc "exec -a 'opencode serve --service' sleep 300"
	sleep 0.3
	oclim true $(($(date +%s) + 3 * 86400))
	out=$(ocframe)
	check "a krull OpenCode with a service running: still 93%, no account and no limit from it" "krrow kr-one | grep -q 'opencode *◆ WAITING ON YOU .* 93% ║' && krrow kr-global | grep -q 'opencode .* 97% ║' && ! grep -q ' Personal ' <<<\"\$out\" && ! grep -q 'opencode *◷' <<<\"\$out\""
	check "nor is the service asked about any krull one, the ones with a dash included" "[[ ! -e $T/oc-calls.log ]] && krrow kr-home | grep -q 'opencode .*    – ║'"
	oclim false $(($(date +%s) + 7200))
	for w in one quote failed done after twice home nodb schema global; do tm kill-window -t "work:kr-$w"; done
else
	echo "  SKIPPED a krull OpenCode's context left (no sqlite3)"
fi
# An OpenCode question (OpenCode 2.4.6): its dialog in its
# box's ┃ with no rule over it, its key hints "↑↓ select  enter submit  esc dismiss", and its
# highlighted choice marked by colour alone: its number in its label's colour (80;163;181), the
# others' numbers muted (164;164;164) under labels of their own (222;184;141). He saw WAITING
# ON YOU, and no question in the peek.
cat >"$T/ocq.txt" <<'OCQ'
     → Asked 1 question
  ┃
  ┃  Questions
  ┃
  ┃  Which skill copy do you want checked/converted?
  ┃
  ┃  1. apps-harbor-lights my-voice
  ┃     The skill literally named my-voice (10 files, 76K). This is the one your message named.
  ┃  2. qa-work voice
  ┃     The skill in the qa-work window's repo (harbor-lights), named voice, 11 files with messaging-brief.md.
  ┃  3. Both, side by side
  ┃     Report both, including where the two copies have diverged, before any write.
  ┃  4. Type your own answer
  ┃
  ┃  ↑↓ select  enter submit  esc dismiss
  ┃                                                     ~/lab/opencode-workforce:main
OCQ
# ocq_draw SEL [TYPING [TEXT]]: the same screen in his colours, SEL lit; TYPING, the box of its
# last choice open (TEXT in it, its key hints "enter submit  esc close").
cat >"$T/ocq-draw.sh" <<'OCQ'
ocq_draw() {
	local W=$'\e[38;2;255;255;255m' M=$'\e[38;2;164;164;164m' T=$'\e[38;2;222;184;141m' F=$'\e[38;2;80;163;181m' i
	local b=$'\e[49m  \e[38;2;35;53;60m\e[48;2;9;31;45m┃'"$W"
	local -a lb=("apps-harbor-lights my-voice" "qa-work voice" "Both, side by side" "${3:-Type your own answer}")
	local -a ds=("The skill literally named my-voice (10 files, 76K). This is the one your message named."
		"The skill in the qa-work window's repo (harbor-lights), named voice, 11 files with messaging-brief.md."
		"Report both, including where the two copies have diverged, before any write.")
	printf '%s\n' $'\e[49m     '"$M→$W ${M}Asked 1 question$W" "$b" "$b  ${M}Questions$W" "$b" "$b  ${T}Which skill copy do you want checked/converted?$W" "$b"
	for i in 1 2 3 4; do
		if ((i == $1)); then printf '%s\n' "$b  $F$i.$W $F${lb[i - 1]}$W"; else printf '%s\n' "$b  $M$i.$W $T${lb[i - 1]}$W"; fi
		((i < 4)) && printf '%s\n' "$b     $M${ds[i - 1]}$W"
	done
	if [[ -n ${2:-} ]]; then printf '%s\n' "$b" "$b  ${T}enter ${M}submit$W  ${T}esc ${M}close$W"
	else printf '%s\n' "$b" "$b  ${T}↑↓ ${M}select$W  ${T}enter ${M}submit$W  ${T}esc ${M}dismiss$W"; fi
	printf '%s\n' "$b                                                     ${M}~/lab/opencode-workforce:main$W"
}
OCQ
source "$T/ocq-draw.sh"
ocq_draw 1 >"$T/ocq1.ansi"
ocq_draw 2 >"$T/ocq2.ansi"
# ocqs FILE: lines_state and question_parts on it, as msq does further on.
ocqs() { bash -c 'e=$'"'"'\e'"'"' B=B BYEL=Y GRY=g DIM=d MAG=m BWHT=W BCYN=C BGRN=G QBAND=Q
	eval "$(grep -E "^(Q_RE|W_RE)=" "$1")"
	source <(sed -n "/^lines_state() {/,/^}/p;/^question_parts() {/,/^}/p" "$1")
	mapfile -t SL <"$2"; lines_state SL; echo "$LSTATE"; L=("${SL[@]}"); question_parts
	for i in "${!L[@]}"; do printf "%s|%s\n" "${QSTYLE[i]}" "${L[i]}"; done' _ "$ROOT/scripts/panel.sh" "$1"; }
# ocqhi ANSI: qhi on its plain lines, the coloured ones its capture -e: each "LINE:START LENGTH".
ocqhi() { bash -c 'e=$'"'"'\e'"'"'
	source <(sed -n "/^qhi() {/,/^}/p;/^fg_at() {/,/^}/p" "$1")
	pane_screen() { mapfile -t "$1" <"$F"; }
	F=$2; mapfile -t L < <(sed "s/\x1b\[[0-9;]*m//g" "$2"); qhi %0
	for i in "${!QHI[@]}"; do printf "%s:%s " "$i" "${QHI[i]}"; done' _ "$ROOT/scripts/panel.sh" "$1"; }
check "his OpenCode question (esc dismiss) is asking, not waiting" "[[ \$(ocstate $T/ocq.txt) == asking ]]"
check "its question bold yellow, its choices white, their descriptions and its key hints grey" "o=\$(ocqs $T/ocq.txt) && grep -qxF 'BY|  ┃  Which skill copy do you want checked/converted?' <<<\"\$o\" && grep -qxF 'W|  ┃  1. apps-harbor-lights my-voice' <<<\"\$o\" && grep -qxF 'W|  ┃  4. Type your own answer' <<<\"\$o\" && grep -qxF 'g|  ┃     The skill in the qa-work window'\''s repo (harbor-lights), named voice, 11 files with messaging-brief.md.' <<<\"\$o\" && grep -qxF 'g|  ┃  ↑↓ select  enter submit  esc dismiss' <<<\"\$o\" && grep -qxF 'gd|     → Asked 1 question' <<<\"\$o\""
check "the stand-in draws his screen" "[[ \$(sed 's/\x1b\[[0-9;]*m//g' $T/ocq1.ansi) == \"\$(cat $T/ocq.txt)\" ]]"
check "its highlighted choice, by colour alone, found: 1, then 2; none with no colours" "[[ \$(ocqhi $T/ocq1.ansi) == '6:5 30 ' && \$(ocqhi $T/ocq2.ansi) == '8:5 16 ' && -z \$(ocqhi $T/ocq.txt) ]]"
# A stand-in OpenCode asking it, his colours, the lit choice under SEL: Up, Down, j and k move
# it; a digit or Enter picks one; the last, "Type your own answer", opens its box, where keys
# are typed and Enter submits. Every key it reads goes to OUT.keys, the answer to OUT.
cat >"$T/ocq.sh" <<'OCQ'
source "$1"
out=$2 sel=1 typing="" text=""
stty -icanon -echo
show() { clear; for i in $(seq 1 20); do echo "history line $i"; done; ocq_draw "$sel" "$typing" "$text"; }
while :; do
	show
	IFS= read -rsn1 k
	[[ $k == $'\e' ]] && { IFS= read -rsn2 -t 0.2 r; k+=$r; }
	printf '%q\n' "$k" >>"$out.keys"
	if [[ -n $typing ]]; then
		case $k in
		"") printf 'custom:%s\n' "$text" >"$out"; break ;;
		$'\x7f' | $'\b') text=${text%?} ;;
		$'\e'*) ;;
		*) text+=$k ;;
		esac
		continue
	fi
	case $k in
	$'\e[A' | k) sel=$(((sel + 2) % 4 + 1)) ;;
	$'\e[B' | j) sel=$((sel % 4 + 1)) ;;
	[1-3]) printf 'picked:%s\n' "$k" >"$out"; break ;;
	4) sel=4 typing=1 ;;
	"") if ((sel == 4)); then typing=1; else printf 'picked:%s\n' "$sel" >"$out"; break; fi ;;
	esac
done
clear; echo "all done"; sleep 300
OCQ
tm new-window -d -t work -n ocq -c "$ocw" "$T/bin/opencode $T/ocq.sh $T/ocq-draw.sh $T/ocqa1"
tm set-option -p -t work:ocq @agent ocq
tm select-pane -t work:ocq -T 'OC | Elsewhere'
sleep 0.5
out=$(ocframe)
check "an OpenCode asking his question: ? NEEDS ANSWER, and counted in asking" "grep -q 'ocq .*opencode *? NEEDS ANSWER' <<<\"\$out\" && grep -q \"\$(grep -c 'NEEDS ANSWER' <<<\"\$out\") asking\" <<<\"\$out\""
ocqid=$(tm display -p -t work:ocq '#{pane_id}')
out=$(tm run-shell "HOME=$H PATH=$T/ocbin:\$PATH REVIVE_PANEL_SEL=$ocqid COLUMNS=160 LINES=60 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once")
check "its question in the peek, its lit choice on the band, no other" "grep -q 'QUESTION · ocq' <<<\"\$(plain <<<\"\$out\")\" && grep -F '1. apps-harbor-lights my-voice' <<<\"\$out\" | grep -qF '48;5;31m' && ! grep -F '2. qa-work voice' <<<\"\$out\" | grep -qF '48;5;31m' && grep -q 'Which skill copy do you want checked/converted?' <<<\"\$(plain <<<\"\$out\")\""
tm new-session -d -s ocqp -x 160 -y 60 "env HOME=$H PATH=$T/ocbin:\$PATH REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
ocqls() { tm capture-pane -p -t ocqp; }
wait_ocq() { for _ in $(seq 1 ${2:-40}); do ocqls | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
wait_ocq ' ocq  ' >/dev/null # its row, not the panel's own (ocqp)
for _ in $(seq 1 20); do ocqls | grep -c '▶ ocq ' >/dev/null && break; tm send-keys -t ocqp Down; sleep 0.3; done
wait_ocq 'QUESTION · ocq' >/dev/null
tm send-keys -t ocqp Enter; wait_ocq 'ANSWERING ocq' >/dev/null
tm send-keys -t ocqp 2
check "answered from the panel by its number: 2 picked, and the panel says it has its answer" "for _ in \$(seq 1 25); do [[ -s $T/ocqa1 ]] && break; sleep 0.2; done; [[ \$(cat $T/ocqa1 2>/dev/null) == picked:2 && \$(cat $T/ocqa1.keys) == 2 ]] && wait_ocq 'ocq has its answer' 15"
tm respawn-pane -k -t work:ocq "$T/bin/opencode $T/ocq.sh $T/ocq-draw.sh $T/ocqa2"
wait_ocq 'QUESTION · ocq' 30 >/dev/null
tm send-keys -t ocqp Enter; wait_ocq 'ANSWERING ocq' >/dev/null
tm send-keys -t ocqp 4
wait_ocq 'enter submit  esc close' 15 >/dev/null
tm send-keys -t ocqp -l 'both, diff first'; sleep 0.5; tm send-keys -t ocqp Enter
check "its Type your own answer: 4 opens its box, the answer typed from the panel lands whole" "for _ in \$(seq 1 25); do [[ -s $T/ocqa2 ]] && break; sleep 0.2; done; [[ \$(cat $T/ocqa2 2>/dev/null) == 'custom:both, diff first' ]] && wait_ocq 'ocq has its answer' 15"
tm kill-session -t ocqp
tm kill-window -t work:ocq
for w in flip svc; do tm kill-window -t "work:oc$w"; done
# A `codex resume ID` just started, as a restore after a reboot starts one: its rollout, named
# for ID, not written since. Waiting since then, the last time it was written: two hours ago
# is IDLE, though this panel never saw it begin to wait.
cxid=01a1d703-9920-7f53-b7c1-d8e633177119
cxb=$CX/sessions/2026/01/03/rollout-2026-01-03T00-00-00-$cxid.jsonl
mkdir -p "$T/cxb"
{ cxmeta "$cxid" "$(cd "$T/cxb" && pwd -P)"; cxtok 50000 250000; printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_complete"}}\n' "$(cxnow)"; } >"$cxb"
touch -d '-2 hours' "$cxb"
tm new-window -d -t work -n cxb -c "$T/cxb" "env CODEX_HOME=$CX $T/bin/codex -c 'sleep 300; :' resume $cxid"
sleep 1.5
out=$(cframe 160)
check "a codex resume ID, its rollout last written two hours ago: found by ID (80% left), IDLE" "grep -q 'codex *◇ IDLE  *cxb .* 80% ║' <<<\"\$out\""
touch "$cxb"
out=$(cframe 160)
check "written just now: WAITING ON YOU" "grep -q 'codex *◆ WAITING ON YOU *cxb ' <<<\"\$out\""
tm kill-window -t work:cxb
# Idle between turns while its agents work in the background (their output under its temp
# folder written to just now): WORKING, and its peek says it still takes input.
mkdir -p "$T/ltmp/claude-$UID/-w/s-1/tasks"
bgframe() { tm run-shell "HOME=$H CLAUDE_CODE_TMPDIR=$T/ltmp REVIVE_PANEL_SEL=$clid COLUMNS=${1:-130} LINES=45 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain; }
clid=$(tm display -p -t work:cl '#{pane_id}')
: >"$T/ltmp/claude-$UID/-w/s-1/tasks/b1.output"
out=$(bgframe)
check "idle with agents working in the background shows WORKING" "grep -q 'claude *. WORKING ' <<<\"\$out\" && ! grep -q 'AGENTS WORKING' <<<\"\$out\""
check "and its peek says it still takes input" "grep -q 'PEEK · .*agents busy, takes input' <<<\"\$out\""
check "and it counts as working" "grep -q '1 working' <<<\"\$out\""
for c in 80 200; do
	out=$(bgframe "$c")
	check "at $c columns every row is exactly $c wide" "grep -q 'claude *. WORKING ' <<<\"\$out\" && [[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '$c ' ]]"
done
# A record saying waiting (a dialog of its own open) needs you, agents or not.
printf '{"pid":%s,"sessionId":"s-1","status":"waiting","statusUpdatedAt":'"$(date +%s)000"',"waitingFor":"dialog open"}\n' "$clpid" >"$H/.claude/sessions/$clpid.json"
touch "$T/ltmp/claude-$UID/-w/s-1/tasks/b1.output"
out=$(bgframe)
check "a record saying waiting is WAITING ON YOU, agents or not" "grep -q 'claude *◆ WAITING ON YOU' <<<\"\$out\""
printf '{"pid":%s,"sessionId":"s-1","status":"idle","statusUpdatedAt":'"$(date +%s)000"'}\n' "$clpid" >"$H/.claude/sessions/$clpid.json"
touch -d '-1 minute' "$T/ltmp/claude-$UID/-w/s-1/tasks/b1.output"
out=$(bgframe)
check "with that output a minute old, WAITING ON YOU again" "grep -q 'claude *◆ WAITING ON YOU' <<<\"\$out\""
# An agent inside one long command writes nothing while it runs: the command still running under
# it, started the way Claude Code starts one (a shell sourcing its shell-snapshots file), is
# work in the background, however stale the output. Another child (an MCP server) isn't.
mkdir -p "$T/shell-snapshots" "$T/bin/mcp"
: >"$T/shell-snapshots/snapshot-x.sh"
cp "$(command -v sleep)" "$T/bin/mcp/mcp-server"
tm kill-window -t work:cl
tm new-window -d -t work -n cl "$T/bin/claude -c '$T/bin/mcp/mcp-server 300 & bash -c \"source $T/shell-snapshots/snapshot-x.sh; sleep 300; :\" & wait'"
sleep 0.5
clpid=$(tm display -p -t work:cl '#{pane_pid}') clid=$(tm display -p -t work:cl '#{pane_id}')
printf '{"pid":%s,"sessionId":"s-1","status":"idle","statusUpdatedAt":'"$(date +%s)000"'}\n' "$clpid" >"$H/.claude/sessions/$clpid.json"
out=$(bgframe)
check "idle with a command still running under it shows WORKING, its output stale" "grep -q 'claude *. WORKING ' <<<\"\$out\""
check "and its peek says it still takes input" "grep -q 'PEEK · .*agents busy, takes input' <<<\"\$out\""
printf '{"pid":%s,"sessionId":"s-1","status":"busy"}\n' "$clpid" >"$H/.claude/sessions/$clpid.json"
out=$(bgframe)
check "a record saying busy is WORKING, without the takes-input peek" "grep -q 'claude *. WORKING ' <<<\"\$out\" && ! grep -q 'takes input' <<<\"\$out\""
# Claude Code says "shell" once its turn is over while a background shell it started still runs.
printf '{"pid":%s,"sessionId":"s-1","status":"shell"}\n' "$clpid" >"$H/.claude/sessions/$clpid.json"
out=$(bgframe)
check "a record saying shell (a background shell still running) is WORKING, and takes input" "grep -q 'claude *. WORKING ' <<<\"\$out\" && grep -q 'takes input' <<<\"\$out\""
printf '{"pid":%s,"sessionId":"s-1","status":"idle","statusUpdatedAt":'"$(date +%s)000"'}\n' "$clpid" >"$H/.claude/sessions/$clpid.json"
snap=$(pgrep -P "$clpid" -f 'source .*snapshot-x')
pkill -P "$snap"; kill "$snap"; sleep 0.3
out=$(bgframe)
check "with that command ended (an MCP server still running under it), WAITING ON YOU" "pgrep -P $clpid -f mcp-server >/dev/null && grep -q 'claude *◆ WAITING ON YOU' <<<\"\$out\""
# It sent another session a message in the turn you typed, not answered yet: WAITING ON AGENT,
# in the usual green. Once the answer is delivered, WAITING ON YOU again.
tm set-option -p -t work:cl @agent cl-asks
mv "$AGENT_SAY_MAILBOX" "$T/mailbox.keep" 2>/dev/null
printf '## [cl-asks -> qa-work %s] #r1\nwhat now?\n\n' "$(date -u -d '-1 minute' +%Y-%m-%dT%H:%M:%SZ)" >"$AGENT_SAY_MAILBOX"
raw=$(tm run-shell "HOME=$H CLAUDE_CODE_TMPDIR=$T/ltmp COLUMNS=130 LINES=45 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once")
check "a message it sent in its turn, not answered: WAITING ON AGENT, in the usual green" "grep 'cl-asks' <<<\"\$raw\" | grep -cF $'\e[92m◆ WAITING ON AGENT' >/dev/null"
printf '## [qa-work -> cl-asks %s] #r2\nthis\n\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >>"$AGENT_SAY_MAILBOX"
out=$(bgframe)
check "once the answer is delivered, WAITING ON YOU again" "grep -q 'cl-asks .*claude *◆ WAITING ON YOU' <<<\"\$out\" && ! grep -q 'WAITING ON AGENT' <<<\"\$out\""
# The session it asked is a pane here too: an answer from it while it keeps working doesn't end
# the wait, nor does a later turn of the asker's that sent nothing; its going back to its prompt
# does, answered or not.
tm new-window -d -t work -n clx "$T/bin/claude -c 'printf \"> \"; sleep 300; :'"
tm set-option -p -t work:clx @agent cl-x
sleep 0.5
xpid=$(tm display -p -t work:clx '#{pane_pid}')
xrec() { printf '{"pid":%s,"sessionId":"s-x","status":"%s","statusUpdatedAt":%s000}\n' "$xpid" "$1" "$(date +%s)" >"$H/.claude/sessions/$xpid.json"; }
xago() { date -u -d "-$1 seconds" +%Y-%m-%dT%H:%M:%SZ; }
xrec busy
printf '## [cl-asks -> cl-x %s] #r3\ndo this?\n\n## [cl-x -> cl-asks %s] #r4\ntaken, I will message you then\n\n' "$(xago 60)" "$(xago 30)" >"$AGENT_SAY_MAILBOX"
out=$(bgframe)
check "it answered, but works on: WAITING ON AGENT" "grep -q 'cl-x .*claude *. WORKING' <<<\"\$out\" && grep -q 'cl-asks .*claude *◆ WAITING ON AGENT' <<<\"\$out\""
printf '## [cl-asks -> cl-x %s] #r3\ndo this?\n\n## [cl-x -> cl-asks %s] #r4\ntaken, I will message you then\n\n' "$(xago 900)" "$(xago 870)" >"$AGENT_SAY_MAILBOX"
out=$(bgframe)
check "asked in a turn before the last (one that sent nothing since), it works on: WAITING ON AGENT" "grep -q 'cl-asks .*claude *◆ WAITING ON AGENT' <<<\"\$out\""
xrec idle
out=$(bgframe)
check "it answered, and is at its prompt: WAITING ON YOU" "grep -q 'cl-x .*claude *◆ WAITING' <<<\"\$out\" && grep -q 'cl-asks .*claude *◆ WAITING ON YOU' <<<\"\$out\""
printf '## [cl-asks -> cl-x %s] #r3\ndo this?\n\n' "$(xago 60)" >"$AGENT_SAY_MAILBOX"
out=$(bgframe)
check "at its prompt, not answered: WAITING ON YOU all the same" "grep -q 'cl-asks .*claude *◆ WAITING ON YOU' <<<\"\$out\""
tm kill-window -t work:clx
rm -f "$H/.claude/sessions/$xpid.json"
rm -f "$AGENT_SAY_MAILBOX"; mv "$T/mailbox.keep" "$AGENT_SAY_MAILBOX" 2>/dev/null
tm set-option -pu -t work:cl @agent
# A server it left running (a background command listening on a port) isn't work: it waits on
# you, and says a server runs. Claude Code's record says shell for it, as for any.
if command -v python3 >/dev/null && { command -v ss || command -v lsof; } >/dev/null; then
	tm kill-window -t work:cl
	printf '%s\n' 'import socket, time' 's = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen()' 'time.sleep(300)' >"$T/serve.py"
	tm new-window -d -t work -n cl "$T/bin/claude -c 'bash -c \"source $T/shell-snapshots/snapshot-x.sh; python3 $T/serve.py; :\" & wait'"
	sleep 0.8
	clpid=$(tm display -p -t work:cl '#{pane_pid}') clid=$(tm display -p -t work:cl '#{pane_id}')
	printf '{"pid":%s,"sessionId":"s-1","status":"shell","statusUpdatedAt":'"$(date +%s)000"'}\n' "$clpid" >"$H/.claude/sessions/$clpid.json"
	out=$(bgframe 160)
	check "a background command serving on a port is WAITING · server, not WORKING" "grep -q 'claude *◆ WAITING · server' <<<\"\$out\" && ! grep -q 'claude *. WORKING ' <<<\"\$out\""
	check "and its peek says a server it started runs" "grep -q 'PEEK · .*a server it started runs' <<<\"\$out\""
	check "and the rows it gives a linked computer say so" "tm run-shell 'HOME=$H CLAUDE_CODE_TMPDIR=$T/ltmp REVIVE_DIR=$REVIVE_DIR bash $ROOT/scripts/panel.sh --rows' | grep -cx '#serving $clid' >/dev/null"
fi
# A Claude Code stopped at its usage limit: its transcript ends in the error it writes itself
# (isApiErrorMessage, as a real one's other errors are; no real usage-limit one was on hand, so
# the words are Claude Code 2.1's own: "You've hit your session limit · resets 10pm (Zone)").
mkdir -p "$T/cll"
tm new-window -d -t work -n cll -c "$T/cll" "env HOME=$H $T/bin/claude -c 'sleep 300; :'"
sleep 0.5
llpid=$(tm display -p -t work:cll '#{pane_pid}')
printf '{"pid":%s,"sessionId":"s-lim","status":"idle","statusUpdatedAt":%s000}\n' "$llpid" "$(date +%s)" >"$H/.claude/sessions/$llpid.json"
printf '{"oauthAccount":{"emailAddress":"lim@example.com","planDisplayName":"Pro","organizationRateLimitTier":"default_claude_pro","hasExtraUsageEnabled":false}}\n' >"$H/.claude.json"
lim=$((($(date +%s) + 7200) / 60 * 60))
cllimit() { # cllimit RESET-EPOCH: the turn ends at the limit, its time in UTC
	local t
	t=$(TZ=UTC date -d "@$1" +%I:%M%p) t=${t#0} t=${t,,} t=${t/:00/}
	[[ $(TZ=UTC date -d "@$1" +%F) == "$(TZ=UTC date +%F)" ]] || t="$(TZ=UTC date -d "@$1" '+%b %-d'), $t"
	printf '{"parentUuid":"p","isSidechain":false,"type":"assistant","uuid":"u","timestamp":"%s","message":{"model":"<synthetic>","role":"assistant","stop_reason":"stop_sequence","type":"message","usage":{"input_tokens":0,"output_tokens":0},"content":[{"type":"text","text":"You'"'"'ve hit your session limit · resets %s (UTC)"}]},"error":"rate_limit","isApiErrorMessage":true,"sessionId":"s-lim"}\n' "$(date -u +%Y-%m-%dT%H:%M:%S.123Z)" "$t"
}
{
	printf '{"type":"user","message":{"role":"user","content":"go on"},"timestamp":"%s"}\n' "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
	cllimit "$lim"
	printf '{"type":"last-prompt"}\n'
} >"$H/.claude/projects/-w/s-lim.jsonl"
out=$(cframe 160)
check "a Claude Code at its usage limit: LIMIT and when it lifts, in this computer's time" "grep -qE 'claude    $(limre "$lim")' <<<\"\$out\""
llid=$(tm display -p -t work:cll '#{pane_id}')
out=$(tm run-shell "HOME=$H REVIVE_PANEL_SEL=$llid COLUMNS=160 LINES=45 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "and its peek says when the limit lifts, and how long that is" "grep -q 'PEEK · .*usage limit, back .* (in [0-9][0-9hmd ]*)' <<<\"\$out\""
# Task notifications from background agents that died at the same limit are written after the
# error as user messages; they are not the Claude going on, so the limit still holds.
printf '{"parentUuid":"p","isSidechain":false,"type":"user","timestamp":"%s","message":{"role":"user","content":"<task-notification>\\n<task-id>a5</task-id>\\n<status>failed</status>\\n<summary>Agent failed: You'"'"'ve hit your session limit</summary>\\n</task-notification>"}}\n' "$(date -u +%Y-%m-%dT%H:%M:%S.500Z)" >>"$H/.claude/projects/-w/s-lim.jsonl"
out=$(cframe 160)
check "a <task-notification> written after the limit error does not hide it: still LIMIT" "grep -qE 'claude    $(limre "$lim")' <<<\"\$out\" && ! grep -q 'claude *◆ WAITING ON YOU *cll' <<<\"\$out\""
printf '{"oauthAccount":{"emailAddress":"lim@example.com","planDisplayName":"Max","organizationRateLimitTier":"default_claude_max_5x","hasExtraUsageEnabled":false}}\n' >"$H/.claude.json"
out=$(cframe 160)
check "its account's plan changed since the panel saw the limit (Pro to Max): READY · NEW PLAN" "grep -q 'claude *◆ READY · NEW PLAN' <<<\"\$out\""
printf '{"type":"user","message":{"role":"user","content":"continue"},"timestamp":"%s"}\n{"type":"assistant","message":{"model":"claude-opus-5-5","content":[],"usage":{"input_tokens":10}},"timestamp":"%s"}\n' "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" "$(date -u +%Y-%m-%dT%H:%M:%S.500Z)" >>"$H/.claude/projects/-w/s-lim.jsonl"
out=$(cframe 160)
check "once it goes on after the limit: as before, WAITING ON YOU" "grep -q 'claude *◆ WAITING ON YOU *cll' <<<\"\$out\" && ! grep -q 'claude *◷ \|claude *◆ READY' <<<\"\$out\""
# A stop that wrote no API error record: only the informational notice "Usage limit reached ·
# set to continue automatically at <time>", in this computer's time.
printf '{"oauthAccount":{"emailAddress":"lim@example.com","planDisplayName":"Pro","organizationRateLimitTier":"default_claude_pro","hasExtraUsageEnabled":false}}\n' >"$H/.claude.json"
clt=$(date -d "@$lim" +%I:%M%p | tr 'A-Z' 'a-z') clt=${clt#0}
printf '{"type":"system","subtype":"informational","content":"Usage limit reached · set to continue automatically at %s","isMeta":false,"timestamp":"%s"}\n' "$clt" "$(date -u +%Y-%m-%dT%H:%M:%S.200Z)" >>"$H/.claude/projects/-w/s-lim.jsonl"
out=$(cframe 160)
check "a session stopped with only the informational 'Usage limit reached · set to continue automatically at …' row: LIMIT" "grep -qE 'claude    $(limre "$lim")' <<<\"\$out\""
tm kill-window -t work:cll
rm -f "$H/.claude.json" "$H/.claude/sessions/$llpid.json"
# Stopped at its usage limit with a background shell still running: its record is idle and
# the shell makes it look busy, but the limit ended its turn, so LIMIT outranks WORKING.
mkdir -p "$T/clb"
tm new-window -d -t work -n clb -c "$T/clb" "env HOME=$H $T/bin/claude -c 'bash -c \"sleep 300\" zsh -c \"source /h/.claude/shell-snapshots/snapshot-zsh-1.sh\" & sleep 300'"
sleep 0.5
bpid=$(tm display -p -t work:clb '#{pane_pid}')
printf '{"pid":%s,"sessionId":"s-limb","status":"idle","statusUpdatedAt":%s000}\n' "$bpid" "$(date +%s)" >"$H/.claude/sessions/$bpid.json"
printf '{"oauthAccount":{"emailAddress":"lim@example.com","planDisplayName":"Pro","organizationRateLimitTier":"default_claude_pro","hasExtraUsageEnabled":false}}\n' >"$H/.claude.json"
{
	printf '{"type":"user","message":{"role":"user","content":"go on"},"timestamp":"%s"}\n' "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
	cllimit "$lim"
} >"$H/.claude/projects/-w/s-limb.jsonl"
out=$(cframe 160)
check "a Claude Code stopped at its usage limit with a background shell still running: LIMIT, not WORKING" "grep -qE 'claude    $(limre "$lim")' <<<\"\$out\" && ! grep -q 'claude *. WORKING ' <<<\"\$out\""
tm kill-window -t work:clb
rm -f "$H/.claude.json" "$H/.claude/sessions/$bpid.json"
# A pane whose shell holds two Claude Codes: one stopped with Ctrl-Z first, its record frozen
# at busy, and one running after it, idle. The row is the running one's. The shell runs a
# script, so its own command line doesn't name claude.
mkdir -p "$T/clz"
printf '%q -c "sleep 300; :" & sleep 0.5; kill -STOP $!\n%q -c "sleep 300; :" & wait $!; sleep 300\n' "$T/bin/claude" "$T/bin/claude" >"$T/two-claudes.sh"
tm new-window -d -t work -n clz -c "$T/clz" "env HOME=$H bash $T/two-claudes.sh"
zpid=$(tm display -p -t work:clz '#{pane_pid}') zs="" zl=""
for _ in $(seq 1 40); do
	read -r zs zl < <(pgrep -P "$zpid" -f "$T/bin/claude" | sort -n | tr '\n' ' ')
	[[ -n $zl && $(ps -o stat= -p "$zs") == T* ]] && break
	sleep 0.1
done
printf '{"pid":%s,"sessionId":"s-z1","status":"busy"}\n' "$zs" >"$H/.claude/sessions/$zs.json"
printf '{"pid":%s,"sessionId":"s-z2","status":"idle","statusUpdatedAt":%s000}\n' "$zl" "$(date +%s)" >"$H/.claude/sessions/$zl.json"
out=$(cframe 160)
check "a pane with a stopped agent first and a running one after it shows the running one's state" "grep -q 'claude *◆ WAITING ON YOU *clz' <<<\"\$out\" && ! grep -q 'WORKING *clz' <<<\"\$out\""
pkill -P "$zl"; kill "$zl"; sleep 0.3
out=$(cframe 160)
check "with only the stopped one left, the row is its" "grep -q 'claude *. WORKING *clz' <<<\"\$out\""
pkill -KILL -P "$zs"; kill -KILL "$zs"
tm kill-window -t work:clz
rm -f "$H/.claude/sessions/$zs.json" "$H/.claude/sessions/$zl.json"
tm kill-window -t work:cl;tm kill-window -t work:cx; tm kill-window -t work:cl2

echo "access"
# The key bar offers G only while there's something for it: access waiting, or approved and
# not lapsed. A declined one isn't something for G. Access shows in MESSAGES; LINKS · SAVES
# (the right-hand column, after the last │) keeps to links and saves.
side() { grep -F ' │ ' | sed 's/.* │ //'; }
iid=0123456789abcdef0123456789abcdef
check "with nothing waiting or approved, the bar has no [G]rant access" "! frame 200 50 | grep -cF '[G]rant access' >/dev/null"
mkdir -p "$T/mail/intros/$iid" && echo "x@far" >"$T/mail/intros/$iid/from" && echo "y@near" >"$T/mail/intros/$iid/to"
out=$(frame 200 50)
check "with one waiting, the bar offers [G]rant access" "grep -qF '[G]rant access' <<<\"\$out\""
check "and MESSAGES shows it waiting, not failed" "grep -qF '⚑ waiting for [G]rant access x@far→y@near' <<<\"\$out\" && ! grep -qF '✗' <<<\"\$out\""
check "and LINKS · SAVES has no access lines" "side <<<\"\$out\" | grep -cF 'SAVED' >/dev/null && ! side <<<\"\$out\" | grep -cE '⚑|waiting|approved|rant access' >/dev/null"
rm -rf "$T/mail/intros/$iid"
# The agent waiting for access shows it in its STATE, by its name@host: here, a pane named
# acc-sh on this computer.
tm set-option -p -t work:0.0 @agent acc-sh
mkdir -p "$T/mail/intros/$iid" && echo "acc-sh@$(hostname -s 2>/dev/null || uname -n)" >"$T/mail/intros/$iid/from" && echo "y@near" >"$T/mail/intros/$iid/to"
check "an agent waiting for access shows [G]RANT ACCESS in its STATE" "frame 200 50 | grep -cE 'acc-sh .*⚑ \[G\]RANT ACCESS' >/dev/null"
rm -rf "$T/mail/intros/$iid"
check "and once it's answered, its STATE is back" "! frame 200 50 | grep -cF 'RANT ACCESS' >/dev/null"
tm set-option -p -u -t work:0.0 @agent
printf 'allow s:a1@h s:b1@h a@h b@h %s\n' $(($(date +%s) - 90000)) >"$T/mail/grants"
out=$(frame 200 50)
check "an approval that has lapsed isn't offered, and has no approved line" "! grep -qF '[G]rant access' <<<\"\$out\" && ! grep -qF ' approved' <<<\"\$out\""
printf 'deny s:c1@h s:d1@h c@h d@h %s\n' "$(date +%s)" >>"$T/mail/grants"
out=$(frame 200 50)
check "a declined one is offered (G clears it), and has no approved line" "grep -qF '[G]rant access' <<<\"\$out\" && ! grep -qF ' approved' <<<\"\$out\""
printf 'allow s:a1@h s:b1@h a@h b@h %s\n' "$(date +%s)" >>"$T/mail/grants"
out=$(frame 200 50)
check "an approved one is, with one summary line in MESSAGES" "grep -qF '[G]rant access' <<<\"\$out\" && [[ \$(grep -cF '✓ 1 approved · [G] to see' <<<\"\$out\") == 1 ]] && ! side <<<\"\$out\" | grep -cF 'approved' >/dev/null"
rm -f "$T/mail/grants"
# A held message waiting for access says so in MESSAGES: not failed, waiting on you. It stays
# at the top however many messages come after it, and goes once it's delivered.
mkdir -p "$T/mail/intros/$iid" && echo "lr@far" >"$T/mail/intros/$iid/from" && echo "dr@near" >"$T/mail/intros/$iid/to" && echo 1 >"$T/mail/intros/$iid/created"
mv "$AGENT_SAY_MAILBOX" "$T/mailbox.keep" 2>/dev/null
printf '## [lr@far -> dr@near 2026-11-09T19:00:00Z] #h1.0001 (held: waiting for access)\nplease run it\n\n' >"$AGENT_SAY_MAILBOX"
for m in 1 2 3 4 5 6 7 8 9 10; do printf '## [a@h -> b@h 2026-11-09T19:%02d:00Z] #m%s\nnote %s\n\n' "$m" "$m" "$m" >>"$AGENT_SAY_MAILBOX"; done
out=$(frame 200 50)
check "a held message shows waiting for [G]rant access, not ✗" "grep -qF '⚑ waiting for [G]rant access lr@far→dr@near · please run it' <<<\"\$out\" && ! grep -qF '✗' <<<\"\$out\" && ! grep -qF 'held ·' <<<\"\$out\""
check "and with many messages after it, it's still there, first" "grep -qF 'note 10' <<<\"\$out\" && ! grep -qF 'note 6' <<<\"\$out\" && grep -A1 'MESSAGES ▓▒░' <<<\"\$out\" | grep -cF 'waiting for [G]rant access lr@far' >/dev/null"
printf '## [lr@far -> dr@near 2026-11-09T19:54:00Z] #h1.0001 (delivered)\nplease run it\n\n' >>"$AGENT_SAY_MAILBOX"
rm -rf "$T/mail/intros/$iid"
out=$(frame 200 50)
check "once delivered, a plain delivered row" "grep -qF '✉ lr@far→dr@near please run it' <<<\"\$out\" && ! grep -qF 'waiting for' <<<\"\$out\""
rm -f "$AGENT_SAY_MAILBOX"; mv "$T/mailbox.keep" "$AGENT_SAY_MAILBOX" 2>/dev/null
# A held message's row says what became of it: held, then delivered (no ✗), under one id. One
# refused for an agent session that changed says it has changed, not the raw error.
mv "$AGENT_SAY_MAILBOX" "$T/mailbox.keep" 2>/dev/null
printf '## [lr@far -> dr@near 2026-11-09T19:00:00Z] #h1.0001 (held: waiting for access)\nplease run it\n\n## [cx@far -> dr@near 2026-11-09T19:01:00Z] #h2.0001 (NOT DELIVERED: agent-say: the agent session in dr has changed since it was given permission; not sent)\nold one\n\n## [lr@far -> dr@near 2026-11-09T19:54:00Z] #h1.0001 (delivered)\nplease run it\n\n' >"$AGENT_SAY_MAILBOX"
out=$(frame 200 50)
check "a held message, once delivered, shows as delivered, once" "[[ \$(grep -c 'please run it' <<<\"\$out\") == 1 ]] && grep -q '✉ lr@far→dr@near please run it' <<<\"\$out\""
check "one refused because it is not the tab allowed says so" "grep -q '✗ cx@far→dr@near not delivered: dr has changed since it was allowed · old one' <<<\"\$out\""
# A message's time is written in UTC and shown in this computer's, in 24-hour time.
out=$(tm run-shell "TZ=America/Los_Angeles REVIVE_PANEL_PEEK=0 COLUMNS=200 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "a message's time is this computer's, 24-hour (19:01Z in Los Angeles is 11:01)" "grep -q '11:01 ✗ cx@far→dr@near' <<<\"\$out\" && ! grep -q '19:01 ✗' <<<\"\$out\""
rm -f "$AGENT_SAY_MAILBOX"; mv "$T/mailbox.keep" "$AGENT_SAY_MAILBOX" 2>/dev/null
# Queued counts only messages still being tried: one whose process a reboot ended (nothing
# touched in 5 minutes) isn't waiting for anything.
mkdir -p "$T/mail/queue"
echo dead >"$T/mail/queue/msg.dead1" && echo busy >"$T/mail/queue/msg.dead1.err" && touch -d '-2 days' "$T/mail/queue/msg.dead1" "$T/mail/queue/msg.dead1.err"
echo live >"$T/mail/queue/msg.live1" && echo busy >"$T/mail/queue/msg.live1.err" && touch -d '-2 days' "$T/mail/queue/msg.live1"
out=$(frame 200 50)
check "queued counts the one still being tried, not one a reboot ended" "grep -qF '⧗ 1 queued, waiting for a busy pane' <<<\"\$out\""
rm -f "$T/mail/queue/msg.live1" "$T/mail/queue/msg.live1.err"
out=$(frame 200 50)
check "and with only that one left, no queued line" "! grep -qF 'queued, waiting' <<<\"\$out\""
rm -rf "$T/mail/queue"
# The I window, live. Its popup for the approval code is a stand-in here (no client is attached
# to show a real one): a tmux in front of the real one that runs the popup's own command, reads
# the code it shows and types back the right one, or a wrong one, as $T/popup.code says.
mkdir -p "$T/popbin"
cat >"$T/popbin/tmux" <<POP
#!/bin/bash
if [[ \$1 == display-popup ]]; then
	echo "\$*" >>"$T/popup.log"
	cmd=\${!#}
	# The small one while it approves: it only waits, and draws nothing here (no client).
	[[ " \$* " == *" -B "* ]] && { eval "\$cmd" >/dev/null 2>&1; exit 0; }
	coproc P { eval "\$cmd"; }
	buf=""
	while IFS= read -r -N1 -t 5 c <&"\${P[0]}"; do buf+=\$c; [[ \$buf =~ Type\ ([0-9]{4})\  ]] && break; done
	if [[ \$(cat "$T/popup.code") == right ]]; then echo "\${BASH_REMATCH[1]}" >&"\${P[1]}"; else echo 0000 >&"\${P[1]}"; fi
	wait "\$P_PID"
	exit 0
fi
exec $(command -v tmux) "\$@"
POP
chmod +x "$T/popbin/tmux"
ia=1111111111111111aaaaaaaaaaaaaaaa ib=2222222222222222bbbbbbbbbbbbbbbb
intro() { # intro ID FROM TO TEXT
	mkdir -p "$T/mail/intros/$1/held"
	echo "s:$1@${2#*@}" >"$T/mail/intros/$1/from-session"; echo "s:to$1@${3#*@}" >"$T/mail/intros/$1/to-session"
	echo "$2" >"$T/mail/intros/$1/from"; echo "$3" >"$T/mail/intros/$1/to"; printf '%s' "$4" >"$T/mail/intros/$1/intro"
	date +%s >"$T/mail/intros/$1/created"
}
intro $ia live-root@far.invalid dev-root@near.invalid 'may I ask dev-root about the failing build?'
intro $ib cx@far.invalid dev-root@near.invalid 'hello'
# And each answered the other before you did: an introduction waits the other way too.
ic=3333333333333333cccccccccccccccc id=4444444444444444dddddddddddddddd
back() { # back ID AS-ID: AS-ID's introduction the other way, from the same two sessions
	intro "$1" "$(cat "$T/mail/intros/$2/to")" "$(cat "$T/mail/intros/$2/from")" 'and back'
	cp "$T/mail/intros/$2/to-session" "$T/mail/intros/$1/from-session"; cp "$T/mail/intros/$2/from-session" "$T/mail/intros/$1/to-session"
}
back $ic $ia; back $id $ib
# Why each asks: one line agent-say keeps; an agent's words, so escapes in it never paint.
# The other way's has none (an older agent-say): how its message opens stands in.
printf 'needs the logs\e[48;5;201m\e]0;pwned\a\n' >"$T/mail/intros/$ia/why"
# The agent sessions each link reports in those panes now: the same ones that asked.
mkdir -p "$T/mail/links/far.invalid" "$T/mail/links/near.invalid"
printf 'live-root %s\ncx %s\n' $ia $ib >"$T/mail/links/far.invalid/sessions"
printf 'dev-root to%s\n' $ia >"$T/mail/links/near.invalid/sessions"
printf 'allow s:a1@far.invalid s:b1@near.invalid ann@far.invalid bob@near.invalid %s\ndeny s:c1@far.invalid s:d1@near.invalid cat@far.invalid dan@near.invalid %s\n' $(($(date +%s) - 3600)) "$(date +%s)" >"$T/mail/grants"
tm new-window -d -t work -n acc "env PATH=$T/popbin:\$PATH AGENT_SAY_SSH=false REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
ascreen() { tm capture-pane -p -t work:acc; }
wait_a() { for _ in $(seq 1 ${2:-30}); do ascreen | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
gone_a() { for _ in $(seq 1 30); do ascreen | grep -cF -- "$1" >/dev/null || return 0; sleep 0.2; done; return 1; }
akey() { tm send-keys -t work:acc "$@"; sleep 0.4; }
state() { { cat "$T/mail/grants"; ls "$T/mail/intros"; } 2>/dev/null | md5sum; }
wait_a 'C O N T R O L' >/dev/null
check "MESSAGES shows each waiting one, and the approved ones as a count" "wait_a 'waiting for [G]rant access live-root@far.invalid→dev' && wait_a 'waiting for [G]rant access cx@far.invalid→dev-root@near' && wait_a '✓ 1 approved · [G] to see'"
check "the bar offers [G]rant access" "wait_a '[G]rant access'"
before=$(state)
akey g
check "G opens LINK AGENTS TOGETHER: WAITING, then APPROVED with the time left" "wait_a 'LINK AGENTS TOGETHER' && wait_a 'WAITING' && wait_a 'APPROVED' && wait_a 'ann@far.invalid → bob@near.invalid · 2' && wait_a 'm left'"
check "each waiting one as FROM → TO, and the declined one under DECLINED, after APPROVED" "ascreen | grep -cF '1  live-root@far.invalid → dev-root@near.invalid' >/dev/null && ascreen | grep -cF '2  cx@far.invalid' >/dev/null && wait_a 'DECLINED' && ascreen | grep -cF '6  cat@far.invalid → dan@near.invalid · ' >/dev/null && ascreen | awk '/APPROVED/ {a = NR} /DECLINED/ {d = NR} END {exit !(a && d > a)}'"
check "the headings aren't choices" "! ascreen | grep -cE '[0-9] (WAITING|APPROVED|DECLINED)' >/dev/null"
check "one approved and one declined: a last line removes them all, denies named" "wait_a '7  Remove all grants and denies'"
akey Escape
check "Esc closes it, nothing changed" "gone_a 'APPROVED' && [[ \$(state) == '$before' ]]"
akey i
check "I, the key it had before, still opens it" "wait_a 'LINK AGENTS TOGETHER' && wait_a 'WAITING'"
akey 1
check "a waiting one shows its words, and Approve or Deny" "wait_a 'may I ask dev-root about the failing build?' && wait_a '1  Approve' && wait_a '2  Deny' && ! ascreen | grep -cF 'has changed since asking' >/dev/null"
check "under its title, why each of the two asks, one line each, never a choice" "wait_a 'why (live-root): needs the logs' && wait_a 'why (dev-root): and back' && ! ascreen | grep -cE '[0-9]  why' >/dev/null"
check "and the escapes in a reason don't paint the screen" "! tm capture-pane -p -e -t work:acc | grep -cF \$'\\e[48;5;201m' >/dev/null && ascreen | grep -cF 'needs the logs[48;5;201m]0;pwned' >/dev/null"
# Esc there goes back to the list (one box at a time, below); Esc on that closes it.
akey Escape; gone_a '2  Deny' >/dev/null; wait_a 'LINK AGENTS TOGETHER' >/dev/null; akey Escape; gone_a 'LINK AGENTS TOGETHER' >/dev/null
# Not the tab that asked (another one has its name now): the window says so.
printf 'live-root s-new\ncx %s\n' $ib >"$T/mail/links/far.invalid/sessions"
akey g; wait_a 'WAITING' >/dev/null; akey 1
check "one that is not the tab that asked says so" "wait_a 'live-root has changed since asking' && wait_a '1  Approve'"
printf 'live-root %s\ncx %s\n' $ia $ib >"$T/mail/links/far.invalid/sessions"
akey Escape
check "Esc there goes back to the list, nothing changed" "gone_a '2  Deny' && wait_a 'LINK AGENTS TOGETHER' && [[ \$(state) == '$before' ]] && [[ ! -e $T/popup.log ]]"
akey Escape
check "and Esc on the list closes it" "gone_a 'LINK AGENTS TOGETHER' && [[ \$(state) == '$before' ]]"
echo wrong >"$T/popup.code"
akey g; wait_a 'WAITING' >/dev/null; akey 1; wait_a '1  Approve' >/dev/null; akey 1
check "Approve asks for the code in a popup; a wrong one approves nothing" "wait_a \"not approved: the code didn't match, so it's still waiting\" && grep -q '^display-popup ' $T/popup.log && [[ \$(state) == '$before' ]] && nobox ascreen"
echo right >"$T/popup.code"; : >"$T/popup.log"
akey g; wait_a 'WAITING' >/dev/null; akey 1; wait_a '1  Approve' >/dev/null; akey 1
check "the code typed back approves it" "wait_a 'live-root@far.invalid and dev-root@near.invalid can talk now' && [[ ! -e $T/mail/intros/$ia ]] && grep -q '^allow s:$ia@far.invalid s:to$ia@near.invalid live-root@far.invalid dev-root@near.invalid [0-9]*\$' $T/mail/grants"
check "the one the other way with it, and only that one" "[[ ! -e $T/mail/intros/$ic && -e $T/mail/intros/$ib && -e $T/mail/intros/$id ]]"
check "and then just the panel: no box asks again" "sleep 1 && ! ascreen | grep -cE 'LINK AGENTS TOGETHER|[0-9]  (Approve|Deny)' >/dev/null && [[ \$(grep -c '^display-popup -E -w 76 ' $T/popup.log) == 1 ]]"
akey g; wait_a 'WAITING' >/dev/null; akey 1; wait_a '2  Deny' >/dev/null; akey 2
check "Deny declines it, both ways" "wait_a \"declined: cx@far.invalid and dev-root@near.invalid can't talk\" && [[ ! -e $T/mail/intros/$ib && ! -e $T/mail/intros/$id ]] && [[ \$(grep -c '^deny s:$ib@far.invalid ' $T/mail/grants) == 1 ]]"
check "with nothing waiting, MESSAGES has no waiting line" "gone_a 'waiting for [G]rant access' && wait_a '✓ 2 approved'"
before=$(state)
akey g; wait_a 'APPROVED' >/dev/null
check "with nothing waiting, LINK AGENTS TOGETHER lists APPROVED and DECLINED only" "! ascreen | grep -cF 'WAITING' >/dev/null && wait_a 'DECLINED' && ascreen | grep -cF '1  ann@far.invalid → bob@near.invalid' >/dev/null"
akey 1
check "an approved one offers Refresh or Remove" "wait_a '1  Refresh' && wait_a '2  Remove'"
akey Escape
check "Esc there changes nothing, and the list is back" "gone_a '2  Remove' && wait_a 'LINK AGENTS TOGETHER' && [[ \$(state) == '$before' ]]"
akey Escape; gone_a 'LINK AGENTS TOGETHER' >/dev/null
echo wrong >"$T/popup.code"; : >"$T/popup.log"
akey g; wait_a 'APPROVED' >/dev/null; akey 1; wait_a '1  Refresh' >/dev/null; akey 1
check "Refresh asks for the code in the same popup; a wrong one is turned away" "wait_a \"not refreshed: the code didn't match\" 60 && grep -q '^display-popup ' $T/popup.log"
check "and refreshes nothing" "[[ \$(state) == '$before' ]]"
echo right >"$T/popup.code"
start=$(date +%s)
akey g; wait_a 'APPROVED' >/dev/null; akey 1; wait_a '1  Refresh' >/dev/null; akey 1
check "Refresh restarts its day" "wait_a 'refreshed: ann@far.invalid → bob@near.invalid · 24h left' && awk -v s=$start '\$4 == \"ann@far.invalid\" && \$6 >= s {f = 1} END {exit !f}' $T/mail/grants"
check "and logs it" "grep -q ' refresh s:a1@far.invalid s:b1@near.invalid ' $T/mail/grants.log"
akey g; wait_a 'APPROVED' >/dev/null; akey 1; wait_a '2  Remove' >/dev/null; akey 2
check "Remove takes it away" "wait_a 'removed: ann@far.invalid → bob@near.invalid' && ! grep -q 'ann@far.invalid' $T/mail/grants && grep -q 'live-root@far.invalid' $T/mail/grants"
# Three approved, two of them one pair both ways (revoke takes a pair both ways), and one
# waiting, and the two declined: Remove all is a last line, No first, and takes the approved
# and the declined ones, never the waiting one.
printf 'allow s:to%s@near.invalid s:%s@far.invalid dev-root@near.invalid live-root@far.invalid %s\nallow s:e1@far.invalid s:f1@near.invalid eve@far.invalid fay@near.invalid %s\n' $ia $ia "$(date +%s)" "$(date +%s)" >>"$T/mail/grants"
intro $ib cx@far.invalid dev-root@near.invalid 'hello'
before=$(state)
akey g; wait_a 'APPROVED' >/dev/null
check "two or more approved: Remove all grants and denies is the last line" "wait_a '7  Remove all grants and denies' && ascreen | grep -cF '4  eve@far.invalid → fay@near.invalid' >/dev/null && ascreen | grep -cF '6  cx@far.invalid → dev-root@near.invalid · ' >/dev/null"
akey 7
check "it asks first, No first" "wait_a 'REMOVE ALL GRANTS AND DENIES?' && wait_a \"Approved agents can't message until you approve them again.\" && wait_a 'Declined agents can ask again.' && wait_a 'Pending ones stay pending.' && ascreen | grep -cF '▶ 1  No, keep them' >/dev/null && wait_a '2  Yes, remove all 5'"
akey Enter
check "Enter there (No) removes nothing, and no box" "gone_a 'REMOVE ALL GRANTS AND DENIES?' && nobox ascreen && [[ \$(state) == '$before' ]]"
akey g; wait_a 'Remove all grants and denies' >/dev/null; akey 7; wait_a '2  Yes, remove all 5' >/dev/null; akey 2
check "Yes removes every approved and declined one, and leaves the waiting one" "wait_a 'Removed all grants and denies' && ! grep -qE '^(allow|deny) ' $T/mail/grants && [[ -e $T/mail/intros/$ib ]] && nobox ascreen"
check "with none approved, MESSAGES has no approved count" "gone_a ' approved'"
rm -rf "$T/mail/intros/$ib"
rm -f "$T/mail/grants"
check "with nothing left, the bar has no [G]rant access" "gone_a '[G]rant access' && gone_a ' approved'"
akey g
check "and G with nothing waiting or approved opens nothing, and no box" "sleep 1.5 && nobox ascreen && ! ascreen | grep -cF 'LINK AGENTS TOGETHER' >/dev/null"
# One approved alone: no line removes them all.
printf 'allow s:a1@far.invalid s:b1@near.invalid ann@far.invalid bob@near.invalid %s\n' "$(date +%s)" >"$T/mail/grants"
akey g; wait_a 'APPROVED' >/dev/null
check "with one approved alone, no line removes them all" "wait_a '1  ann@far.invalid → bob@near.invalid' && ! ascreen | grep -cF 'Remove all' >/dev/null"
akey Escape; gone_a 'LINK AGENTS TOGETHER' >/dev/null
rm -f "$T/mail/grants"; gone_a '[G]rant access' >/dev/null
# His case: a pair he declined by mistake, and nothing else. G lists it under DECLINED, Keep
# first; Clear takes it away, so the pair's next message is a new introduction, not declined.
# gstate A B: agent-say's own grant_state for the pair, on this mailbox's grants.
gstate() {
	bash -c 'GRANTS=$1/grants INTROS=$1/intros SESSION_TTL=86400; cull_sessions() { :; }
		eval "$(sed -n -e "/^pair_id() /p" -e "/^grant_state() /,/^}/p" "$2")"; grant_state "$3" "$4"' _ "$T/mail" "$ROOT/bin/agent-say" "$1" "$2"
}
mydeny() { printf 'deny s:k1@far.invalid s:m1@near.invalid kim@far.invalid max@near.invalid %s\n' "$(date +%s)" >"$T/mail/grants"; }
mydeny
check "his case: one pair declined, and agent-say holds it declined" "[[ \$(gstate s:k1@far.invalid s:m1@near.invalid) == denied ]]"
check "the bar offers [G]rant access for it" "wait_a '[G]rant access'"
before=$(state)
akey g
check "G lists it under DECLINED, with the time left" "wait_a 'DECLINED' && wait_a '1  kim@far.invalid → max@near.invalid · 2' && ! ascreen | grep -cE 'WAITING|APPROVED' >/dev/null"
check "one declined alone: a last line removes it" "wait_a '2  Remove all grants and denies'"
akey 1
check "a declined one offers Keep, then Clear" "wait_a '▶ 1  Keep' && wait_a '2  Clear'"
akey Enter
check "Enter there (Keep) clears nothing, and no box" "gone_a '2  Clear' && nobox ascreen && [[ \$(state) == '$before' ]]"
akey g; wait_a 'DECLINED' >/dev/null; akey 1; wait_a '2  Clear' >/dev/null; akey 2
check "Clear takes it away" "wait_a 'cleared: kim@far.invalid → max@near.invalid' && ! grep -q '^deny ' $T/mail/grants && nobox ascreen"
check "and agent-say no longer holds the pair declined: its next message asks again" "[[ \$(gstate s:k1@far.invalid s:m1@near.invalid) == none ]]"
# Remove all, for one decline alone (nothing else to clear it with, before).
mydeny
akey g; wait_a '2  Remove all grants and denies' >/dev/null; akey 2
check "one declined alone: Remove all asks first, No first, for it alone" "wait_a 'REMOVE ALL GRANTS AND DENIES?' && wait_a 'Declined agents can ask again.' && ! ascreen | grep -cF 'Approved agents' >/dev/null && ascreen | grep -cF '▶ 1  No, keep them' >/dev/null && wait_a '2  Yes, remove it'"
akey 2
check "and Yes clears it" "wait_a 'Removed all grants and denies' && ! grep -q '^deny ' $T/mail/grants && [[ \$(gstate s:k1@far.invalid s:m1@near.invalid) == none ]] && nobox ascreen"
akey q
tm kill-window -t work:acc 2>/dev/null
rm -rf "$T/mail/intros" "$T/mail/grants"* "$T/popup.log"
# The real popup, on a client attached to a tmux of its own (work:gclient is its terminal):
# once the code is typed, the popup asking for it closes at once, and a small box says the
# approval is under way until it's done. popbox < CAPTURE (capture-pane -e) [BG]: the popup
# with tmux's border on it, as "ROWS BLANK BG", BLANK its rows that are nothing but its
# background BG; with none open, "none", or "painted" when a row still has 20 blank cells in BG.
# waitbox < CAPTURE: the small box (its ACCESS tab) as "LEFT WIDTH ROWS SCREENWIDTH", or "0 0 0 0".
cat >"$T/popbox.py" <<'PY'
import re, sys
bg, grid = "", []
for line in sys.stdin.read().split("\n"):
    cells = []
    for m in re.finditer(r"\x1b\[([0-9;]*)m|(.)", line):
        if m.group(2) is not None:
            cells.append((m.group(2), bg))
            continue
        ps = (m.group(1) or "0").split(";")
        i = 0
        while i < len(ps):
            p = int(ps[i] or 0)
            if p in (0, 49): bg = ""
            elif p in (38, 48):
                n = 3 if ps[i + 1:i + 2] == ["5"] else 5
                if p == 48: bg = ";".join(ps[i:i + n])
                i += n - 1
            elif 40 <= p <= 47 or 100 <= p <= 107: bg = str(p)
            i += 1
    grid.append(cells)
text = ["".join(c for c, _ in r) for r in grid]
top = next((y for y, t in enumerate(text) if re.search(r"┌─{60,}┐", t)), None)
if top is None:
    want = sys.argv[1] if len(sys.argv) > 1 else ""
    painted = want and any(re.search(r"(?:\x00 ){20}", "".join(("\x00" if b == want else "\x01") + c for c, b in r)) for r in grid)
    print("painted" if painted else "none")
    sys.exit()
m = re.search(r"┌─{60,}┐", text[top])
x0, x1 = m.start(), m.end() - 1
rows = blank = 0
pbg = ""
for y in range(top + 1, len(grid)):
    if text[y][x0:x0 + 1] == "└": break
    inner = grid[y][x0 + 1:x1]
    rows += 1
    if inner and all(c == " " and b for c, b in inner): blank += 1
    pbg = pbg or (inner[0][1] if inner else "")
print(rows, blank, pbg)
PY
cat >"$T/waitbox.py" <<'PY'
import sys
rows = sys.stdin.read().split("\n")
for y, t in enumerate(rows):
    x = t.find("╔═░▒▓ ACCESS ▓▒░")
    if x < 0: continue
    h = 1
    for u in rows[y + 1:]:
        h += 1
        if u[x:x + 1] == "╚": break
    print(x, t.find("╗", x) - x + 1, h, max(len(r) for r in rows))
    break
else:
    print(0, 0, 0, 0)
PY
G=$T/gmail gi=5555555555555555eeeeeeeeeeeeeeee
mkdir -p "$G/intros/$gi/held" "$G/links/far.invalid" "$G/links/near.invalid"
echo "s:$gi@far.invalid" >"$G/intros/$gi/from-session"; echo "s:to$gi@near.invalid" >"$G/intros/$gi/to-session"
echo live-root@far.invalid >"$G/intros/$gi/from"; echo dev-root@near.invalid >"$G/intros/$gi/to"
printf 'may I ask?' >"$G/intros/$gi/intro"; date +%s >"$G/intros/$gi/created"; echo hello >"$G/intros/$gi/held/1"
printf 'live-root %s\n' $gi >"$G/links/far.invalid/sessions"; printf 'dev-root to%s\n' $gi >"$G/links/near.invalid/sessions"
tg() { tmux -L "revive-panel-grant-$$" -f /dev/null "$@"; }
tg new-session -d -s gt -x 120 -y 40 "env AGENT_SAY_SSH=false REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$G/mailbox.md REVIVE_PANEL_REFRESH=1 $PANEL"
tm new-window -d -t work -n gclient "env -u TMUX TERM=tmux-256color tmux -L revive-panel-grant-$$ -f /dev/null attach -t gt"
gscr() { tm capture-pane -p -t work:gclient "$@"; }
wait_g() { for _ in $(seq 1 30); do gscr | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
wait_g 'C O N T R O L' >/dev/null
# One box at a time: each box opened from another shows over the panel drawn clean, never over
# the one it came from (gpane: the panel's own screen, under the popup). Esc on it brings that
# one back as it was, alone.
gpane() { tg capture-pane -p -t gt:0; }
tg send-keys -t gt:0 g; wait_g 'WAITING' >/dev/null; sleep 0.3
glist=$(boxof gpane)
tg send-keys -t gt:0 1; wait_g '1  Approve' >/dev/null; sleep 0.3
gbox=$(boxof gpane)
check "a box opened from another shows alone: the list it came from is gone" "[[ \$(nboxes gpane) == 1 ]] && ! gpane | grep -cF 'LINK AGENTS TOGETHER' >/dev/null"
tg send-keys -t gt:0 1
check "Approve's code popup opens over the panel drawn clean: one box on the screen, none under it" "wait_g 'and press Enter' && [[ \$(nboxes gpane) == 0 && \$(nboxes gscr) == 1 ]]"
tm send-keys -t work:gclient Escape
check "Esc on the popup brings back the box it came from, as it was, and only that" "same_box gpane \"\$gbox\" && sleep 1.5 && same_box gpane \"\$gbox\" && same_box gscr \"\$gbox\" && ! gscr | grep -cF 'and press Enter' >/dev/null"
check "and approves nothing, nor says the code didn't match" "[[ -e $G/intros/$gi ]] && ! grep -qs '^allow' $G/grants && ! gscr | grep -cF \"didn't match\" >/dev/null"
tg send-keys -t gt:0 Escape
check "Esc on that box brings the list back as it was, alone" "same_box gpane \"\$glist\""
tg send-keys -t gt:0 Escape
check "and Esc on the list closes it: no box" "for _ in \$(seq 1 30); do [[ \$(nboxes gpane) == 0 ]] && break; sleep 0.2; done; [[ \$(nboxes gpane) == 0 ]]"
# The same for Refresh's code popup, from an approved one's box.
# Made 29.5 minutes ago: its time left (in its title) holds still for the half minute this takes.
echo "allow s:a1@far.invalid s:b1@near.invalid ann@far.invalid bob@near.invalid $(($(date +%s) - 1770))" >"$G/grants"
tg send-keys -t gt:0 g; wait_g 'APPROVED' >/dev/null; tg send-keys -t gt:0 2; wait_g '1  Refresh' >/dev/null; sleep 0.3
gbox=$(boxof gpane)
tg send-keys -t gt:0 1
check "Refresh's code popup opens over the panel drawn clean too" "wait_g 'press Enter to refresh' && [[ \$(nboxes gpane) == 0 && \$(nboxes gscr) == 1 ]] && ! gpane | grep -cF 'Remove' >/dev/null"
tm send-keys -t work:gclient Escape
check "and Esc on it brings back Refresh or Remove, alone" "same_box gpane \"\$gbox\" && same_box gscr \"\$gbox\""
tg send-keys -t gt:0 Escape; wait_g 'LINK AGENTS TOGETHER' >/dev/null; tg send-keys -t gt:0 Escape
for _ in $(seq 1 30); do [[ $(nboxes gpane) == 0 ]] && break; sleep 0.2; done
rm -f "$G/grants"
# B's login popup, from ATTACH SERVERS (a link whose login dropped), over the panel drawn
# clean. No key was confirmed for it, so the login ends at once, in a note in the popup.
mkdir -p "$G/links/login.invalid"; touch "$G/links/login.invalid/on" "$G/links/login.invalid/login"
tg send-keys -t gt:0 B; wait_g 'ATTACH SERVERS' >/dev/null; wait_g '1  login.invalid' >/dev/null
tg send-keys -t gt:0 1
check "B's login popup opens over the panel drawn clean: ATTACH SERVERS is gone from under it" "wait_g \"Couldn't log in to login.invalid\" && [[ \$(nboxes gpane) == 0 ]] && ! gpane | grep -cF 'ATTACH SERVERS' >/dev/null"
tm send-keys -t work:gclient Enter
check "and once it closes, nothing comes back: no box" "for _ in \$(seq 1 30); do gscr | grep -cF \"Couldn't log in\" >/dev/null || break; sleep 0.2; done; sleep 0.5; [[ \$(nboxes gpane) == 0 && \$(nboxes gscr) == 0 ]]"
rm -rf "$G/links/login.invalid"
tg send-keys -t gt:0 g; wait_g 'WAITING' >/dev/null; tg send-keys -t gt:0 1; wait_g '1  Approve' >/dev/null; tg send-keys -t gt:0 1
wait_g 'and press Enter' >/dev/null
gcode=$(gscr | grep -oE 'Type [0-9]{4}' | grep -oE '[0-9]{4}')
# agent-say's lock held a while (by a live "agent-say"), so the approval takes its time.
(exec -a agent-say-hold sleep 30) & ghold=$!
mkdir -p "$G/index.lock" && echo $ghold >"$G/index.lock/pid"
tm send-keys -t work:gclient -l "$gcode"; tm send-keys -t work:gclient Enter; sleep 1.2 # the popup takes keys from the client
gwait=$(gscr); gwaite=$(gscr -e)
read -r wl ww wh sw <<<"$(python3 -I "$T/waitbox.py" <<<"$gwait")"
check "once the code is typed, the popup asking for it is gone at once: nothing on the screen asks for anything" "! grep -cE 'press Enter|Esc cancels|Esc closes' <<<\"\$gwait\" >/dev/null && [[ \$(python3 -I \"$T/popbox.py\" <<<\"\$gwaite\") == none ]]"
check "a small box says Allowing… while it approves, in the middle, over the panel drawn clean" "grep -cF '║        Allowing…         ║' <<<\"\$gwait\" >/dev/null && (( \${ww:-0} == 28 && \${wh:-0} == 5 && wl > 0 && sw - ww - 2 * wl >= -2 && sw - ww - 2 * wl <= 2 )) && [[ \$(nboxes gpane) == 0 ]]"
check "its bar moves: it's working, not stuck" "a=\$(gscr | grep -F '▓█▓'); sleep 0.3; b=\$(gscr | grep -F '▓█▓'); [[ -n \$a && -n \$b && \$a != \$b ]]"
tm send-keys -t work:gclient Escape; tm send-keys -t work:gclient C-c; tm send-keys -t work:gclient x
check "keys there change nothing: it stays until the approval is done" "sleep 0.4 && gscr | grep -cF 'Allowing…' >/dev/null && [[ -e $G/intros/$gi ]]"
kill $ghold 2>/dev/null; wait $ghold 2>/dev/null
check "and once approved, it goes by itself: the key bar says so, nothing of a popup left" "wait_g 'can talk now' && sleep 0.5 && ! gscr | grep -cF 'ACCESS' >/dev/null && [[ \$(gscr -e | python3 -I \"$T/popbox.py\") == none && \$(nboxes gscr) == 0 ]]"
check "approved as before: its grant made, the intro gone" "grep -q '^allow s:$gi@far.invalid ' $G/grants && [[ ! -e $G/intros/$gi ]]"
# Refresh's the same: the code typed back, a small box says Refreshing… till it's done.
tg send-keys -t gt:0 g; wait_g 'APPROVED' >/dev/null; tg send-keys -t gt:0 1; wait_g '1  Refresh' >/dev/null; tg send-keys -t gt:0 1
wait_g 'press Enter to refresh' >/dev/null
gcode=$(gscr | grep -oE 'Type [0-9]{4}' | grep -oE '[0-9]{4}')
(exec -a agent-say-hold sleep 30) & ghold=$!
mkdir -p "$G/index.lock" && echo $ghold >"$G/index.lock/pid"
tm send-keys -t work:gclient -l "$gcode"; tm send-keys -t work:gclient Enter; sleep 1.2
gwait=$(gscr)
read -r wl ww wh sw <<<"$(python3 -I "$T/waitbox.py" <<<"$gwait")"
check "Refresh's code typed back: a small box says Refreshing…, and nothing asks" "grep -cF '║       Refreshing…        ║' <<<\"\$gwait\" >/dev/null && (( \${ww:-0} == 28 && \${wh:-0} == 5 )) && ! grep -cE 'press Enter|Esc cancels' <<<\"\$gwait\" >/dev/null"
kill $ghold 2>/dev/null; wait $ghold 2>/dev/null
check "and goes when it's refreshed" "wait_g 'refreshed: live-root@far.invalid' && sleep 0.5 && ! gscr | grep -cF 'ACCESS' >/dev/null && [[ \$(nboxes gscr) == 0 ]]"
tg kill-server; tm kill-window -t work:gclient 2>/dev/null
echo "questions"
# rv LINE: a coloured capture's line has reverse video on (the highlighted choice's mark).
rv() { [[ $1 =~ $'\e'\[([0-9]+\;)*7(\;[0-9]+)*m ]]; }
# band LINE: a coloured capture's line has the highlight's teal band on.
band() { [[ $1 == *'48;5;31m'* ]]; }
# A stand-in agent (a copy of bash named codex) asking a question the way Claude Code draws
# one. Every key it reads is logged to OUT.keys; the answer it got goes to OUT.
mkdir -p "$T/bin" && cp "$(command -v bash)" "$T/bin/codex"
# sq TEXT: TEXT quoted as the stand-in logs it, by its own bash: printf %q differs between
# versions (4.2 writes é as \303\251), and the stand-in is the PATH's bash, not always this one.
sq() { "$T/bin/codex" -c 'printf %q "$1"' _ "$1"; }
cat >"$T/ask.sh" <<'ASK'
# A stand-in agent asking a question, as Claude Code draws one: history above, a rule, the
# question and its choices. Every key it reads goes to OUT.keys; the answer to OUT. With
# nofree, choice 5 is a plain one (as in Codex's), not a free-text box, and choice 6 isn't
# "Chat about this", which Claude Code shows only under a free-text one. As in Claude Code, it
# asks for bracketed paste, takes a paste on the free-text choice as text (line breaks and
# all), Ctrl-U there takes the line before the cursor (or the break before it), and Enter on
# it with nothing in it declines the whole question. With tabs, Left and Right go between two
# tabs, each with its own free-text choice.
out=$1 sel=1 n=6 typed="" free=1 tab=0 tabs=0
TY=("" "")
opts=("Yes" "No" "Maybe" "Later" "Type something." "Chat about this")
[[ ${2:-} == nofree ]] && opts[4]="Not now" opts[5]="Never" free=0
[[ ${2:-} == written ]] && typed="written before" # its free-text choice written in already
[[ ${2:-} == tabs ]] && tabs=1
stty -icanon -echo
printf '\e[?2004h'
show() {
	clear
	for i in $(seq 1 30); do echo "history line $i"; done
	# Claude Code's real layout: a rule, the header and question, choices 1-5, ANOTHER rule
	# before the last choice, then the footer. (A rule inside the dialog broke the old view.)
	echo; printf '─%.0s' {1..50}; echo
	if ((!tabs)); then printf '←  \e[48;5;153m ☐ Cleanup \e[49m  ✔ Submit  →\n'
	elif ((tab)); then printf '←  ☐ One  \e[48;5;153m ☐ Two \e[49m  ✔ Submit  →\n'
	else printf '←  \e[48;5;153m ☐ One \e[49m  ☐ Two  ✔ Submit  →\n'; fi
	echo; echo " Bash command:   rm -rf build"; echo " Do you want to proceed?"; echo
	for i in 1 2 3 4 5 6; do
		((i == 6)) && { printf '─%.0s' {1..50}; echo; }
		label=${opts[i-1]}
		((i == 5)) && [[ -n $typed ]] && label=${typed//$'\n'/$'\n         '} # typing on the free-text choice fills it in
		if ((i == sel)); then echo " ❯ $i. $label"; else echo "   $i. $label"; fi
		((i < 5)) && echo "      what choosing ${opts[i-1]} does"
	done
	echo; echo " Enter to select · ↑/↓ to navigate · Esc to cancel"
}
while :; do
	show
	IFS= read -rsn1 k
	if [[ $k == $'\e' ]]; then IFS= read -rsn2 -t 0.2 r; k+=$r; fi
	if [[ $k == $'\e[2' ]]; then IFS= read -rsn3 -t 0.2 r; k+=$r; fi
	if [[ $k == $'\e[200~' ]]; then
		p=""
		while IFS= read -rsn1 -d '' c; do p+=$c; [[ $p == *$'\e[201~' ]] && break; done
		p=${p%$'\e[201~'}
		printf 'paste:%q\n' "$p" >>"$out.keys"
		((sel == 5)) && typed+=$p
		continue
	fi
	printf '%q\n' "$k" >>"$out.keys"
	case $k in
	$'\e[A') ((sel > 1)) && ((sel--)) ;;
	$'\e[B') ((sel < n)) && ((sel++)) ;;
	$'\e[C' | $'\e[D') ((tabs)) && { TY[tab]=$typed; tab=$((!tab)); typed=${TY[tab]}; } ;;
	"") ((free && sel == 5)) && [[ -z $typed ]] && { echo declined >"$out"; clear; echo "User declined to answer questions"; sleep 300; }; break ;;
	$'\x7f' | $'\b') ((sel == 5)) && typed=${typed%?} ;;
	$'\x15') ((sel == 5)) && if [[ $typed == *$'\n' ]]; then typed=${typed%$'\n'}; elif [[ $typed == *$'\n'* ]]; then typed=${typed%$'\n'*}$'\n'; else typed=""; fi ;;
	$'\x0b') ;; # Ctrl-K: the cursor is always at the end
	*) ((sel == 5)) && [[ $k != $'\e'* ]] && typed+=$k ;; # as in Claude Code: type right in the dialog
	esac
done
if ((sel == 5)); then
	printf 'custom:%s\n' "$typed" >"$out"
else
	printf 'picked:%s\n' "$sel" >"$out"
fi
clear; echo "all done"; sleep 300
ASK
tm new-window -d -t work -n asker "$T/bin/codex $T/ask.sh $T/ans1"
tm set-option -p -t work:asker @agent asker
tm new-window -d -t work -n qpanel "env REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
qscreen() { tm capture-pane -p -t work:qpanel; }
wait_q() { for _ in $(seq 1 ${2:-40}); do qscreen | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
qhas() { local n; n=$(qscreen | grep -cF -- "$1"); ((n > 0)); }
qbox() { qscreen | sed -n '/QUESTION · /,/ART · \|MESSAGES/p'; }
wait_q 'asker'
for _ in $(seq 1 20); do qscreen | grep -c '▶ asker' >/dev/null && break; tm send-keys -t work:qpanel Down; sleep 0.3; done
check "a pane asking a question shows its question in place of the peek" "wait_q 'QUESTION · asker'"
aid=$(tm display -p -t work:asker '#{pane_id}')
hq=$(tm run-shell "REVIVE_PANEL_PEEK=0 REVIVE_PANEL_SEL=$aid COLUMNS=120 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "with the peek hidden, a question still opens it" "grep -q 'QUESTION · asker' <<<\"\$hq\" && ! grep -q '\[p\] show' <<<\"\$hq\""
# A pane wider than the box (130 columns, the box 96 inside its border): a long line goes on
# in the rows under it, none of it cut off, the highlighted choice's band and all. A rule the
# pane's full width is cut, not wrapped into a stub row; the footer is still the last row.
cat >"$T/wide.sh" <<'WIDE'
clear
echo "history line 1"
printf 'history %s\n' "$(printf '@%.0s' {1..110})"
printf '─%.0s' {1..130}; echo
echo " Halfway through a long feature build you need to know where every error code is defined across a large monorepo. ENDQ"
echo
echo " ❯ 1. Grep and Read through the monorepo in the main session, keeping every result in this one context window ENDC"
echo "      what it does"
echo "   2. No"
echo
echo " Enter to select · ↑/↓ to navigate · Esc to cancel"
sleep 300
WIDE
tm new-window -d -t work -n wideq "$T/bin/codex $T/wide.sh"
tm set-option -p -t work:wideq @agent wideq
sleep 0.7
wid=$(tm display -p -t work:wideq '#{pane_id}')
wraw=$(tm run-shell "REVIVE_PANEL_SEL=$wid COLUMNS=100 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once")
# wbox TITLE: the rows of the box titled TITLE, without its border and scroll bar.
wbox() { plain <<<"$wraw" | awk -v t="$1" 'index($0, t){on=1; next} on && /^╠|^╚/{exit} on' | sed 's/^║ │ \{0,1\}//; s/[[:space:]]*[▲▼░▓]\{0,1\}║$//; s/[[:space:]]*$//'; }
wjoin() { wbox "$1" | tr '\n' ' ' | tr -s ' '; }
check "a line wider than the box goes on in the rows under it, nothing cut" "wjoin 'QUESTION · wideq' | grep -cF 'Halfway through a long feature build you need to know where every error code is defined across a large monorepo. ENDQ' >/dev/null && [[ \$(wbox 'QUESTION · wideq' | grep -c 'ENDQ\|Halfway') == 2 ]]"
check "a line with no space to break at is cut at the width, every character kept" "[[ \$(wbox 'QUESTION · wideq' | tr -cd '@' | wc -c) == 110 ]]"
check "the highlighted choice's band goes on in its wrapped row" "wjoin 'QUESTION · wideq' | grep -cF '❯ 1. Grep and Read through the monorepo in the main session, keeping every result in this one context window ENDC' >/dev/null && band \"\$(grep -F ENDC <<<\"\$wraw\")\" && ! grep -qF 'Grep and Read' <<<\"\$(grep -F ENDC <<<\"\$wraw\")\""
check "a full-width rule is cut, not wrapped into a stub row" "[[ \$(wbox 'QUESTION · wideq' | grep -c '^─\\+\$') == 1 ]]"
check "the footer is still the box's last row of text" "[[ \$(wbox 'QUESTION · wideq' | grep . | tail -1) == *'Esc to cancel' ]]"
tm new-window -d -t work -n widep "echo 'peek of a wide pane: every error code is defined across a large monorepo, and the search will produce lots of output ENDP'; sleep 300"
sleep 0.5
wraw=$(tm run-shell "REVIVE_PANEL_SEL=$(tm display -p -t work:widep '#{pane_id}') COLUMNS=100 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once")
check "the peek wraps a wide pane's lines too" "wjoin 'PEEK · ' | grep -cF 'the search will produce lots of output ENDP' >/dev/null"
tm kill-window -t work:wideq; tm kill-window -t work:widep
# All of it, as in Claude Code: the question, the first and the last choice, and the footer,
# with the rule between choices 5 and 6 not cutting anything off.
for want in 'Do you want to proceed?' 'rm -rf build' '❯ 1. Yes' '5. Type something.' '6. Chat about this' 'Enter to select'; do
	check "the question view shows: $want" "(( \$(qbox | grep -cF -- '$want') > 0 ))"
done
lastrow() { tm capture-pane -p -t work:asker | tail -1 | sed 's/[[:space:]]*$//'; }
boxrow() { qbox | grep '│' | tail -1 | sed 's/^║[^│]*│ \{0,1\}//; s/[[:space:]]*[▲▼░▓]\{0,1\}║$//; s/[[:space:]]*$//'; }
# The question stands out: bold yellow; the highlighted choice in reverse video; the rest plainer.
qcolor() { tm capture-pane -e -p -t work:qpanel | grep -F -- "$1" | head -1; }
check "the question itself is bold yellow" "[[ \$(qcolor 'Do you want to proceed?') == *'93'* ]]"
check "the highlighted choice is bright, bold bright white on the teal band, not reverse video" "band \"\$(qcolor '❯ 1. Yes')\" && [[ \$(qcolor '❯ 1. Yes') == *$'\\e[97m'* ]] && ! rv \"\$(qcolor '❯ 1. Yes')\""
check "the other choices aren't" "! band \"\$(qcolor '2. No')\""
check "the tab Claude Code highlights by colour alone is on the same bright band" "band \"\$(qcolor 'Cleanup')\" && ! rv \"\$(qcolor 'Cleanup')\" && ! band \"\$(qcolor 'Do you want to proceed?')\""
check "its last row is the agent's last row" "[[ \"\$(boxrow)\" == \"\$(lastrow)\" ]]"
check "Enter offers to answer it, O the chat" "qhas '[Enter] answer' && qhas '[O] open the chat' && ! qhas '[Tab] answer'"
check "the messages step aside while a question shows" "! qhas 'MESSAGES'"
# [⇧J] focus: once, on the title of the window J goes to next, before that title's own keys.
# With two windows K goes to the same one: [⇧J/⇧K] focus.
qtabs() { qscreen | grep -oF '[⇧J/⇧K] focus' | wc -l; }
qcap() { tm capture-pane -e -p -t work:qpanel; }
check "the question's title says [⇧J/⇧K] focus, before its own keys, and nothing else does" "wait_ok '(( \$(qtabs) == 1 ))' && qscreen | grep -c 'QUESTION · asker .*\[⇧J/⇧K\] focus  \[Enter\] answer' >/dev/null && ! qscreen | grep -cF '[⇧J] focus' >/dev/null && ! qscreen | grep -cF '[⇧K] focus' >/dev/null"
# Tab, Right and Left do nothing in the panel. J moves the focus to the question's window, but
# doesn't answer it: Enter does.
tm send-keys -t work:qpanel Tab Right Left; sleep 0.7
check "Tab, Right and Left don't move the focus" "qhas '▸ PANES' && ! qhas '▸ QUESTION' && [[ ! -s $T/ans1.keys ]]"
tm send-keys -t work:qpanel J
check "J only moves the focus to the question, sending nothing" "wait_q '▸ QUESTION · asker' && ! qhas 'ANSWERING' && [[ ! -s $T/ans1.keys ]]"
check "focused, the question's border is bright magenta, the asking colour; PANES's the frame's blue" "[[ \$(qcap | wcols '▸ QUESTION') == '95 95' && \$(qcap | wcols 'PANES') == '34 34' ]]"
check "and [⇧J/⇧K] focus moves to PANES's title" "wait_ok '(( \$(qtabs) == 1 ))' && qscreen | grep -c 'PANES .*\[⇧J/⇧K\] focus ══╣' >/dev/null && ! qscreen | grep -c 'QUESTION.*\[⇧J/⇧K\] focus' >/dev/null"
tm send-keys -t work:qpanel Enter
check "Enter answers, and Esc or Ctrl-] are the ways out it offers" "wait_q 'ANSWERING asker' && qhas 'Esc or Ctrl-] leaves' && ! qhas 'Tab back'"
check "while answering no title says [⇧J/⇧K] focus: the question says how to leave" "(( \$(qtabs) == 0 ))"
tm send-keys -t work:qpanel Tab
check "Tab while answering goes to the agent, and the panel stays answering" "for _ in \$(seq 1 25); do grep -qxF \"\$'\\t'\" $T/ans1.keys 2>/dev/null && break; sleep 0.2; done; grep -qxF \"\$'\\t'\" $T/ans1.keys && qhas 'ANSWERING asker' && ! qhas '▸ PANES'"
tm send-keys -t work:qpanel C-]; wait_q 'left the question' >/dev/null
: >"$T/ans1.keys"
tm send-keys -t work:qpanel K
check "K: the focus back on PANES's title highlighted, [⇧J/⇧K] focus on the question's" "wait_q '▸ PANES' && ! qhas '▸ QUESTION' && qscreen | grep -c 'QUESTION · asker .*\[⇧J/⇧K\] focus' >/dev/null"
tm send-keys -t work:qpanel Enter
check "Enter starts answering, and says how to leave" "wait_q 'ANSWERING asker' && qhas 'Ctrl-] leaves'"
tm send-keys -t work:qpanel C-]
check "Ctrl-] leaves without sending anything" "wait_q 'left the question' && ! qhas 'ANSWERING' && [[ ! -s $T/ans1.keys && ! -e $T/ans1 ]]"
# Esc leaves too, and isn't sent: in Claude Code it cancels the question, and the agent is told
# you declined to answer.
tm send-keys -t work:qpanel Enter; wait_q 'ANSWERING asker' >/dev/null
tm send-keys -t work:qpanel Escape
check "Esc leaves without sending anything, the question still waiting" "wait_q 'left the question' && ! qhas 'ANSWERING' && qhas 'QUESTION · asker' && [[ ! -s $T/ans1.keys && ! -e $T/ans1 ]]"
tm send-keys -t work:qpanel Enter; wait_q 'ANSWERING asker' >/dev/null
# A pane opened while answering, sorting above the one answered (in a window before its own):
# a panel that goes on looking (the Rust one) shows it, the asking pane's row a row down; the
# keys typed next still go to the pane answered, never to the one now at its row.
tm new-window -d -b -t work:asker -n above "cat"
tm set-option -p -t work:above @agent abovepane
sleep 2.5 # two refreshes and more: looked at again (bash's panel looks at nothing while it answers)
if [[ $PANEL != "bash $ROOT/scripts/panel.sh" ]]; then
	check "a pane opened while answering shows in PANES, a row above the one answered, still selected" "qscreen | awk '/abovepane/ && !a {a = NR} /▶ asker/ {s = NR} END {exit !(a && s && a < s)}'"
fi
tm send-keys -t work:qpanel Down
check "keys reach the question, and the view follows it" "wait_q '❯ 2. No' 15 && tm capture-pane -p -t work:asker | grep -q '❯ 2. No'"
check "a pane opened above the one answered meanwhile got none of them" "! tm capture-pane -p -t work:above | grep -q '[^[:space:]]' && qhas 'ANSWERING asker'"
tm kill-window -t work:above
tm send-keys -t work:qpanel Enter
check "Enter answers it (Down, Enter: choice 2)" "for _ in \$(seq 1 25); do [[ -s $T/ans1 ]] && break; sleep 0.2; done; [[ \$(cat $T/ans1 2>/dev/null) == picked:2 ]]"
check "answered, the view goes back to the peek" "wait_q 'PEEK · asker' 30 && ! qhas 'ANSWERING' && ! qhas 'QUESTION'"
# A custom answer: the free-text choice, typed text with spaces and an accent, a typo fixed.
tm respawn-pane -k -t work:asker "$T/bin/codex $T/ask.sh $T/ans2"
wait_q 'QUESTION · asker' 30 >/dev/null
tm send-keys -t work:qpanel Enter; wait_q 'ANSWERING asker' >/dev/null
check "off the free-text choice, [Enter] selects and there's no [E]dit" "qhas '❯ 1. Yes' && wait_q '[Enter] select' && ! qhas '[E]dit' && ! qhas '[E]nter'"
# On a dialog with a free-text choice, j and k move, even when they come faster than the view:
# one at a time, as Down and Up, never typed into the box.
tm send-keys -t work:qpanel -l 'jjjj'
check "j moves down, the keys queued or not, and none is typed" "wait_q '❯ 5. Type something.' 15 && ! grep -qxE '[jk]' $T/ans2.keys"
check "on the empty free-text choice, the question offers [Enter] type and [E]dit" "wait_q '[Enter] type  [E]dit  [Esc] or' 15 && ! qhas 'Esc closes' && ! qhas '[E]nter'"
tm send-keys -t work:qpanel -l 'kkj'
check "k and j across the free-text choice move too, none typed" "wait_q '❯ 4. Later' 15 && ! grep -qxE '[jk]' $T/ans2.keys && wait_q '[Enter] select  [Esc]' 15 && ! qhas '[E]dit'"
tm send-keys -t work:qpanel -l 'j'; wait_q '❯ 5. Type something.' 15 >/dev/null
tm send-keys -t work:qpanel -l 'x 3'; sleep 0.6
check "before E, letters, Space and a digit on the free-text choice stay in the panel, which says why" "qhas '[Enter] or [E]dit to type' && qhas '❯ 5. Type something.' && ! grep -qxE \"x|3|[\\\\][ ]\" $T/ans2.keys && qhas 'ANSWERING asker'"
# Enter on the empty free-text choice declines the whole question in Claude Code (the agent is
# told you declined): the panel opens the box to write in instead, even straight after a j its
# view hasn't caught up with.
tm send-keys -t work:qpanel -l 'k'; wait_q '❯ 4. Later' 15 >/dev/null
tm send-keys -t work:qpanel -l 'j'; tm send-keys -t work:qpanel Enter
check "Enter on the empty free-text choice opens the box to write in, and sends no Enter (it would decline)" "wait_q 'Enter done · Alt-Enter new line · Esc closes' 15 && qhas 'ANSWER · asker' && ! grep -qxF \"''\" $T/ans2.keys && [[ ! -e $T/ans2 ]]"
tm send-keys -t work:qpanel -l 'never sent'; sleep 0.3
tm send-keys -t work:qpanel Escape
esc=$(sq $'\e') # as the stand-in logs it
check "Esc closes the box and sends nothing: still answering, the choice still empty" "wait_q 'closed; nothing was sent' 15 && ! qhas 'Esc closes' && qhas 'ANSWERING asker' && qhas '❯ 5. Type something.' && ! grep -qxF -- \"\$esc\" $T/ans2.keys && ! grep -q 'paste:' $T/ans2.keys && [[ ! -e $T/ans2 ]]"
# Enter straight after a Down that lands on the empty free-text choice, before the view has
# caught up: looked at afresh, it opens the box, and no Enter goes (it would decline).
tm send-keys -t work:qpanel -l 'k'; wait_q '❯ 4. Later' 15 >/dev/null
tm send-keys -t work:qpanel Down Enter
check "Enter straight after a Down onto the empty free-text choice opens the box too, and sends no Enter" "wait_q 'Enter done · Alt-Enter new line · Esc closes' 15 && qhas 'ANSWER · asker' && ! grep -qxF \"''\" $T/ans2.keys && [[ ! -e $T/ans2 ]]"
tm send-keys -t work:qpanel Escape
for _ in $(seq 1 30); do qhas 'Esc closes' || break; sleep 0.2; done
tm send-keys -t work:qpanel E
check "E opens the box too, sending nothing, the only box on the screen (at its top, by the frame's corner)" "wait_q 'Esc closes' 15 && qhas 'ANSWER · asker' && ! grep -qxE 'E|e' $T/ans2.keys && [[ \$(qscreen | grep -o '╔' | wc -l) == 2 ]]"
check "the box keeps above the question, which shows whole under it" "qscreen | awk '/ANSWER · asker/ {t = NR} /╚═/ && t && !b {b = NR} /QUESTION · asker/ {q = NR} END {exit !(t && b && q && b < q)}' && qhas '1. Yes' && qhas '❯ 5. Type something.'"
# Lines from Alt-Enter and Ctrl-J; then the cursor goes back up to fix a typo, to the start of
# a line for Delete, to the end of another, and PgUp to the very start.
tm send-keys -t work:qpanel -l 'my custom answr'; tm send-keys -t work:qpanel M-Enter
tm send-keys -t work:qpanel -l 'line two'; tm send-keys -t work:qpanel C-j
tm send-keys -t work:qpanel -l 'thre'
tm send-keys -t work:qpanel Up Up End Left; tm send-keys -t work:qpanel -l 'é'
tm send-keys -t work:qpanel Down Home DC; tm send-keys -t work:qpanel -l 'L'
tm send-keys -t work:qpanel Down End; tm send-keys -t work:qpanel -l 'e'
tm send-keys -t work:qpanel PPage; tm send-keys -t work:qpanel -l '>'
want=$'>my custom answér\nLine two\nthree'
check "the box takes lines, and the cursor moves to edit them, nothing sent yet" "wait_q '║ >my custom answér' 15 && qhas '║ Line two' && qhas '║ three' && ! grep -q 'paste:' $T/ans2.keys"
tm send-keys -t work:qpanel Enter
check "Enter puts it in the free-text choice as one paste, line breaks and all, and doesn't submit it" "wait_q '❯ 5. >my custom answér' 15 && ! qhas 'Esc closes' && qhas 'ANSWERING asker' && grep -qxF -- \"paste:\$(sq \"\$want\")\" $T/ans2.keys && ! grep -qxF \"''\" $T/ans2.keys && [[ ! -e $T/ans2 ]]"
# E again: what the panel put there is in the box to change. On Enter the choice is emptied
# first (Ctrl-U), then the new answer pasted.
tm send-keys -t work:qpanel E
check "E again: the box holds the answer it put there" "wait_q '║ Line two' 15 && qhas '║ >my custom answér'"
tm send-keys -t work:qpanel -l ' more /review @a.md'
check "the answer's box is framed in magenta, the asking colour, its /skill coloured" "wait_q 'more /review' 15 && [[ \$(qcap | cells 'ANSWER · asker' '╔═░') == \$'95 0 0 0\\n5;90 0 0 0' && \$(qcap | cells 'ANSWER · asker' 'ANSWER') == '97 5;90 1 0' && \$(qcap | cells 'more /review' '/review') == '5;208 0 1 0' ]]"
tm send-keys -t work:qpanel Enter
want+=' more /review @a.md'
check "the changed answer replaces it" "wait_q '         three more' 15 && grep -qxF -- \"paste:\$(sq \"\$want\")\" $T/ans2.keys && [[ ! -e $T/ans2 ]]"
tm send-keys -t work:qpanel Enter
check "your own Enter then picks it: the answer arrives exactly, line breaks included" "for _ in \$(seq 1 25); do [[ -s $T/ans2 ]] && break; sleep 0.2; done; [[ \$(cat $T/ans2 2>/dev/null) == \"custom:\$want\" ]]"
check "and nothing the box coloured carries a colour code" "! grep -q \$'\\e' $T/ans2 && ! grep -q '\\[[0-9;]*m' $T/ans2 && grep -q '^paste:' $T/ans2.keys && ! grep '^paste:' $T/ans2.keys | grep -cE '\\\\E|\\[[0-9;]*m' >/dev/null"
# A question whose free-text choice was written in before the panel came to it (in the pane,
# or before it last left the question): its label is the answer, and [E]dit is offered.
wait_q 'PEEK · asker' 30 >/dev/null # done answering the last one
tm respawn-pane -k -t work:asker "$T/bin/codex $T/ask.sh $T/ans9 written"
wait_q 'QUESTION · asker' 30 >/dev/null
tm send-keys -t work:qpanel Enter; wait_q 'ANSWERING asker' >/dev/null
tm send-keys -t work:qpanel -l 'jjjj'
check "written in before, it's still the free-text choice: j moves to it, [Enter] selects it and [E]dit is offered" "wait_q '❯ 5. written before' 15 && wait_q '[Enter] select  [E]dit' 15 && ! qhas '[Enter] type' && ! grep -qxE '[jk]' $T/ans9.keys"
tm send-keys -t work:qpanel -l 'x'
check "a letter on it says [E]dit too" "wait_q '[E]dit your answer' 15 && ! grep -qx x $T/ans9.keys"
tm send-keys -t work:qpanel E
check "and E opens the box with what its row says, to change it" "wait_q 'Esc closes' 15 && qhas 'ANSWER · asker' && qhas '║ written before' && ! grep -qxE 'E|e' $T/ans9.keys"
# Enter on the box puts it back: the row shows it, not "Type something" from the look taken
# while it was emptied, though the row looks just as it did before E.
tm send-keys -t work:qpanel Enter
check "Enter on the box unchanged: the row still shows the answer, not Type something, and [E]dit" "wait_q 'written in; not sent yet' 15 && qhas '❯ 5. written before' && ! qhas 'Type something' && qhas '[Enter] select  [E]dit' && grep -qxF -- \"paste:\$(sq 'written before')\" $T/ans9.keys"
check "and it stays so" "sleep 1 && qhas '❯ 5. written before' && ! qhas 'Type something' && qhas '[Enter] select  [E]dit'"
tm send-keys -t work:qpanel E; wait_q 'Esc closes' 15 >/dev/null
tm send-keys -t work:qpanel -l ' and more'; tm send-keys -t work:qpanel Enter
check "edited: the row shows the new answer, not Type something" "wait_q 'written in; not sent yet' 15 && wait_q '❯ 5. written before and more' 15 && ! qhas 'Type something' && qhas '[Enter] select  [E]dit'"
tm send-keys -t work:qpanel C-]; wait_q 'left the question' >/dev/null
# A question of two tabs: each tab's answer written in the box, then back to the first. E there
# opens the box with the first tab's answer, not the last one written, and not empty.
tm respawn-pane -k -t work:asker "$T/bin/codex $T/ask.sh $T/ans7 tabs"
wait_q 'QUESTION · asker' 30 >/dev/null
wait_q '☐ One' 30 >/dev/null
tm send-keys -t work:qpanel Enter; wait_q 'ANSWERING asker' >/dev/null
tm send-keys -t work:qpanel -l 'jjjj'; wait_q '❯ 5. Type something.' 15 >/dev/null
tm send-keys -t work:qpanel E; wait_q 'Esc closes' 15 >/dev/null
tm send-keys -t work:qpanel -l 'first tab answer'; tm send-keys -t work:qpanel Enter
check "written in on a tab, its row offers [Enter] select and [E]dit" "wait_q '❯ 5. first tab answer' 15 && wait_q '[Enter] select  [E]dit' 15 && ! qhas '[Enter] type'"
tm send-keys -t work:qpanel Right
check "on the next tab's empty free-text choice, [Enter] type again" "wait_q '❯ 5. Type something.' 15 && wait_q '[Enter] type  [E]dit' 15 && ! qhas '[Enter] select'"
tm send-keys -t work:qpanel E; wait_q 'Esc closes' 15 >/dev/null
check "E on the empty one opens an empty box" "qhas 'ANSWER · asker' && ! qhas '║ first tab answer'"
tm send-keys -t work:qpanel -l 'second tab answer'; tm send-keys -t work:qpanel Enter
wait_q '❯ 5. second tab answer' 15 >/dev/null
tm send-keys -t work:qpanel Left
wait_q '❯ 5. first tab answer' 15 >/dev/null
tm send-keys -t work:qpanel E
check "back on the first tab, E opens the box with its own answer, not the last written" "wait_q 'Esc closes' 15 && qhas '║ first tab answer' && ! qhas '║ second tab answer'"
tm send-keys -t work:qpanel -l ' changed'; tm send-keys -t work:qpanel Enter
check "and Enter on the box replaces it with the change" "wait_q '❯ 5. first tab answer changed' 15 && grep -qxF -- \"paste:\$(sq 'first tab answer changed')\" $T/ans7.keys && [[ ! -e $T/ans7 ]]"
tm send-keys -t work:qpanel C-]; wait_q 'left the question' >/dev/null
# A dialog with no free-text choice: letters go to it as they always have.
tm respawn-pane -k -t work:asker "$T/bin/codex $T/ask.sh $T/ans8 nofree"
wait_q 'QUESTION · asker' 30 >/dev/null
tm send-keys -t work:qpanel Enter; wait_q 'ANSWERING asker' >/dev/null
for _ in 1 2 3 4; do tm send-keys -t work:qpanel Down; sleep 0.4; done
wait_q '❯ 5. Not now' 15 >/dev/null
tm send-keys -t work:qpanel -l 'jk'
check "with no free-text choice, letters still go to the question, j and k too" "for _ in \$(seq 1 25); do grep -qx k $T/ans8.keys 2>/dev/null && break; sleep 0.2; done; grep -qx j $T/ans8.keys && grep -qx k $T/ans8.keys && ! qhas '[E]dit' && ! qhas '[Enter] type'"
# A new ssh while a question is answered says nothing: no box takes the keys meant for it,
# then or once the question is left.
tm new-window -d -t work -n qssh "bash -c 'exec -a \"ssh me@asked.example\" sleep 300'"; sleep 3
check "a new ssh while answering opens no box: still answering" "qhas 'ANSWERING asker' && nobox qscreen"
tm send-keys -t work:qpanel Escape
check "the Esc that leaves the question is the question's, and no box comes after it" "wait_q 'left the question' && sleep 2.5 && nobox qscreen && ! qhas 'new ssh'"
tm kill-window -t work:qssh
tm send-keys -t work:qpanel q
tm kill-window -t work:asker
# Answering looks at the agent's screen again right after a key is sent, not 0.3 s later; and a
# digit that starts typed text is sent on its own (in a menu it picks a choice). Seen by the
# tmux that logs what it's asked.
tm new-window -d -t work -n asker2 "$T/bin/codex $T/ask.sh $T/ans4 nofree"
tm set-option -p -t work:asker2 @agent asker2
tm new-window -d -t work -n qshim "env PATH=$T/shim:$PATH REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
sscreen() { tm capture-pane -p -t work:qshim; }
wait_s() { for _ in $(seq 1 ${2:-40}); do sscreen | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
wait_s 'asker2' >/dev/null
for _ in $(seq 1 20); do sscreen | grep -c '▶ asker2' >/dev/null && break; tm send-keys -t work:qshim Down; sleep 0.3; done
wait_s 'QUESTION · asker2' >/dev/null
tm send-keys -t work:qshim Enter; wait_s 'ANSWERING asker2' >/dev/null
for _ in 1 2 3 4; do tm send-keys -t work:qshim Down; sleep 0.4; done
wait_s '❯ 5. Not now' 15 >/dev/null; sleep 0.5
caps() { grep -c "capture-pane -p -t $(tm display -p -t work:asker2 '#{pane_id}')\$" "$T/shim.log"; }
c0=$(caps)
tm send-keys -t work:qshim -l 'x'; sleep 0.45
c1=$(caps)
check "after a key, the agent's screen is looked at every few dozen ms ($((c1 - c0)) looks in 0.45 s)" "(( c1 - c0 >= 6 ))"
check "and the typed key shows" "wait_s '❯ 5. x' 10"
tm send-keys -t work:qshim -l '2xyz'; sleep 0.5
sends() { grep -c -- "send-keys -t $(tm display -p -t work:asker2 '#{pane_id}') -l -- $1\$" "$T/shim.log"; }
check "a digit typed with text after it is sent on its own" "(( \$(sends 2) == 1 && \$(sends xyz) == 1 ))"
tm send-keys -t work:qshim Enter
check "and the answer arrives whole" "for _ in \$(seq 1 25); do [[ -s $T/ans4 ]] && break; sleep 0.2; done; [[ \$(cat $T/ans4 2>/dev/null) == 'custom:x2xyz' ]]"
# The pane answered goes away (its window closed): the looks find no question, twice running,
# and answering ends as if answered (plan Q7), the panel going on.
for _ in $(seq 1 25); do sscreen | grep -c ANSWERING >/dev/null || break; sleep 0.2; done
tm new-window -d -t work -n asker3 "$T/bin/codex $T/ask.sh $T/ans5 nofree"
tm set-option -p -t work:asker3 @agent asker3
wait_s 'asker3' >/dev/null # in PANES first: moves only redraw, they don't look again
for _ in $(seq 1 20); do sscreen | grep -c '▶ asker3' >/dev/null && break; tm send-keys -t work:qshim Down; sleep 0.3; done
wait_s 'QUESTION · asker3' >/dev/null
tm send-keys -t work:qshim Enter; wait_s 'ANSWERING asker3' >/dev/null
tm kill-window -t work:asker3
check "the pane answered gone, answering ends as answered, and the panel goes on" "wait_s 'asker3 has its answer' 15 && ! sscreen | grep -c ANSWERING >/dev/null && tm list-windows -t work -F '#W' | grep -qx qshim"
tm send-keys -t work:qshim q
tm kill-window -t work:asker2
# M writes a message of several lines in its box, and agent-say carries it whole. The agent
# shows an empty prompt, so agent-say doesn't wait for someone to finish typing there.
tm new-window -d -t work -n mrecv "$T/bin/claude -c 'printf \"❯ \"; sleep 300; :'"
tm set-option -p -t work:mrecv @agent mrecv
tm new-window -d -t work -n mpanel "env REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
mscreen() { tm capture-pane -p -t work:mpanel; }
for _ in $(seq 1 30); do mscreen | grep -c '▶ mrecv' >/dev/null && break; tm send-keys -t work:mpanel Down; sleep 0.3; done
tm send-keys -t work:mpanel m; sleep 0.5
tm send-keys -t work:mpanel -l 'a note in'; tm send-keys -t work:mpanel C-j
tm send-keys -t work:mpanel -l 'two lines'; tm send-keys -t work:mpanel C-j
# Words the box colours as they're written, and only on the screen: a /skill, an @path, `code`
# and a URL, the `code` running on from one row onto the next.
tok='run /review on @src/a.md, then `make test` per https://example.com/docs. or /usr/bin'
tm send-keys -t work:mpanel -l "$tok \`one two three four five six seven eight nine ten eleven twelve\` x"; sleep 0.8
mcap() { tm capture-pane -e -p -t work:mpanel; }
check "the box's frame stands out: its border bright, its title on a fixed band, a shade down its right side and under it" "wait_ok 'mscreen | grep -c \"eleven twelve\" >/dev/null' && [[ \$(mcap | cells 'MESSAGE TO' '╔═░') == \$'96 0 0 0\\n5;25 0 0 0' && \$(mcap | cells 'MESSAGE TO' 'MESSAGE TO') == '97 5;25 1 0' && \$(mcap | cells 'MESSAGE TO' '░▒▓ MESSAGE') == \$'5;25 0 0 0\\n97 5;25 1 0' && \$(mcap | cells 'Enter sends' '║▓') == \$'96 0 0 0\\n90 0 0 0' ]] && mscreen | grep -c '╚═*╝▓' >/dev/null && mscreen | grep -c '░▒▓▓▓▓▓▓' >/dev/null"
check "the text rows have no background of their own, as the panel's text hasn't" "mcap | cells --box 'MESSAGE TO' | grep -c . >/dev/null && ! mcap | cells --box 'MESSAGE TO' | grep -cv '^[^ ]* 0 ' >/dev/null"
check "a /skill is bold orange, the text by it plain" "[[ \$(mcap | cells '/review' '/review') == '5;208 0 1 0' && \$(mcap | cells '/review' 'run ') == '0 0 0 0' && \$(mcap | cells '/review' ' on ') == '0 0 0 0' ]]"
check "a path that isn't a /skill isn't coloured" "[[ \$(mcap | cells '/usr/bin' '/usr/bin') == '0 0 0 0' ]]"
check "an @path is cyan" "[[ \$(mcap | cells '@src/a.md' '@src/a.md') == '96 0 0 0' && \$(mcap | cells '@src/a.md' ', then') == '0 0 0 0' ]]"
check "\`code\` is green, on both rows when it wraps" "[[ \$(mcap | cells '\`make test\`' '\`make test\`') == '92 0 0 0' && \$(mcap | cells '\`one' '\`one') == '92 0 0 0' && \$(mcap | cells 'twelve\` x' 'twelve\`') == '92 0 0 0' && \$(mcap | cells 'twelve\` x' ' x') == '0 0 0 0' ]] && ! mscreen | grep -c 'one.*twelve' >/dev/null"
check "a URL is magenta and underlined, without the full stop after it" "[[ \$(mcap | cells 'https://' 'https://example.com/docs') == '95 0 0 1' && \$(mcap | cells 'https://' 'docs. ') == \$'95 0 0 1\\n0 0 0 0' ]]"
tm send-keys -t work:mpanel Enter
check "M sends a message of several lines, whole" "for _ in \$(seq 1 30); do grep -q '^two lines\$' $AGENT_SAY_MAILBOX 2>/dev/null && break; sleep 0.2; done; grep -A2 -- '^## \\[panel -> ' $AGENT_SAY_MAILBOX | grep -cx 'a note in' >/dev/null && grep -A2 -- '^## \\[panel -> ' $AGENT_SAY_MAILBOX | grep -cx 'two lines' >/dev/null"
check "the coloured words go as typed: no colour codes in the message" "grep -qF -- \"\$tok \\\`one two\" $AGENT_SAY_MAILBOX && grep -qF -- 'eleven twelve\` x' $AGENT_SAY_MAILBOX && ! grep -q \$'\\e' $AGENT_SAY_MAILBOX && ! grep -q '\\[[0-9;]*m' $AGENT_SAY_MAILBOX"
tm send-keys -t work:mpanel q
tm kill-window -t work:mrecv

# A multi-select question, as Claude Code 2.1 draws one (captured): Apple ticked, the cursor
# on Submit, which has no number and sits apart from its ❯.
printf '%s\n' '←  ☒ Fruit  ✔ Submit  →' '' 'Which fruits?' '' '  1. [✔] Apple' '         A sweet fruit' \
	'  2. [ ] Banana' '         A soft fruit' '  3. [ ] Type something' '❯    Submit' "$(printf '─%.0s' {1..50})" \
	'  4. Chat about this' '' 'Enter to select · ↑/↓ to navigate · Esc to cancel' >"$T/msq.txt"
msq() { bash -c 'e=$'"'"'\e'"'"' B=B BYEL=Y GRY=g DIM=d MAG=m BWHT=W BCYN=C BGRN=G
	eval "$(grep -E "^(Q_RE|W_RE)=" "$1")"
	source <(sed -n "/^lines_state() {/,/^}/p;/^question_parts() {/,/^}/p" "$1")
	mapfile -t SL <"$2"; lines_state SL; echo "$LSTATE"; L=("${SL[@]}"); question_parts
	for i in "${!L[@]}"; do printf "%s|%s\n" "${QSTYLE[i]}" "${L[i]}"; done' _ "$ROOT/scripts/panel.sh" "$T/msq.txt"; }
check "a multi-select with its cursor on Submit is still asking (Enter there answers it)" "[[ \$(msq | head -1) == asking ]]"
check "a ticked choice stands out from the unticked ones" "msq | grep -cxF 'BG|  1. [✔] Apple' >/dev/null && msq | grep -cxF 'W|  2. [ ] Banana' >/dev/null"
sed -i 's/^❯    Submit$/     Next/' "$T/msq.txt"
check "a multi-select's Next, not under the cursor, is white like the choices, not grey" "msq | grep -cxF 'W|     Next' >/dev/null"
sed -i 's/^     Next$/❯    Submit/' "$T/msq.txt"
# Its free-text choice, unticked ("[ ]"), is found, and the cursor on Submit isn't on it.
qfree() { bash -c 'source <(sed -n "/^question_free() {/,/^}/p" "$1"); QFREE=0 QFREEN=""
	mapfile -t QL <"$2"; question_free; echo "$QFREE $QFREEN $QON"' _ "$ROOT/scripts/panel.sh" "$T/msq.txt"; }
check "a multi-select's free-text choice is found, the cursor on Submit off it" "[[ \$(qfree) == '1 3 0' ]]"
sed -i 's/^  3\. \[ \] Type something$/❯ 3. [ ] Type something/; s/^❯    Submit$/     Submit/' "$T/msq.txt"
check "and with the cursor on it, it's on it" "[[ \$(qfree) == '1 3 1' ]]"
# A question of several tabs, this one a multi-select (captured): its free-text choice is 5,
# the multi-select's Submit under it and "Chat about this" after the rule.
printf '%s\n' '←  ☒ Scope  ☒ Cleanup   Submit  →' '' 'Beyond the agent list, what should the README cleanup cover?' '' \
	'  1. [ ] Agent list only' '     Just fix the supported-agents wording (line 6) and leave the rest as is.' \
	'  2. [ ] Tighten the prose' '     Trim and smooth the existing sections; voice pass through qa-work before it ships.' \
	'  3. [ ] Fix stale steps' '     Check each key and step (N, G, M, B, U, P, ?) against the current panel and correct anything that has drifted.' \
	'  4. [ ] Drop the ad sections' '     Remove or shrink the Claude Workforce and playwright-mcp sections at the end.' \
	'❯ 5. [ ] Type something' '     Submit' "$(printf '─%.0s' {1..46})" '  6. Chat about this' '' \
	'Enter to select · Tab/Arrow keys to navigate · ctrl+g to edit in Nvim · Esc to cancel' >"$T/msq.txt"
check "a tab of several, a multi-select, with the cursor on Type something: on it" "[[ \$(qfree) == '1 5 1' ]]"
# Written in already, its label is the answer: the panel, just come to the question, has never
# seen "Type something" there, and still offers [E]dit on it.
sed -i 's/^❯ 5\. \[ \] Type something$/❯ 5. [ ] But add codex-workforce install button to help menu under tame your AI/' "$T/msq.txt"
cp "$T/msq.txt" "$T/qtab1.txt"
check "written in, it's still the free-text choice, found by the Chat about this under it" "[[ \$(qfree) == '1 5 1' && \$(msq | head -1) == asking ]]"
sed -i 's/^❯ 5\. /  5. /; s/^     Submit$/❯    Submit/' "$T/msq.txt"
check "and with the cursor on Submit, off it" "[[ \$(qfree) == '1 5 0' ]]"
# From tab to tab (Left and Right while answering): each tab's own free-text choice, written in
# or not, and none on the review after Submit, though its Cancel has the last tab's number.
printf '%s\n' '←  ☒ Scope  ☒ Cleanup   Submit  →' '' 'What scope?' '' '  1. README only' '❯ 2. the help menu too' \
	"$(printf '─%.0s' {1..46})" '  3. Chat about this' '' 'Enter to select · Tab/Arrow keys to navigate · Esc to cancel' >"$T/qtab2.txt"
printf '%s\n' '←  ☒ Scope  ☒ Cleanup  ✔ Submit  →' '' 'Review your answers' '' ' ● What scope?' '   → the help menu too' '' \
	'  1. Submit answers' '❯ 2. Cancel' '' >"$T/qtab3.txt"
qfrees() { bash -c 'source <(sed -n "/^question_free() {/,/^}/p" "$1"); shift; QFREE=0 QFREEN=""
	for f; do mapfile -t QL <"$f"; question_free; printf "%s " "$QFREE/$QFREEN/$QON"; done' _ "$ROOT/scripts/panel.sh" "$@"; }
check "from tab to tab, each tab's own free-text choice, and none on the review" "[[ \$(qfrees $T/qtab1.txt $T/qtab2.txt $T/qtab3.txt $T/qtab1.txt) == '1/5/1 1/2/1 1//0 1/5/1 ' ]]"
# Back on a tab whose written-in answer was picked (captured): Claude Code puts a ✔ after it,
# which isn't part of the answer the box opens with.
printf '%s\n' '←  ☒ Fruit  ☐ Color  ✔ Submit  →' '' 'Pick a fruit' '' '❯ 1. Apple' '     Apple' '  2. Pear' '     Pear' \
	'  3. alpha ✔' "$(printf '─%.0s' {1..46})" '  4. Chat about this' '' 'Enter to select · Tab/Arrow keys to navigate · Esc to cancel' >"$T/qtab4.txt"
qftxt() { bash -c 'source <(sed -n "/^question_free() {/,/^}/p" "$1"); QFREE=0 QFREEN=""
	mapfile -t QL <"$2"; question_free; echo "$QFREEN $QON $QEMPTY|$QFTXT|"' _ "$ROOT/scripts/panel.sh" "$1"; }
check "a picked answer's ✔ is left off what its row says" "[[ \$(qftxt $T/qtab4.txt) == '3 0 0|alpha|' ]]"
# Claude Code 2.1.340's questions (field bug, 2026-12-10): no "Chat about this" under them any
# more, and the empty free-text choice says "Type something else". Its answer, written in, is
# the last numbered choice in the box an "Ask" header opens. A captured screen, as it came
# in its peek file, the cursor on the answer he had written:
cat >"$T/qfield.txt" <<'FIELD'

● The coupon fix is in place and its tests pass, though it's still uncommitted: each new test fails on the original code and passes with the fix, and the full box-office
  suite is at 29 passed with 0 failed. The 2.26 early failure came from a test-ordering fault (now fixed), not leftover data. · summary

─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
  Ask  Commit   Fixtures   Submit

  │ The coupon All Categories fix is tested: box-office suite 29/29, pricing suite 61 passed (2 failures explained), and the new tests fail on the old code and pass
  │ with the fix. Should I commit it on branch fix/coupon-every-x-all-categories? That's 9 files of code and tests, leaving out the two rebuilt legacy/scripts/build
  │ min.js files, and with no push.
    1. Commit, don't push (Recommended)
       One commit on the fix branch. Push and deploy stay with you.
    2. Commit and push
       Commit, then push the branch to origin.
    3. Leave uncommitted
       Keep the changes in the working tree for you to review first.
  ❯ 4. If this works, we need to merge this commit to main and

  ↑/↓ to navigate · enter to submit · ctrl+g to edit in Nvim · esc to cancel
FIELD
check "Claude Code 2.1.340, tabs, written in: the free-text choice, the cursor on it" "[[ \$(qftxt $T/qfield.txt) == '4 1 0|If this works, we need to merge this commit to main and|' && \$(cp $T/qfield.txt $T/msq.txt; msq | head -1) == asking ]]"
sed -i 's/^  ❯ 4\. /    4. /; s/^    1\. Commit, don/  ❯ 1. Commit, don/' "$T/qfield.txt"
check "and with the cursor off it, still the free-text choice, off it" "[[ \$(qftxt $T/qfield.txt) == '4 0 0|If this works, we need to merge this commit to main and|' ]]"
# One question (captured): the empty choice, the cursor off it and on it; then written in.
q1() { printf '%s\n' "──────────────────────────────────────────────────────────────────────" '  Ask · Fruit' '' '  Pick a fruit?' "  ${1:-  }1. Apple" '       A sweet fruit' \
	"  ${2:-  }2. Pear" '       A soft fruit' "  ${3:-  }3. ${4:-Type something else}" '' "  ${5:-↑/↓ to navigate · Enter to select · Esc to cancel}" '' >"$T/q1.txt"; }
q1 '❯ '
check "one question, its empty choice 'Type something else', the cursor off it" "[[ \$(qftxt $T/q1.txt) == '3 0 1|Type something else|' ]]"
q1 '' '' '❯ ' '' '↑/↓ to navigate · Enter to submit · ctrl+g to edit in Nvim · Esc to cancel'
check "and on it: empty, so Enter there types" "[[ \$(qftxt $T/q1.txt) == '3 1 1|Type something else|' ]]"
q1 '' '' '❯ ' 'I do' '↑/↓ to navigate · Enter to submit · ctrl+g to edit in Nvim · Esc to cancel'
check "written in, the cursor on it" "[[ \$(qftxt $T/q1.txt) == '3 1 0|I do|' ]]"
q1 '' '❯ ' '' 'I do'
check "written in, the cursor off it" "[[ \$(qftxt $T/q1.txt) == '3 0 0|I do|' ]]"
# A long label and a long answer wrap onto a line like a description's (captured, 70 columns).
printf '%s\n' "──────────────────────────────────────────────────────────────────────" '  Ask · Pick' '' '  Pick one?' '    1. A very long option label that will surely wrap past the edge' \
	'       of this narrow seventy column window' '  ❯ 2. Pear' '    3. this is a long written answer that should run past the edge' \
	'       of the window for sure' '' '  ↑/↓ to navigate · Enter to select · Esc to cancel' >"$T/q1.txt"
check "wrapped, it's still the last choice" "[[ \$(qftxt $T/q1.txt) == '3 0 0|this is a long written answer that should run past the edge|' ]]"
# Two questions, the first a multi-select (captured): empty with the cursor on it, then
# written in (ticked) with the cursor on Next.
printf '%s\n' "──────────────────────────────────────────────────────────────────────" '  Ask  Fruit   Color   Submit' '' '  Which fruits?' '    1. [ ] Apple' '           A sweet fruit' \
	'    2. [ ] Pear' '           A soft fruit' '  ❯ 3. [ ] Type something else' '       Next' '' \
	'  ↑/↓ to navigate · Enter to confirm · ctrl+g to edit in Nvim · Esc to cancel' >"$T/q2.txt"
check "tabs, a multi-select, its empty choice with the cursor on it" "[[ \$(qftxt $T/q2.txt) == '3 1 1|Type something else|' ]]"
sed -i 's/^  ❯ 3\. \[ \] Type something else$/    3. [✔] kiwi/; s/^       Next$/  ❯    Next/; s/^  Ask  Fruit /  Ask  Fruit ✔ /' "$T/q2.txt"
check "written in, ticked, the cursor on Next: off it" "[[ \$(qftxt $T/q2.txt) == '3 0 0|kiwi|' ]]"
# Its review (captured), and a permission prompt (captured, its No typed into): neither has one.
printf '%s\n' "──────────────────────────────────────────────────────────────────────" '  Ask  Fruit ✔   Color   Submit' '' '  Fruit:  kiwigreen' '  Color:  Not answered' '' \
	'  ❯ 1. Submit answers' '    2. Cancel' '' '  ↑/↓ to navigate · ←/→ to switch · Enter to select · Esc to cancel' >"$T/q2.txt"
check "the review after Submit has no free-text choice, and is asking" "[[ \$(qftxt $T/q2.txt) == ' 0 0||' && \$(cp $T/q2.txt $T/msq.txt; msq | head -1) == asking ]]"
printf '%s\n' "──────────────────────────────────────────────────────────────────────" ' Bash command' '' ' touch probe-file' '' ' Do you want to proceed?' '   1. Yes' \
	'   2. Yes, and always allow access to work/ from this project' '   3. Yes, and switch to auto mode · auto mode handles these prompts for you' \
	' ❯ 4. No, nope' '' ' ctrl+x r to report unwanted prompt · Esc to cancel' >"$T/q2.txt"
check "a permission prompt has none" "[[ \$(qftxt $T/q2.txt) == ' 0 0||' ]]"
printf '%s\n' 'chat' "$(printf '─%.0s' {1..50})" '❯ do you want to see it' "$(printf '─%.0s' {1..50})" >"$T/msq.txt"
check "the agent's own prompt, typed into, is still not a question" "[[ \$(msq | head -1) == waiting ]]"
# The step after Submit (captured): no footer, only its own question.
printf '%s\n' '←  ☒ Fruit  ✔ Submit  →' '' 'Review your answers' '' ' ● Which fruits?' '   → Banana' '' \
	'Ready to submit your answers?' '' '❯ 1. Submit answers' '  2. Cancel' '' '' >"$T/msq.txt"
check "the review after Submit is still asking (Enter there sends the answers)" "[[ \$(msq | head -1) == asking ]]"
# Newer ones drop "Ready to submit your answers?", and a long review pushes its heading up.
{ printf '%s\n' '←  ☒ Fruit  ✔ Submit  →' '' 'Review your answers' ''
	for q in 1 2 3 4 5 6; do printf '%s\n' " │ ● Question $q?" '   → Its answer'; done
	printf '%s\n' '' '❯ 1. Submit answers' '  2. Cancel' '' ''; } >"$T/msq.txt"
check "and so is a newer one's review, with no 'Ready to submit' line" "[[ \$(msq | head -1) == asking ]]"
# A Codex choice (captured from Codex 0.171): its footer is key hints, its cursor a › on a
# numbered choice, not its prompt.
printf '%s\n' '• Finished waiting' '' '  Approaching rate limits' '  Switch to gpt-6-luna for lower credit usage?' '' '' \
	'› 1. Switch to gpt-6-luna                   Fast and affordable model for easier tasks.' '  2. Keep current model' \
	'  3. Keep current model (never show again)  Hide future rate limit reminders about switching models' '' \
	'  enter select · esc back' >"$T/msq.txt"
check "a Codex choice, its footer key hints, is asking" "[[ \$(msq | head -1) == asking ]]"
sed -i 's/enter select · esc back/enter confirm · esc cancel/' "$T/msq.txt"
check "and so is one that confirms" "[[ \$(msq | head -1) == asking ]]"
printf '%s\n' '∷ Usage limit reached · set to continue automatically at 8:30pm' '──────────────────────────────────────' '❯ ' '──────────────────────────────────────' \
	'  ⚠ Usage limit reached · limit resets 8:30pm' \
	'    Continuing automatically at 8:30pm · esc to cancel · /usage-credits to continue now' \
	'  ⏵⏵ auto mode on · 1 shell · ↓ to manage' '' '  ● main' '  ◯ helper  waiting on 1 shell · First task · since 5:35 PM' >"$T/msq.txt"
check "a Claude Code waiting out a usage limit (Continuing automatically at … · esc to cancel) is not asking" "[[ \$(msq | head -1) == waiting ]]"
printf '%s\n' '• Done.' '' '› Write tests for @filename' '' '  ? for shortcuts' >"$T/msq.txt"
check "Codex at its own prompt is not asking" "[[ \$(msq | head -1) == waiting ]]"
# Coloured as Claude Code's are (captured): the history above the two blank lines grey, the
# question bold yellow, the › choice on the band, the others white, the key hints grey.
printf '%s\n' '• Finished waiting' '  └ No agents completed yet' '' '■ You have hit your usage limit.' '' '' \
	'  Approaching rate limits' '  Switch to gpt-6-luna for lower credit usage?' '' '' \
	'› 1. Switch to gpt-6-luna                   Fast and affordable model for easier tasks.' '  2. Keep current model' \
	'  3. Keep current model (never show again)  Hide future rate limit reminders about switching models' '' \
	'  enter select · esc back' >"$T/msq.txt"
check "a Codex question's history is grey, its question bold yellow" "msq | grep -cxF 'gd|■ You have hit your usage limit.' >/dev/null && msq | grep -cxF 'BY|  Approaching rate limits' >/dev/null && msq | grep -cxF 'BY|  Switch to gpt-6-luna for lower credit usage?' >/dev/null"
check "its › choice bright on the band, the others white, its key hints grey" "msq | grep -c '^BW|› 1\. Switch' >/dev/null && msq | grep -cxF 'W|  2. Keep current model' >/dev/null && msq | grep -cxF 'g|  enter select · esc back' >/dev/null"

echo "ssh links"
# Which host an ssh command line connects to, as agent-say link takes it.
dest() { bash -c 'source <(sed -n "/^ssh_dest() {/,/^}/p" "$1"); ssh_dest "$2"; printf %s "$SSHD"' _ "$ROOT/scripts/panel.sh" "$1"; }
check "ssh host" "[[ \$(dest 'ssh devbox') == devbox ]]"
check "ssh with options, a user and a command" "[[ \$(dest 'ssh -i /k -p 22 me@h.example ls -la') == h.example ]]"
check "ssh:// with a port" "[[ \$(dest 'ssh ssh://me@h2.example:2222') == h2.example ]]"
check "a jump host is skipped for the destination" "[[ \$(dest '/usr/bin/ssh -J jump h3 uptime') == h3 ]]"
check "not ssh, or a host that can't be one" "[[ -z \$(dest 'sshd -D') && -z \$(dest 'ssh \"bad;host\"') ]]"

# ssh outside tmux (another terminal) is found too; ssh that other tools start for themselves isn't.
bash -c 'exec -a "ssh me@outside.example" sleep 60' & o1=$!
bash -c 'exec -a "ssh -o BatchMode=yes linkpoll.example agent-say _sync x" sleep 60' & o2=$!
bash -c 'exec -a "ssh -o SendEnv=GIT_PROTOCOL git@gitfetch.example git-upload-pack x" sleep 60' & o3=$!
bash -c 'exec -a "ssh -x -oForwardAgent=no -s sftpcopy.example sftp" sleep 60' & o4=$!
sleep 0.5
out=$(tm run-shell "REVIVE_PANEL_OUTSIDE_SSH=1 REVIVE_PANEL_PEEK=0 COLUMNS=140 LINES=45 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "an ssh session outside tmux is offered for linking" "grep -q 'outside.example · ssh in' <<<\"\$out\""
check "agent-say's own, git's and sftp's ssh aren't" "! grep -qE 'linkpoll.example|gitfetch.example|sftpcopy.example' <<<\"\$out\""
kill $o1 $o2 $o3 $o4 2>/dev/null; wait $o1 $o2 $o3 $o4 2>/dev/null
# Someone else's process saying "ssh evil.example" (even with a parent named kitty) is not
# yours to link. A ps that adds one of theirs and one of yours, as if they were running.
mkdir -p "$T/fakeps"
{
	printf '#!/bin/bash\n%q "$@"; st=$?\n' "$(command -v ps)"
	printf '[[ $* == *uid=* ]] && printf "%%s\\n" " 999990 1 %s 0 0.0 S kitty" " 999991 999990 %s 0 0.0 S ssh evil.example" " 999992 1 %s 0 0.0 S ssh mine.example"\n' $((UID + 4242)) $((UID + 4242)) "$UID"
	printf 'exit $st\n'
} >"$T/fakeps/ps"
chmod +x "$T/fakeps/ps"
out=$(tm run-shell "REVIVE_PANEL_PROCS=ps PATH=$T/fakeps:\$PATH REVIVE_PANEL_OUTSIDE_SSH=1 REVIVE_PANEL_PEEK=0 COLUMNS=140 LINES=45 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "only your own ssh outside tmux is offered, not another user's" "grep -c 'mine.example · ssh in' <<<\"\$out\" >/dev/null && ! grep -c 'evil.example' <<<\"\$out\" >/dev/null"

tm new-window -d -t work -n sshpanel "env REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX AGENT_SAY_SSH=false REVIVE_PANEL_REFRESH=1 $PANEL"
sshscreen() { tm capture-pane -p -t work:sshpanel; }
wait_ssh() { for _ in $(seq 1 ${2:-40}); do sshscreen | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
wait_ssh 'C O N T R O L'
# A pane connecting somewhere: a process whose command line is an ssh one.
tm new-window -d -t work -n remote "bash -c 'exec -a \"ssh -p 2222 me@devbox.example\" sleep 300'"
# A new one is only shown in LINKS, with B to bridge it: no box, nothing on the key bar.
check "a new ssh connection opens no box and flashes nothing, and LINKS offers B for it" "wait_ssh 'devbox.example · ssh in' && sleep 2.5 && nobox sshscreen && ! sshscreen | grep -cF 'new ssh' >/dev/null && sshscreen | grep -c 'devbox.example · ssh in .*\\[B\\]ridge?' >/dev/null"
# Outside tmux too, to a panel that looks there.
tm new-window -d -t work -n awaypanel "env REVIVE_PANEL_OUTSIDE_SSH=1 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX AGENT_SAY_SSH=false REVIVE_PANEL_REFRESH=1 bash $ROOT/scripts/panel.sh"
aws() { tm capture-pane -p -t work:awaypanel; }
for _ in $(seq 1 40); do aws | grep -cF 'C O N T R O L' >/dev/null && break; sleep 0.2; done
bash -c 'exec -a "ssh me@away.example" sleep 60' & o1=$!
check "nor does a new one outside tmux, and LINKS offers B for it too" "for _ in \$(seq 1 40); do aws | grep -cF 'away.example · ssh in' >/dev/null && break; sleep 0.2; done; sleep 2.5 && nobox aws && ! aws | grep -cF 'new ssh' >/dev/null && aws | grep -c 'away.example · ssh in .*\\[B\\]ridge?' >/dev/null"
kill $o1 2>/dev/null; wait $o1 2>/dev/null
tm send-keys -t work:awaypanel q; tm kill-window -t work:awaypanel 2>/dev/null
check "and offered for linking" "wait_ssh 'devbox.example · ssh in'"
tm send-keys -t work:sshpanel r; sleep 0.7
check "r does nothing: no popup" "! sshscreen | grep -c 'ATTACH SERVERS' >/dev/null && wait_ssh 'C O N T R O L'"
tm send-keys -t work:sshpanel B; sleep 0.7
check "B opens a popup listing the ssh hosts" "wait_ssh 'ATTACH SERVERS' && sshscreen | grep -c 'devbox.example  · ssh in' >/dev/null && sshscreen | grep -c 'other host' >/dev/null"
check "the popup says how to close it" "sshscreen | grep -c 'Esc closes' >/dev/null"
check "with nothing linked, it offers no unlinking" "! sshscreen | grep -c 'U unlinks' >/dev/null"
tm send-keys -t work:sshpanel u; sleep 0.5
check "and U there does nothing" "sshscreen | grep -c 'ATTACH SERVERS' >/dev/null && ! sshscreen | grep -c 'unlinking' >/dev/null"
# Every row of the popup has its right edge in the same column as the top-right corner.
popup_square() {
	sshscreen | awk '
		index($0, "ATTACH SERVERS") && !l { l = index($0, "╔"); r = index($0, "╗"); top = NR; next }
		l && NR > top && !done {
			c = substr($0, r, 1)
			if (c != "║" && c != "╝") bad = 1
			if (c == "╝") done = 1
		}
		END { exit !(l && r > l && done && !bad) }'
}
check "the popup's edges line up on every row" "popup_square"
tm send-keys -t work:sshpanel Escape
check "Esc closes the popup, and no box says it was cancelled" "for _ in \$(seq 1 20); do sshscreen | grep -c 'ATTACH SERVERS' >/dev/null || break; sleep 0.2; done; ! sshscreen | grep -c 'ATTACH SERVERS' >/dev/null && nobox sshscreen && ! sshscreen | grep -cF 'link cancelled' >/dev/null"
# Linking a host ssh has no key for asks you to confirm one first, as ssh would, Yes first; No
# (the second choice) links nothing.
ssh-keygen -q -t ed25519 -N '' -C '' -f "$T/hostkey"
: >"$T/known_hosts"
fp=$(ssh-keygen -lf "$T/hostkey.pub" | awk '{print $2}')
tm send-keys -t work:sshpanel B; sleep 0.7; tm send-keys -t work:sshpanel Enter
check "picking a host ssh has no key for asks yes or no, and says none was found" "wait_ssh 'LINK devbox.example?' && wait_ssh 'no key found (not in known_hosts' && wait_ssh \"No, don't link\" && sshscreen | grep -c '▶ 1 *Yes, link devbox.example' >/dev/null && sshscreen | grep -c \"2 *No, don't link devbox.example\" >/dev/null"
tm send-keys -t work:sshpanel 2
check "No links nothing, and opens no box" "for _ in \$(seq 1 20); do sshscreen | grep -c 'LINK devbox.example?' >/dev/null || break; sleep 0.2; done; ! sshscreen | grep -c 'LINK devbox.example?' >/dev/null && nobox sshscreen && [[ ! -e $(dirname "$AGENT_SAY_MAILBOX")/links/devbox.example ]]"
# A host ssh already trusts (its key in known_hosts): only yes or no, Yes first, its key shown.
printf 'devbox.example %s\n' "$(cut -d' ' -f1,2 "$T/hostkey.pub")" >"$T/known_hosts"
tm send-keys -t work:sshpanel B; sleep 0.7; tm send-keys -t work:sshpanel Enter
check "a host ssh already trusts: one yes or no, with the key from your known_hosts, no list of keys" "wait_ssh 'LINK devbox.example?' && wait_ssh 'key from your known_hosts: $fp (ED25519)' && sshscreen | grep -c '1 *Yes, link devbox.example' >/dev/null && ! sshscreen | grep -c 'its key is' >/dev/null"
tm send-keys -t work:sshpanel Enter
check "Enter links it, and a link that wasn't made says why on the bar, not in a box" "wait_ssh \"couldn't run agent-say on devbox.example\" && sshscreen | tail -3 | grep -cF \"couldn't run agent-say on devbox.example\" >/dev/null && nobox sshscreen"
# Pretend the link is up, then take it down with U.
st=$(dirname "$AGENT_SAY_MAILBOX"); mkdir -p "$st/links/devbox.example"; touch "$st/links/devbox.example/on"
# What the link lets that computer do shows beside it.
touch "$st/links/devbox.example/read-only"; printf 'me\nyou\n' >"$st/links/devbox.example/allow"
check "LINKS marks a read-only link and its allowlist" "wait_ssh 'devbox.example · read-only · only me,you'"
check "a linked host is no longer offered" "for _ in \$(seq 1 20); do sshscreen | grep -c 'devbox.example · ssh in' >/dev/null || break; sleep 0.2; done; ! sshscreen | grep -c 'devbox.example · ssh in' >/dev/null"
# Unlinking is in B's popup: U on a link's line there.
# hl_line TEXT: the popup's line showing that highlighted, by moving down to it.
hl_line() { local n i; n=$(sshscreen | grep -o "[1-9] *$1" | head -c 1); for ((i = 1; i < n; i++)); do tm send-keys -t work:sshpanel Down; sleep 0.1; done; }
tm send-keys -t work:sshpanel B; sleep 0.7
check "B lists the link, and says U unlinks it" "wait_ssh 'ATTACH SERVERS' && wait_ssh 'devbox.example  · linked · link again' && wait_ssh 'U unlinks'"
check "with one link, no line unlinks them all" "! sshscreen | grep -cF 'Unlink all' >/dev/null"
hl_line 'other host'; tm send-keys -t work:sshpanel u; sleep 0.5
check "U on a line that isn't a link does nothing" "sshscreen | grep -c 'ATTACH SERVERS' >/dev/null && [[ -e $st/links/devbox.example/on ]]"
tm send-keys -t work:sshpanel Up; sleep 0.2; tm send-keys -t work:sshpanel u
check "U on the link's line unlinks it, gone from LINKS, with no box" "for _ in \$(seq 1 50); do [[ -e $st/links/devbox.example ]] || break; sleep 0.2; done; [[ ! -e $st/links/devbox.example ]] && ! sshscreen | grep -c 'ATTACH SERVERS' >/dev/null && nobox sshscreen && for _ in \$(seq 1 20); do sshscreen | grep -cF 'devbox.example · read-only' >/dev/null || break; sleep 0.2; done; ! sshscreen | grep -cF 'devbox.example · read-only' >/dev/null"
# A link that fails (here: stopped on another key than the one linked). L offers to link it again:
# it unlinks, then links with the key ssh uses now, after one yes or no. Or unlinks it.
sk=$st/links/devbox.example
ssh-keygen -q -t ed25519 -N '' -C '' -f "$T/oldkey"
broken() { mkdir -p "$sk"; touch "$sk/on"; echo "$(ssh-keygen -lf "$T/oldkey.pub" | awk '{print $2}') (ED25519)" >"$sk/fingerprint"
	echo "stopped: host key changed since you linked it · B to try again" >"$sk/error"; }
broken
check "LINKS says the failing link is not connected, with [B]ridge, not its error" "wait_ssh 'devbox.example · not connected · [B]ridge' && ! sshscreen | grep -c 'host key changed' >/dev/null"
tm send-keys -t work:sshpanel B; sleep 0.7
check "B offers the failing link, to link again" "wait_ssh 'ATTACH SERVERS' && sshscreen | grep -c 'devbox.example  · stopped: host key changed.* · link again' >/dev/null"
pick_line() { tm send-keys -t work:sshpanel "$(sshscreen | grep -o "[1-9] *$1" | head -c 1)"; } # the popup line showing that
pick_line "devbox.example  · stopped"
check "picking it asks: leave it, link it again, or unlink it" "wait_ssh 'LINK devbox.example AGAIN?' && wait_ssh 'No, leave it as is' && wait_ssh 'Yes, link devbox.example again' && wait_ssh 'Unlink devbox.example'"
tm send-keys -t work:sshpanel 2
# It was linked to another key: that is said, with No first, though known_hosts has this one.
check "linking again shows the key ssh uses now, warns it isn't the one linked before, No first, alone: LINK AGAIN? is gone from under it" "wait_ssh \"WARNING: devbox.example's HOST KEY CHANGED\" && wait_ssh 'key from your known_hosts: $fp (ED25519)' && sshscreen | grep -c \"▶ 1 *No, don't link devbox.example\" >/dev/null && [[ \$(nboxes sshscreen) == 1 ]]"
tm send-keys -t work:sshpanel 2
check "and yes unlinks the old one and links again (its old key and error gone)" "wait_ssh \"couldn't run agent-say on devbox.example\" && [[ ! -e $sk/on && ! -e $sk/error && ! -e $sk/fingerprint ]]"
broken
tm send-keys -t work:sshpanel B; sleep 0.7; wait_ssh "link again" >/dev/null; pick_line "devbox.example  · stopped"
wait_ssh 'LINK devbox.example AGAIN?' >/dev/null; tm send-keys -t work:sshpanel 1
check "No there leaves it as it was, with no box" "for _ in \$(seq 1 20); do sshscreen | grep -c 'AGAIN?' >/dev/null || break; sleep 0.2; done; ! sshscreen | grep -c 'AGAIN?' >/dev/null && nobox sshscreen && [[ -e $sk/on && -s $sk/error ]]"
# One box at a time: B's next step opens over the panel drawn clean, and Esc there brings
# ATTACH SERVERS back as it was, the line picked still highlighted.
tm send-keys -t work:sshpanel B; sleep 0.7; wait_ssh "link again" >/dev/null; hl_line "devbox.example  · stopped"; sleep 0.3
battach=$(boxof sshscreen)
tm send-keys -t work:sshpanel Enter
check "B's next box opens alone: ATTACH SERVERS is gone from under LINK AGAIN?" "wait_ssh 'LINK devbox.example AGAIN?' && [[ \$(nboxes sshscreen) == 1 ]] && ! sshscreen | grep -cF 'ATTACH SERVERS' >/dev/null"
tm send-keys -t work:sshpanel Escape
check "Esc there brings ATTACH SERVERS back as it was, alone, and changes nothing" "same_box sshscreen \"\$battach\" && [[ -e $sk/on && -s $sk/error ]]"
hl_line 'other host'; sleep 0.3
battach=$(boxof sshscreen)
tm send-keys -t work:sshpanel Enter
check "other host… asks for the name with no box left over the panel" "wait_ssh 'Host to link' && [[ \$(nboxes sshscreen) == 0 ]]"
tm send-keys -t work:sshpanel Escape
check "Esc on that brings ATTACH SERVERS back, other host… still highlighted" "same_box sshscreen \"\$battach\" && sshscreen | grep -cE '▶ 2 +other host' >/dev/null"
tm send-keys -t work:sshpanel Escape
check "and Esc on ATTACH SERVERS closes it" "for _ in \$(seq 1 30); do [[ \$(nboxes sshscreen) == 0 ]] && break; sleep 0.2; done; [[ \$(nboxes sshscreen) == 0 ]] && ! sshscreen | grep -cF 'ATTACH SERVERS' >/dev/null"
tm send-keys -t work:sshpanel B; sleep 0.7; wait_ssh "link again" >/dev/null; pick_line "devbox.example  · stopped"
wait_ssh 'LINK devbox.example AGAIN?' >/dev/null; tm send-keys -t work:sshpanel 3
# Each unlink says the same, so wait for the link itself to go, not only for the words.
gone_sk() { for _ in $(seq 1 50); do [[ -e $sk ]] || break; sleep 0.2; done; [[ ! -e $sk ]] && nobox sshscreen; }
check "Unlink there unlinks the failing link" "gone_sk"
broken
tm send-keys -t work:sshpanel B; sleep 0.7; wait_ssh "link again" >/dev/null; hl_line "devbox.example  · stopped"; tm send-keys -t work:sshpanel U
check "and so does U on its line in B" "gone_sk"
# Two or more linked: "Unlink all", above other host…, No first. Each is unlinked once; one that
# stays (a-stuck.example: a file in it rm can't take) is named on the bar with why, and so is one
# unlinked here that couldn't be told: agent-say says so for each link here (this panel's ssh is
# false, and a paused link isn't tried), but not for one gone before Yes (no link to tell).
# Each round waits for the last one's words to go, so they can't pass for its own.
unflash() { for _ in $(seq 1 50); do sshscreen | grep -cF 'Unlinked' >/dev/null || return 0; sleep 0.2; done; return 1; }
s2=$st/links/second.example s0=$st/links/a-stuck.example
mkdir -p "$sk" "$s2"; touch "$sk/on" "$s2/on" "$s2/paused"
tm send-keys -t work:sshpanel B; sleep 0.7
check "two links: Unlink all is the line above other host…" "wait_ssh 'ATTACH SERVERS' && sshscreen | grep -A1 -E '[1-9]  Unlink all' | grep -cF 'other host' >/dev/null"
pick_line 'Unlink all'
check "it asks first, how many, No first" "wait_ssh 'UNLINK ALL 2 COMPUTERS?' && wait_ssh 'Each computer is unlinked in turn.' && wait_ssh \"Any that can't be reached are listed.\" && sshscreen | grep -cF '▶ 1  No, keep them' >/dev/null && wait_ssh '2  Yes, unlink all 2'"
tm send-keys -t work:sshpanel Enter
check "Enter there (No) unlinks nothing, and no box" "for _ in \$(seq 1 20); do sshscreen | grep -c 'UNLINK ALL' >/dev/null || break; sleep 0.2; done; nobox sshscreen && [[ -e $sk/on && -e $s2/on ]]"
rm -rf "$s2"; mkdir -p "$s0/stuck"; touch "$s0/on" "$s0/paused" "$s0/stuck/f"; chmod a-w "$s0/stuck"
tm send-keys -t work:sshpanel B; sleep 0.7; wait_ssh 'Unlink all' >/dev/null; pick_line 'Unlink all'
wait_ssh '2  Yes, unlink all 2' >/dev/null; tm send-keys -t work:sshpanel 2
check "Yes unlinks each; one that stays is named, with how many went" "wait_ssh 'Unlinked 1 of 2. a-stuck.example: ' 100 && [[ ! -e $sk && -d $s0 ]] && nobox sshscreen"
chmod u+w "$s0/stuck"; rm -rf "$s0"; unflash
mkdir -p "$sk" "$s2"; touch "$sk/on" "$s2/on"
tm send-keys -t work:sshpanel B; sleep 0.7; wait_ssh 'Unlink all' >/dev/null; pick_line 'Unlink all'
wait_ssh '2  Yes, unlink all 2' >/dev/null; rm -rf "$s2"; tm send-keys -t work:sshpanel 2
check "all gone, one not told: it says so, and names that one with why" "wait_ssh \"Unlinked 2 computers. devbox.example: couldn't tell devbox.example\" 100 && ! sshscreen | grep -cF 'second.example: ' >/dev/null && [[ ! -e $sk ]] && nobox sshscreen"
unflash
mkdir -p "$sk" "$s2"; touch "$sk/on" "$s2/on"
tm send-keys -t work:sshpanel B; sleep 0.7; wait_ssh 'Unlink all' >/dev/null; pick_line 'Unlink all'
wait_ssh '2  Yes, unlink all 2' >/dev/null; rm -rf "$sk" "$s2"; tm send-keys -t work:sshpanel 2
check "all gone, none untold: just how many" "wait_ssh 'Unlinked 2 computers' 100 && ! sshscreen | grep -cF 'Unlinked 2 computers.' >/dev/null && nobox sshscreen"
unflash
# A link stopped on a failure (paused): LINKS says it's not connected, and B, whose list says
# why, tries it once more, with its key.
mkdir -p "$sk"; touch "$sk/on" "$sk/paused"; echo "$fp (ED25519)" >"$sk/fingerprint"
# Written as an older agent-say wrote it, with L: the popup drops that too.
echo "can't reach (connection timed out) · L to try again" >"$sk/error"
check "LINKS shows a stopped link as not connected, with [B]ridge, not its reason" "wait_ssh 'devbox.example · not connected · [B]ridge' && ! sshscreen | grep -c \"devbox.example can't reach\" >/dev/null"
tm send-keys -t work:sshpanel B; sleep 0.7
check "B offers it, saying why, to try again" "wait_ssh 'ATTACH SERVERS' && sshscreen | grep -c \"devbox.example  · can't reach (connection timed out) · try again\" >/dev/null"
pick_line "devbox.example  · can.t reach"
check "picking it tries once, with no questions; failing again, LINKS says not connected, no box" "for _ in \$(seq 1 50); do grep -q 'B to try again' $sk/error && break; sleep 0.2; done; grep -q 'B to try again' $sk/error && wait_ssh 'devbox.example · not connected · [B]ridge' && nobox sshscreen && ! sshscreen | grep -c 'AGAIN?' >/dev/null && [[ -e $sk/paused && -e $sk/on ]]"
tm send-keys -t work:sshpanel B; sleep 0.7; wait_ssh 'try again' >/dev/null; hl_line "devbox.example  ·"; tm send-keys -t work:sshpanel u
check "U in B unlinks it" "gone_sk"
tm send-keys -t work:sshpanel q
tm kill-window -t work:remote 2>/dev/null
# live.example: ssh keeps no key for it (known_hosts /dev/null, keys not checked), but an ssh
# connection of yours is open to it, through which its key file reads. That key is shown, as
# one seen for the first time, with Yes first.
{
	printf '#!/bin/bash\nT=%q\n' "$T"
	cat <<'EOF'
case " $* " in
*" -G "*) printf '%s\n' 'hostname live.example' 'userknownhostsfile /dev/null' 'stricthostkeychecking false'; exit 0 ;;
*" -O check "*) echo 'Master running (pid=4242)' >&2; exit 0 ;;
*" ControlMaster=no "*) cat "$T/hostkey.pub"; exit 0 ;;
esac
exit 255
EOF
} >"$T/livessh"
chmod +x "$T/livessh"
tm new-window -d -t work -n livepanel "env REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX AGENT_SAY_SSH=$T/livessh REVIVE_PANEL_REFRESH=1 $PANEL"
tm new-window -d -t work -n liveremote "bash -c 'exec -a \"ssh live.example\" sleep 300'"
lvs() { tm capture-pane -p -t work:livepanel; }
wait_lv() { for _ in $(seq 1 40); do lvs | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
wait_lv 'live.example · ssh in' >/dev/null
tm send-keys -t work:livepanel B; wait_lv 'ATTACH SERVERS' >/dev/null
n=$(lvs | grep -o '[1-9] *live.example  · ssh in' | head -c 1)
tm send-keys -t work:livepanel "$n"
check "a key read through your open ssh connection: shown, said to be seen for the first time, Yes first" "wait_lv 'key read through your open ssh connection: $fp (ED25519)' && wait_lv 'First time we see this key' && lvs | grep -c '▶ 1 *Yes, link live.example' >/dev/null && lvs | grep -c \"2 *No, don't link live.example\" >/dev/null"
tm send-keys -t work:livepanel 2
check "and No links nothing, with no box" "for _ in \$(seq 1 40); do lvs | grep -c 'LINK live.example?' >/dev/null || break; sleep 0.2; done; ! lvs | grep -c 'LINK live.example?' >/dev/null && nobox lvs && [[ ! -e $st/links/live.example ]]"
tm send-keys -t work:livepanel q
tm kill-window -t work:liveremote 2>/dev/null

echo "other computers"
# A second private tmux server stands in for a linked computer, and a fake ssh runs the
# panel there: whatever command it's given, it answers as that computer's panel would.
tmux -L "revive-panel-remote-$$" -f /dev/null new-session -d -s far -x 120 -y 30 "bash --norc --noprofile"
tmux -L "revive-panel-remote-$$" -f /dev/null split-window -d -t far "top -d 5"
tmux -L "revive-panel-remote-$$" -f /dev/null set-option -p -t far:0.1 @agent far-top
tmux -L "revive-panel-remote-$$" -f /dev/null set-option -p -t far:0.0 @agent far-sh
tmux -L "revive-panel-remote-$$" -f /dev/null send-keys -t far:0.0 'echo far-marker-$((6 * 7))' Enter
rsock=$(tmux -L "revive-panel-remote-$$" -f /dev/null display -p '#{socket_path}')
# agent-say there: in ~/.local/bin of a home of its own, with a tmux that reaches that server.
mkdir -p "$T/rhome/.local/bin" "$T/rbin"
ln -s "$ROOT/bin/agent-say" "$T/rhome/.local/bin/agent-say"
printf '#!/bin/sh\nexec %q -S %q -f /dev/null "$@"\n' "$(command -v tmux)" "$rsock" >"$T/rbin/tmux"
chmod +x "$T/rbin/tmux"
# The remote command is the last argument; only the two panel commands are answered, and the
# peek's id and count go through as plain arguments, never through a shell. agent-say name is
# run by a shell, as sshd would run it.
{
	printf '#!/bin/bash\nunset TMUX TMUX_PANE\nexport HOME=%q REVIVE_SOCKET=%q REVIVE_DIR=%q REVIVE_VERSION_FILE=%q CLAUDE_CODE_TMPDIR=%q\npanel=%q T=%q\n' "$T/rhome" "$rsock" "$T/remote-data" "$T/remote-version" "$T/rtmp" "$ROOT/scripts/panel.sh" "$T"
	cat <<'EOF'
cmd=${!#}
# Each update asked for, logged by host; with $T/update.slow it takes a while. dead.example
# can't be reached.
[[ $cmd == *' tmux-revive update '* ]] && { echo "${*: -2:1} $cmd" >>"$T/update.calls"; [[ -e $T/update.slow ]] && sleep 3; }
[[ ${*: -2:1} == dead.example ]] && exit 255
if [[ $cmd =~ \ panel\ --rows$ ]]; then exec bash "$panel" --rows
elif [[ $cmd == *' tmux-revive update '* && -e $T/update.perm ]]; then printf "mv: cannot move '/opt/tmux-revive': Permission denied\n"; exit 1
elif [[ $cmd == *' tmux-revive update '* && -e $T/update.fail ]]; then printf '\e[1;34m==>\e[0m downloading\n\e[1;31mxx\e[0m  download failed: https://github.com/odysseyalive/tmux-revive/releases/download/v9.9.9/%s.tar.gz\n' "$(printf 'x%.0s' {1..150})"; exit 1
elif [[ $cmd == *' tmux-revive update '* ]]; then printf '%s' "$cmd" >"$T/update.cmd"; printf 'downloading\n==> tmux-revive 1.2.0 -> 9.9.9, release v9.9.9\n  agent-say name shop-dev          let agents in panes message each other\n\n'; exit 0
elif [[ $cmd == AGENT_SAY_PANE=* ]]; then printf '%s' "$cmd" >"$T/name.cmd"; HOME=$T/rhome PATH=$T/rbin:$PATH AGENT_SAY_MAILBOX=$T/rstate/mailbox.md exec bash -c "$cmd"
elif [[ $cmd =~ \ panel\ --peek\ \'([^\']*)\'\ ([^ ]*)$ ]]; then exec bash "$panel" --peek "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
elif [[ $cmd =~ \ panel\ --show\ \'([^\']*)\'$ ]]; then printf '%s' "$cmd" >"$T/show.cmd"; exec bash "$panel" --show "${BASH_REMATCH[1]}"
elif [[ $cmd =~ \ panel\ --keys\ \'([^\']*)\'((\ [^ ]+)+)$ ]]; then read -ra k <<<"${BASH_REMATCH[2]}"; exec bash "$panel" --keys "${BASH_REMATCH[1]}" "${k[@]}"
elif [[ $cmd =~ \ panel\ --paste\ \'([^\']*)\'\ ([^ ]*)$ ]]; then exec bash "$panel" --paste "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
elif [[ $cmd =~ \ panel\ --keys-peek\ \'([^\']*)\'\ ([0-9]+)((\ [^ ]+)+)$ ]]; then read -ra k <<<"${BASH_REMATCH[3]}"; exec bash "$panel" --keys-peek "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${k[@]}"
elif [[ $cmd =~ \ panel\ --serve\ \'([^\']*)\'\ ([^ ]*)$ ]]; then exec bash "$panel" --serve "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
fi
exit 127
EOF
} >"$T/fakessh"
# An older tmux-revive over there: rows, but no --peek.
printf '#!/bin/bash\n[[ ${!#} == *--rows ]] && exec %q "$@"\nexit 1\n' "$T/fakessh" >"$T/oldssh"
printf '#!/bin/sh\nexit 255\n' >"$T/deadssh"
printf '#!/bin/sh\nexit 1\n' >"$T/norowssh" # reached, but its tmux-revive has no --rows
chmod +x "$T/fakessh" "$T/oldssh" "$T/deadssh" "$T/norowssh"
st=$(dirname "$AGENT_SAY_MAILBOX")
mkdir -p "$st/links/far.example"; touch "$st/links/far.example/on"; printf 'far-top\nfar-two\n' >"$st/links/far.example/names"
poller "$st" far.example # its link works: its heading says linked
far() { tm run-shell "AGENT_SAY_SSH=$1 COLUMNS=140 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain; }
out=$(far "$T/fakessh")
check "panes are grouped by computer" "grep -q 'this computer' <<<\"\$out\" && grep -q 'FAR.EXAMPLE · linked' <<<\"\$out\""
check "a linked computer's panes show with their state" "grep -q 'far-top .*top *▸ running' <<<\"\$out\""
check "numbered by their window.pane over there" "grep -q '\[0\.1\] *far-top ' <<<\"\$out\" && grep -q '\[0\.0\] *far-sh ' <<<\"\$out\""
check "and its shell panes too" "grep -A3 'FAR.EXAMPLE' <<<\"\$out\" | grep -c 'bash *· shell' >/dev/null"
check "the whole frame still fits" "[[ \$(awk '{w[length]=1} END{for (k in w) n++; print n}' <<<\"\$out\") == 1 ]]"
# With a key confirmed for the link, the panel's calls are bound to it, as agent-say's are; a key
# revoked since the pin was built is refused on the very next call.
printf '#!/bin/bash\n[[ $1 == -G || $1 == -O ]] || echo "$*" >>%q\nexec %q "$@"\n' "$T/far.calls" "$T/fakessh" >"$T/logssh"; chmod +x "$T/logssh"
printf 'far.example %s\n' "$(cut -d' ' -f1,2 "$T/hostkey.pub")" >>"$T/known_hosts"
echo "$fp (ED25519)" >"$st/links/far.example/fingerprint"
rm -f "$st/panel/far.example.rows"*
out=$(far "$T/logssh")
check "with a key confirmed, the panel's calls to it are bound to the link's pin" "grep -q 'far-top' <<<\"\$out\" && grep -q 'StrictHostKeyChecking=yes -o UserKnownHostsFile=$st/links/far.example/pin ' $T/far.calls && [[ -s $st/links/far.example/pin ]]"
printf '@revoked * %s\n' "$(cut -d' ' -f1,2 "$T/hostkey.pub")" >>"$T/known_hosts"
: >"$T/far.calls"; rm -f "$st/panel/far.example.rows"*
far "$T/logssh" >/dev/null
check "a key revoked after the pin was built: the next call refuses, and the pin is gone" "[[ ! -s $T/far.calls && ! -e $st/links/far.example/pin ]]"
grep -v '^@revoked \|^far.example ' "$T/known_hosts" >"$T/known_hosts.new" && mv "$T/known_hosts.new" "$T/known_hosts"
rm -f "$st/links/far.example/fingerprint" "$st/links/far.example/pin"* "$st/panel/far.example.rows"*
# Agents there show the state that computer's own panel gives them. Stand-ins for Claude Code
# (copies of bash named claude): one working with no session record to go by (an older Claude
# Code, or a record kept where that panel can't see it), one whose record says busy, one
# whose record says idle, and one asking a question.
far_tm() { tmux -L "revive-panel-remote-$$" -f /dev/null "$@"; }
mkdir -p "$T/rhome/.claude/sessions"
far_cl() { # far_cl NAME COMMAND [STATUS]: a stand-in there, with a record saying STATUS if given
	far_tm new-window -d -t far -n "$1" "$T/bin/claude $2"
	far_tm set-option -p -t "far:$1" @agent "$1"
	[[ -n ${3:-} ]] || return 0
	sleep 0.3
	local p
	p=$(far_tm display -p -t "far:$1" '#{pane_pid}')
	printf '{"pid":%s,"sessionId":"s-%s","status":"%s"}\n' "$p" "$1" "$3" >"$T/rhome/.claude/sessions/$p.json"
}
far_cl cl-none "-c 'printf \"* Working (esc to interrupt)\\n\"; sleep 300; :'"
far_cl cl-busy "-c 'printf \"> \"; sleep 300; :'" busy
far_cl cl-idle "-c 'printf \"* Working (esc to interrupt)\\n\"; sleep 300; :'" idle
far_cl cl-ask "$T/ask.sh $T/ans-far-cl"
# Two waiting on you since just now: the last prompt in one's transcript typed, in the other's an
# agent-say message. Its record says when its status changed (statusUpdatedAt, in ms).
far_turn() { # far_turn NAME PROMPT
	far_cl "$1" "-c 'printf \"> \"; sleep 300; :'"
	sleep 0.3
	local p
	p=$(far_tm display -p -t "far:$1" '#{pane_pid}')
	printf '{"pid":%s,"sessionId":"s-%s","status":"idle","statusUpdatedAt":%s000}\n' "$p" "$1" "$(date +%s)" >"$T/rhome/.claude/sessions/$p.json"
	mkdir -p "$T/rhome/.claude/projects/-w"
	printf '{"type":"user","message":{"role":"user","content":"%s"}}\n{"type":"assistant","message":{"content":[]}}\n' "$2" >"$T/rhome/.claude/projects/-w/s-$1.jsonl"
}
# Agents a Claude Code started work on in the background: their output files, under its temp
# folder's claude-UID/<folder>/<sessionId>/tasks/, written to just now (an agent's is a link to
# its transcript) or minutes ago. Idle with one fresh is working (and takes input); with only
# stale ones, waiting, unless a command it started still runs under it; busy is still working,
# and a question on screen still wins.
far_cl cl-bg "-c 'printf \"> \"; sleep 300; :'" idle
far_cl cl-stale "-c 'printf \"> \"; sleep 300; :'" idle
far_cl cl-snap "-c '$T/bin/mcp/mcp-server 300 & bash -c \"source $T/shell-snapshots/snapshot-x.sh; sleep 300; :\" & printf \"> \"; wait'" idle
far_cl cl-bgask "$T/ask.sh $T/ans-far-cl2" idle
bgtasks() { # bgtasks SESSION fresh|stale
	local d=$T/rtmp/claude-$UID/-w/$1/tasks
	mkdir -p "$d" "$T/rtmp/sub"
	: >"$d/old.output"; touch -d '-10 minutes' "$d/old.output"
	[[ $2 == fresh ]] || return 0
	: >"$T/rtmp/sub/$1.jsonl"; ln -sf "$T/rtmp/sub/$1.jsonl" "$d/agent.output"; touch -h -d '-10 minutes' "$d/agent.output"
}
for s in cl-bg cl-busy cl-bgask; do bgtasks "s-$s" fresh; done
bgtasks s-cl-stale stale
bgtasks s-cl-snap stale
sleep 0.5
rows=$(CLAUDE_CODE_TMPDIR=$T/rtmp REVIVE_SOCKET=$rsock REVIVE_DIR=$T/remote-data HOME=$T/rhome bash "$ROOT/scripts/panel.sh" --rows)
check "--rows there: an agent working with no record to go by is working, from its screen" "grep -q $'\x1fcl-none\x1fclaude\x1fworking\x1f' <<<\"\$rows\""
check "--rows there: a record that says busy is working, even with no sign on screen" "grep -q $'\x1fcl-busy\x1fclaude\x1fworking\x1f' <<<\"\$rows\""
check "--rows there: a record that says idle is waiting, whatever the screen says" "grep -q $'\x1fcl-idle\x1fclaude\x1fwaiting\x1f' <<<\"\$rows\""
check "--rows there: a question on screen is asking" "grep -q $'\x1fcl-ask\x1fclaude\x1fasking\x1f' <<<\"\$rows\""
check "--rows there: idle with agents working in the background is a line before a row saying working (as an older panel shows it)" "grep -B1 $'\x1fcl-bg\x1fclaude\x1fworking\x1f' <<<\"\$rows\" | grep -c '^#agents %[0-9]*\$' >/dev/null"
check "--rows there: idle with a command still running under it, its output stale, likewise" "grep -B1 $'\x1fcl-snap\x1fclaude\x1fworking\x1f' <<<\"\$rows\" | grep -c '^#agents %[0-9]*\$' >/dev/null"
check "--rows there: with only stale output, no such line" "! grep -B1 $'\x1fcl-stale\x1f' <<<\"\$rows\" | grep -c '^#agents' >/dev/null && grep -q $'\x1fcl-stale\x1fclaude\x1fwaiting\x1f' <<<\"\$rows\""
check "--rows there: busy, or asking, with fresh output: no such line" "[[ \$(grep -c '^#agents' <<<\"\$rows\") == 2 ]] && grep -q $'\x1fcl-bgask\x1fclaude\x1fasking\x1f' <<<\"\$rows\""
out=$(far "$T/fakessh")
check "here: a linked agent working with no record shows WORKING" "grep -q 'cl-none .*claude *. WORKING' <<<\"\$out\""
check "here: one whose record says busy shows WORKING" "grep -q 'cl-busy .*claude *. WORKING' <<<\"\$out\""
check "here: one whose record says idle, and not since when, shows ---" "grep -q 'cl-idle .*claude *--- ' <<<\"\$out\""
check "here: one asking a question shows NEEDS ANSWER" "grep -q 'cl-ask .*claude *? NEEDS ANSWER' <<<\"\$out\""
check "here: idle with agents working in the background shows WORKING" "grep -q 'cl-bg .*claude *. WORKING ' <<<\"\$out\""
check "here: idle with a command still running under it shows WORKING" "grep -q 'cl-snap .*claude *. WORKING ' <<<\"\$out\""
check "here: idle with only stale output, and not since when, shows ---" "grep -q 'cl-stale .*claude *--- ' <<<\"\$out\""
check "here: a question still wins over agents in the background" "grep -q 'cl-bgask .*claude *? NEEDS ANSWER' <<<\"\$out\""
check "and the frame is still exactly 140 wide" "[[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '140 ' ]]"
# How long each has waited on you, once those are gone: three since just now, the last
# prompt typed, an agent-say message, or nothing to tell; one waiting an hour and a half.
for w in cl-bg cl-stale cl-snap cl-bgask; do far_tm kill-window -t far:$w; done
far_turn cl-typed "fix the panel please"
far_turn cl-msg "[agent-msg from=qa-work 02:46Z] hello"
far_turn cl-old "an hour and a half ago"
sed -i 's/"statusUpdatedAt":[0-9]*/"statusUpdatedAt":'"$(($(date +%s) - 5500))"'000/' "$(grep -l '"s-cl-old"' "$T"/rhome/.claude/sessions/*.json)"
# Two resumed just now, as a restore after a reboot starts them, idle since: their record's
# status as old as the process. Waiting since their last turn, the last time their transcript
# gives (what a resume adds carries none): two hours ago, IDLE; five minutes ago, not.
far_back() { # far_back NAME SECONDS-AGO
	local r
	far_turn "$1" "before the reboot"
	r=$(grep -l "\"s-$1\"" "$T"/rhome/.claude/sessions/*.json)
	sed -i 's/}$/,"startedAt":'"$(($(date +%s) - 3))"'000}/' "$r"
	{
		printf '{"type":"user","message":{"role":"user","content":"before the reboot"},"timestamp":"%s"}\n' "$(date -u -d "-$(($2 + 20)) seconds" +%Y-%m-%dT%H:%M:%S.123Z)"
		printf '{"type":"assistant","message":{"content":[]},"timestamp":"%s"}\n' "$(date -u -d "-$2 seconds" +%Y-%m-%dT%H:%M:%S.456Z)"
		printf '{"type":"last-prompt"}\n{"type":"cost-state"}\n'
	} >"$T/rhome/.claude/projects/-w/s-$1.jsonl"
}
far_back cl-back 7200
far_back cl-back5 300
# Four that sent another session a message in the turn you typed: one not answered yet, one
# answered since, one whose message is still held for access (not sent), and one an hour and a
# half ago.
far_turn cl-asks "ask qa-work"
far_turn cl-told "ask qa-work too"
far_turn cl-held "ask oa-new"
far_turn cl-oldask "ask, long ago"
sed -i 's/"statusUpdatedAt":[0-9]*/"statusUpdatedAt":'"$(($(date +%s) - 5500))"'000/' "$(grep -l '"s-cl-oldask"' "$T"/rhome/.claude/sessions/*.json)"
ago() { date -u -d "-$1 seconds" +%Y-%m-%dT%H:%M:%SZ; }
mv "$AGENT_SAY_MAILBOX" "$T/mailbox.keep" 2>/dev/null
{
	printf '## [cl-asks -> qa-work %s] #r1\nwhat now?\n\n' "$(ago 60)"
	printf '## [cl-told -> qa-work %s] #r2\nwhat now?\n\n## [qa-work -> cl-told %s] #r3\nthis\n\n' "$(ago 60)" "$(ago 30)"
	printf '## [cl-held@far.example -> oa-new@far.example %s] #h9.0001 (held: waiting for access)\nhello\n\n' "$(ago 60)"
	printf '## [cl-oldask -> qa-work %s] #r4\nwhat now?\n\n' "$(ago 5560)"
} >"$AGENT_SAY_MAILBOX"
sleep 0.5
rows=$(CLAUDE_CODE_TMPDIR=$T/rtmp REVIVE_SOCKET=$rsock REVIVE_DIR=$T/remote-data HOME=$T/rhome bash "$ROOT/scripts/panel.sh" --rows)
check "--rows there: waiting since just now, a turn you typed, is a #wait line saying u" "grep -B3 $'\x1fcl-typed\x1fclaude\x1fwaiting\x1f' <<<\"\$rows\" | grep -Ec '^#wait %[0-9]+ [0-9] u\$' >/dev/null"
check "--rows there: and one an agent-say message started, a" "grep -B3 $'\x1fcl-msg\x1fclaude\x1fwaiting\x1f' <<<\"\$rows\" | grep -Ec '^#wait %[0-9]+ [0-9] a\$' >/dev/null"
check "--rows there: one whose record says nothing of when, no #wait line" "! grep -B3 $'\x1fcl-idle\x1f' <<<\"\$rows\" | grep -c '^#wait' >/dev/null"
check "--rows there: one whose message isn't answered yet, a #reply line after its #wait" "grep -B2 $'\x1fcl-asks\x1fclaude\x1fwaiting\x1f' <<<\"\$rows\" | grep -Ec '^#wait %[0-9]+ [0-9] u\$' >/dev/null && grep -B1 $'\x1fcl-asks\x1f' <<<\"\$rows\" | grep -Ec '^#reply %[0-9]+\$' >/dev/null"
check "--rows there: none for one answered or held; the one from long ago has its own" "[[ \$(grep -c '^#reply' <<<\"\$rows\") == 2 ]] && grep -B1 $'\x1fcl-oldask\x1f' <<<\"\$rows\" | grep -c '^#reply' >/dev/null"
rm -f "$st/panel/far.example.rows"*
raw=$(tm run-shell "AGENT_SAY_SSH=$T/fakessh COLUMNS=140 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once")
out=$(plain <<<"$raw")
check "here: a turn you typed, waiting since just now, is bold vivid lime" "grep 'cl-typed' <<<\"\$raw\" | grep -cF $'\e[1m\e[38;5;118m◆ WAITING ON YOU' >/dev/null"
check "here: one an agent-say message started, done, is AGENT'S TURN DONE in the usual green" "grep 'cl-msg' <<<\"\$raw\" | grep -cF $'\e[92m◆ AGENT'\\''S TURN DONE'" >/dev/null
check "here: one waiting over 90 minutes shows IDLE, in gray" "grep cl-old <<<\"\$raw\" | grep -cF $'\e[90m◇ IDLE' >/dev/null && grep -q 'cl-old .*claude *◇ IDLE  ' <<<\"\$out\" && ! grep -q 'cl-old .*WAITING' <<<\"\$out\""
check "here: resumed just now, its last turn two hours ago, shows IDLE" "grep -q 'cl-back .*claude *◇ IDLE  ' <<<\"\$out\""
check "here: resumed just now, its last turn five minutes ago, shows WAITING ON YOU" "grep -q 'cl-back5 .*claude *◆ WAITING ON YOU' <<<\"\$out\""
check "here: one waiting since a time not known shows --- in grey, not WAITING ON YOU" "grep 'cl-idle' <<<\"\$raw\" | grep -cF $'\e[90m  --- ' >/dev/null && ! grep 'cl-idle' <<<\"\$raw\" | grep -c WAITING >/dev/null"
check "here: AGENT'S TURN DONE leaves a gap before the folder, and the frame is still 140 wide" "grep -q \"AGENT'S TURN DONE \" <<<\"\$out\" && [[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '140 ' ]]"
# More rows than PANES has room for at 50 lines: these on a taller panel, the peek hidden.
raw=$(tm run-shell "AGENT_SAY_SSH=$T/fakessh REVIVE_PANEL_PEEK=0 COLUMNS=140 LINES=90 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once")
out=$(plain <<<"$raw")
check "here: one whose message isn't answered yet is WAITING ON AGENT, in the usual green" "grep 'cl-asks' <<<\"\$raw\" | grep -cF $'\e[92m◆ WAITING ON AGENT' >/dev/null && grep -q 'cl-asks .*claude *◆ WAITING ON AGENT  ' <<<\"\$out\""
check "here: one answered since, or whose message is held, WAITING ON YOU" "grep -q 'cl-told .*claude *◆ WAITING ON YOU' <<<\"\$out\" && grep -q 'cl-held .*claude *◆ WAITING ON YOU' <<<\"\$out\""
check "here: one that asked an hour and a half ago shows IDLE" "grep -q 'cl-oldask .*claude *◇ IDLE  ' <<<\"\$out\""
out=$(tm run-shell "AGENT_SAY_SSH=$T/fakessh REVIVE_PANEL_PEEK=0 COLUMNS=80 LINES=90 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "here: a narrow panel says WAITING ON AGENT too, and is still 80 wide" "grep -q 'cl-asks .*◆ WAITING ON AGENT' <<<\"\$out\" && [[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '80 ' ]]"
rm -f "$AGENT_SAY_MAILBOX"; mv "$T/mailbox.keep" "$AGENT_SAY_MAILBOX" 2>/dev/null
# Live, as right after tmux starts (REVIVE_PANEL_LOADBOX=1 stands in for that), with a linked
# computer slow to send its rows: a box says it is loading, with a bar of what is ready, over
# the panel as it goes on. No key closes it; it goes once the rows are in, for good.
printf '#!/bin/sh\nsleep 5\nexec %q "$@"\n' "$T/fakessh" >"$T/slowssh"; chmod +x "$T/slowssh"
rm -f "$st/panel/far.example.rows"*
tm new-window -d -t work -n lboxp "env AGENT_SAY_SSH=$T/slowssh REVIVE_PANEL_LOADBOX=1 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
lbs() { tm capture-pane -p -t work:lboxp; }
wait_lb() { for _ in $(seq 1 ${2:-40}); do lbs | grep -c -- "$1" >/dev/null && return 0; sleep 0.25; done; return 1; }
check "right after tmux starts, while a linked computer's rows are still coming, a LOADING box is up" "wait_lb '▓ LOADING ▓' && lbs | grep -c 'Loading…' >/dev/null"
check "with a bar of what is ready, not all of it" "lbs | grep -Ec '║  [█░]*░ ([0-9]+)/[0-9]+  ║' >/dev/null"
tm send-keys -t work:lboxp Escape; sleep 0.3; tm send-keys -t work:lboxp m; sleep 1
check "Esc doesn't close it, nor does any other key" "lbs | grep -c '▓ LOADING ▓' >/dev/null && ! lbs | grep -c 'MESSAGE TO' >/dev/null"
check "it goes by itself once the rows are in" "for _ in \$(seq 1 60); do lbs | grep -c '▓ LOADING ▓' >/dev/null || break; sleep 0.25; done; ! lbs | grep -c '▓ LOADING ▓' >/dev/null && lbs | grep -c 'cl-idle' >/dev/null"
sleep 2.5
check "and it stays closed, the panel whole again" "! lbs | grep -c '▓ LOADING ▓' >/dev/null && lbs | grep -c 'cl-idle .*---' >/dev/null"
tm kill-window -t work:lboxp
rm -f "$st/panel/far.example.rows"*
tm new-window -d -t work -n lboxp "env AGENT_SAY_SSH=$T/slowssh REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
wait_lb 'cl-idle' 60 && sleep 1
check "REVIVE_PANEL_LOADBOX=0 (the tests' default): no box" "! lbs | grep -c '▓ LOADING ▓' >/dev/null"
tm kill-window -t work:lboxp
tm new-window -d -t work -n lboxp "env AGENT_SAY_SSH=$T/fakessh REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
wait_lb 'cl-idle' && sleep 1.5
check "REVIVE_PANEL_LOADBOX=0 (the tests' default): no box" "! lbs | grep -c '▓ LOADING ▓' >/dev/null"
tm kill-window -t work:lboxp
# A boot seen with 1.2.76: the panel starts with tmux, before the restore tmux starts
# with has made a single pane, and the agents it resumes come up seconds later, each writing a
# status into its record within seconds. A server of its own, started now, and no
# REVIVE_PANEL_LOADBOX: the box is up from the panel's first look while the restore is under way
# (not begun yet, then @revive-restoring, as restore.sh sets them), stays while a resumed
# agent's record has no status, goes once the restore is done (@revive-done) and every record
# has one, and doesn't come back.
B=$T/boot
mkdir -p "$B/home/.claude/sessions" "$B/data" "$B/mail"
boot_tm() { tmux -L "revive-panel-boot-$$" -f /dev/null "$@"; }
bpanel() { printf 'env -u REVIVE_PANEL_LOADBOX %s HOME=%q REVIVE_DIR=%q AGENT_SAY_MAILBOX=%q AGENT_SAY_SSH=%q REVIVE_PANEL_REFRESH=1 %s' "$1" "$B/home" "$B/data" "$B/mail/mailbox.md" "$T/fakessh" "$PANEL"; }
boot_tm new-session -d -s main -x 120 -y 40 "$(bpanel '')"
bls() { boot_tm capture-pane -p -t main:0; }
wait_bl() { for _ in $(seq 1 ${2:-40}); do bls | grep -c -- "$1" >/dev/null && return 0; sleep 0.25; done; return 1; }
check "booting: the panel up before the restore has made a pane, a LOADING box is up" "wait_bl '▓ LOADING ▓' && ! bls | grep -c 'cl-boot' >/dev/null"
boot_tm set-option -g @revive-restored 1
boot_tm set-option -g @revive-restoring 1
for n in 1 2 3; do
	boot_tm new-window -d -n "cl-boot$n" -e HOME="$B/home" "$T/bin/claude -c 'sleep 300; :'"
	boot_tm set-option -p -t "main:cl-boot$n" @agent "cl-boot$n"
done
check "the restore's agents up, their records not written yet: still up, the bar counting them" "wait_bl ' 0/4  ║' && bls | grep -c '▓ LOADING ▓' >/dev/null"
boot_tm set-option -gu @revive-restoring
boot_tm set-option -g @revive-done 1
check "the restore done, no record with a status yet: still up" "wait_bl ' 0/3  ║' && bls | grep -c '▓ LOADING ▓' >/dev/null"
brec() {
	local p
	p=$(boot_tm display -p -t "main:cl-boot$1" '#{pane_pid}')
	printf '{"pid":%s,"sessionId":"s-boot%s","status":"idle","statusUpdatedAt":%s000}\n' "$p" "$1" "$(date +%s)" >"$B/home/.claude/sessions/$p.json"
}
brec 1; brec 2
check "two of the three with a status: still up, at 2/3" "wait_bl ' 2/3  ║' && bls | grep -c '▓ LOADING ▓' >/dev/null"
brec 3
check "the last one too: it goes by itself" "for _ in \$(seq 1 40); do bls | grep -c '▓ LOADING ▓' >/dev/null || break; sleep 0.25; done; ! bls | grep -c '▓ LOADING ▓' >/dev/null && bls | grep -c 'cl-boot3' >/dev/null"
boot_tm set-option -g @revive-restoring 1
sleep 2.5
check "and it doesn't come back, not even for another restore" "! bls | grep -c '▓ LOADING ▓' >/dev/null"
boot_tm kill-server
for _ in $(seq 1 20); do boot_tm has-session 2>/dev/null || break; sleep 0.1; done
# A tmux 20 s old that no restore has marked (tmux-revive isn't loaded): none is coming, no box.
boot_tm new-session -d -s main -x 120 -y 40 "$(bpanel "REVIVE_PANEL_NOW=$(($(date +%s) + 20))")"
check "tmux 20 s old, no restore under way and no agent starting: no box" "wait_bl 'PANES' && sleep 2 && bls | grep -c 'PANES' >/dev/null && ! bls | grep -c '▓ LOADING ▓' >/dev/null"
boot_tm kill-server
for w in cl-typed cl-msg cl-old cl-back cl-back5 cl-asks cl-told cl-held cl-oldask; do far_tm kill-window -t far:$w; done
# Their CPU and context left, drawn as this computer's own are. A busy pane there; a Claude
# Code whose record names its transcript; and three with no record to be found, as over a
# link's ssh: one whose config folder is in its own environment and whose session is the
# folder it holds open under the temporary claude-UID/, one found from its working folder
# alone, and one sharing that folder with another, which can't be told apart and shows a dash.
turn() { printf '{"type":"assistant","message":{"model":"claude-haiku-4-5","usage":{"input_tokens":%s}}}\n' "$1"; }
far_tm new-window -d -t far -n spin "bash --norc -c 'while :; do :; done'"
far_tm set-option -p -t far:spin @agent far-spin
mkdir -p "$T/rhome/.claude/projects/-w"
turn 100000 >"$T/rhome/.claude/projects/-w/s-cl-idle.jsonl" # cl-idle's record names s-cl-idle: 50% left
fsid=0b1e2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d
mkdir -p "$T/tmpc/claude-1000/-x/$fsid/tasks" "$T/rcfg/projects/-x" "$T/cwd-one" "$T/cwd-two"
: >"$T/tmpc/claude-1000/-x/$fsid/tasks/t"
turn 150000 >"$T/rcfg/projects/-x/$fsid.jsonl" # 25% left
# Its config folder says which Claude account it is signed in to: ACCOUNT shows the address up
# to the @, cut to 12.
printf '{"oauthAccount":{"emailAddress":"fixture.account@example.com"}}\n' >"$T/rcfg/.claude.json"
far_tm new-window -d -t far -n cl-fd -e CLAUDE_CONFIG_DIR="$T/rcfg" "$T/bin/claude -c 'exec 3<$T/tmpc/claude-1000/-x/$fsid/tasks/t; sleep 300; :'"
far_tm set-option -p -t far:cl-fd @agent cl-fd
far_tm new-window -d -t far -n cl-cwd -c "$T/cwd-one" "$T/bin/claude -c 'sleep 300; :'"
far_tm set-option -p -t far:cl-cwd @agent cl-cwd
far_tm new-window -d -t far -n cl-two -c "$T/cwd-two" "$T/bin/claude -c 'sleep 300; :'"
far_tm new-window -d -t far -n cl-two2 -c "$T/cwd-two" "$T/bin/claude -c 'sleep 300; :'"
far_tm set-option -p -t far:cl-two @agent cl-two
# One running as another user (root's tmux, su - USER in a pane): its record is in its own
# home, which its environment names, not the panel's.
far_tm new-window -d -t far -n cl-env -e HOME="$T/ehome" "$T/bin/claude -c 'sleep 300; :'"
far_tm set-option -p -t far:cl-env @agent cl-env
mkdir -p "$T/ehome/.claude/sessions" "$T/ehome/.claude/projects/-e"
printf '{"pid":%s,"sessionId":"s-cl-env","status":"idle"}\n' "$(far_tm display -p -t far:cl-env '#{pane_pid}')" >"$T/ehome/.claude/sessions/$(far_tm display -p -t far:cl-env '#{pane_pid}').json"
turn 40000 >"$T/ehome/.claude/projects/-e/s-cl-env.jsonl" # 80% left
# Its user says where those files are, so none reached through a symbolic link is read: not its
# record (cl-lrec), nor its transcript (cl-ltr).
for w in cl-lrec cl-ltr; do
	far_tm new-window -d -t far -n $w -e HOME="$T/$w" "$T/bin/claude -c 'sleep 300; :'"
	far_tm set-option -p -t far:$w @agent $w
	mkdir -p "$T/$w/.claude/sessions" "$T/$w/.claude/projects/-e" "$T/$w-real"
	printf '{"pid":%s,"sessionId":"s-%s","status":"idle"}\n' "$(far_tm display -p -t far:$w '#{pane_pid}')" $w >"$T/$w-real/rec.json"
	turn 40000 >"$T/$w-real/tr.jsonl"
done
ln -s "$T/cl-lrec-real/rec.json" "$T/cl-lrec/.claude/sessions/$(far_tm display -p -t far:cl-lrec '#{pane_pid}').json"
cp "$T/cl-lrec-real/tr.jsonl" "$T/cl-lrec/.claude/projects/-e/s-cl-lrec.jsonl"
cp "$T/cl-ltr-real/rec.json" "$T/cl-ltr/.claude/sessions/$(far_tm display -p -t far:cl-ltr '#{pane_pid}').json"
ln -s "$T/cl-ltr-real/tr.jsonl" "$T/cl-ltr/.claude/projects/-e/s-cl-ltr.jsonl"
sleep 1.1 # transcripts written after their Claude Code started
slug=${T//[^A-Za-z0-9]/-}
mkdir -p "$T/rhome/.claude/projects/$slug-cwd-one" "$T/rhome/.claude/projects/$slug-cwd-two"
turn 20000 >"$T/rhome/.claude/projects/$slug-cwd-one/a.jsonl" # 90% left
turn 20000 >"$T/rhome/.claude/projects/$slug-cwd-two/b.jsonl"
rm -f "$st/panel/ticks" # no earlier ask to measure from: two looks
rows=$(REVIVE_SOCKET=$rsock REVIVE_DIR=$T/remote-data HOME=$T/rhome bash "$ROOT/scripts/panel.sh" --rows)
rcpu() { awk -F $'\x1f' -v n="$2" '$3 == n {print $8}' <<<"$1"; }
rctx() { grep -B1 $'\x1f'"$2"$'\x1f' <<<"$1" | sed -n 's/^#ctx %[0-9]* \([0-9]*\)$/\1/p'; }
check "--rows there: a busy pane's CPU, from two looks ($(rcpu "$rows" far-spin)%)" "(( \$(rcpu \"\$rows\" far-spin) >= 10 ))"
check "--rows there: context left from a record's transcript ($(rctx "$rows" cl-idle))" "[[ \$(rctx \"\$rows\" cl-idle) == 50 ]]"
check "--rows there: with no record, from its config folder and the session folder it holds open ($(rctx "$rows" cl-fd))" "[[ \$(rctx \"\$rows\" cl-fd) == 25 ]]"
check "--rows there: the account its config folder names, cut to 12, on a line before its row" "grep -B4 $'\x1fcl-fd\x1f' <<<\"\$rows\" | grep -Ecx '#acct %[0-9]+ fixture.acco' >/dev/null && [[ \$(grep -c '^#acct .* fixture\.acco\$' <<<\"\$rows\") == 1 ]]"
check "--rows there: one running as another user, from the record in its own home ($(rctx "$rows" cl-env))" "[[ \$(rctx \"\$rows\" cl-env) == 80 ]] && grep -q $'\x1fcl-env\x1fclaude\x1fwaiting\x1f' <<<\"\$rows\""
check "--rows there: not through a symbolic link, to its record or its transcript" "[[ -z \$(rctx \"\$rows\" cl-lrec) && -z \$(rctx \"\$rows\" cl-ltr) ]] && grep -q $'\x1fcl-ltr\x1fclaude\x1fwaiting\x1f' <<<\"\$rows\""
far_tm kill-window -t far:cl-env; far_tm kill-window -t far:cl-lrec; far_tm kill-window -t far:cl-ltr
check "--rows there: with no record, from its working folder ($(rctx "$rows" cl-cwd))" "[[ \$(rctx \"\$rows\" cl-cwd) == 90 ]]"
check "--rows there: not from a working folder another Claude Code shares" "[[ -z \$(rctx \"\$rows\" cl-two) ]] && grep -q $'\x1fcl-two\x1f' <<<\"\$rows\""
# A Claude Code that reports its own context left from its hook (claude-hook.sh ctx, through
# agent-say _ctx): taken even when its record and transcript can't be read, as when the panel
# there runs as another user than the agent. A report gone stale is not.
mkdir -p "$T/hooktr" "$T/cwd-hook"
turn 60000 >"$T/hooktr/s-hook.jsonl" # 70% left
printf '#!/bin/bash\nprintf %s %q | bash %q ctx\ntouch %q\n' "'%s\n'" \
	"{\"session_id\":\"s-hook\",\"transcript_path\":\"$T/hooktr/s-hook.jsonl\",\"hook_event_name\":\"Stop\"}" \
	"$ROOT/scripts/claude-hook.sh" "$T/ctxhook-ran" >"$T/hook-run.sh"
far_tm new-window -d -t far -n cl-hook -c "$T/cwd-hook" "$T/bin/claude -c 'sleep 0.3; bash $T/hook-run.sh; sleep 300; :'"
far_tm set-option -p -t far:cl-hook @agent cl-hook
hpane=$(far_tm display -p -t far:cl-hook '#{pane_id}') hpid=$(far_tm display -p -t far:cl-hook '#{pane_pid}')
for _ in $(seq 50); do [[ -f $T/ctxhook-ran ]] && break; sleep 0.1; done
cf=$AGENT_SAY_MAILBOX
cf=${cf%/*}/ctx/${hpane#%}
check "the ctx hook keeps its pane's context left through agent-say ($(cat "$cf" 2>/dev/null))" "read -r a b c d e <$cf && [[ \$a == $hpane && \$b == s-hook && \$c == 70 && \$e == $hpid ]] && (( \$(date +%s) - d < 60 ))"
chmod 000 "$T/hooktr/s-hook.jsonl"
rows=$(REVIVE_SOCKET=$rsock REVIVE_DIR=$T/remote-data HOME=$T/rhome bash "$ROOT/scripts/panel.sh" --rows)
check "--rows there: context left as its hook reported it, with its transcript unreadable ($(rctx "$rows" cl-hook))" "[[ \$(rctx \"\$rows\" cl-hook) == 70 ]]"
printf '%s s-hook 70 %s %s\n' "$hpane" $(($(date +%s) - 3600)) "$hpid" >"$cf"
rows=$(REVIVE_SOCKET=$rsock REVIVE_DIR=$T/remote-data HOME=$T/rhome bash "$ROOT/scripts/panel.sh" --rows)
check "--rows there: a report an hour old is not used" "[[ -z \$(rctx \"\$rows\" cl-hook) ]] && grep -q $'\x1fcl-hook\x1f' <<<\"\$rows\""
printf '%s s-hook 70 %s 1\n' "$hpane" "$(date +%s)" >"$cf"
rows=$(REVIVE_SOCKET=$rsock REVIVE_DIR=$T/remote-data HOME=$T/rhome bash "$ROOT/scripts/panel.sh" --rows)
check "--rows there: nor one from another process than the pane's Claude Code" "[[ -z \$(rctx \"\$rows\" cl-hook) ]]"
far_tm kill-window -t far:cl-hook
# Whose each pane is: --rows says, on a line before its row, the user its agent (or the program
# in it) runs as, and whether that user has tmux-revive there: owner (the tmux owner's own), the
# version that user's install recorded (agent-say _user-installed), or -. Other users stand in as
# a ps that gives a pane's process another uid (uid 0, and one named deploy by a getent).
mkdir -p "$T/uidps"
: >"$T/uidmap"
{
	printf '#!/bin/bash\n[[ $* == *uid=* ]] || exec %q "$@"\n' "$(command -v ps)"
	printf '%q "$@" | awk -v m=%q '\''BEGIN { while ((getline l < m) > 0) { split(l, a, " "); u[a[1]] = a[2] } } ($1 in u) { $3 = u[$1] } 1'\''\n' "$(command -v ps)" "$T/uidmap"
} >"$T/uidps/ps"
DEPLOY_UID=$((UID + 4243)) JARVIS_UID=$((UID + 4244))
{
	printf '#!/bin/sh\n[ "$1" = passwd ] && [ "$2" = %s ] && { echo "deploy:x:%s:%s::/home/deploy:/bin/sh"; exit 0; }\n' "$DEPLOY_UID" "$DEPLOY_UID" "$DEPLOY_UID"
	printf '[ "$1" = passwd ] && [ "$2" = %s ] && { echo "jarvis:x:%s:%s::%s:/bin/sh"; exit 0; }\nexec %q "$@"\n' "$JARVIS_UID" "$JARVIS_UID" "$JARVIS_UID" "$T/jvhome" "$(command -v getent)"
} >"$T/uidps/getent"
chmod +x "$T/uidps/ps" "$T/uidps/getent"
far_tm new-window -d -t far -n as-root "sleep 300"
far_tm new-window -d -t far -n as-deploy "sleep 300"
far_tm new-window -d -t far -n as-jarvis "sleep 300"
far_tm set-option -p -t far:as-root @agent as-root
far_tm set-option -p -t far:as-deploy @agent as-deploy
far_tm set-option -p -t far:as-jarvis @agent as-jarvis
printf '%s 0\n%s %s\n%s %s\n' "$(far_tm display -p -t far:as-root '#{pane_pid}')" "$(far_tm display -p -t far:as-deploy '#{pane_pid}')" "$DEPLOY_UID" \
	"$(far_tm display -p -t far:as-jarvis '#{pane_pid}')" "$JARVIS_UID" >"$T/uidmap"
rid() { far_tm display -p -t "far:$1" '#{pane_id}'; }
mkdir -p "$T/rst2/agent-say/users" "$T/jvhome/.local/share/tmux-revive/app"
echo 1.0.9 >"$T/rst2/agent-say/users/deploy"
# jarvis's own install, which can be read here (as root can): that, over what it once recorded.
echo 1.3.0 >"$T/jvhome/.local/share/tmux-revive/app/VERSION"
echo 1.0.1 >"$T/rst2/agent-say/users/jarvis"
urows() { PATH="$T/uidps:$PATH" AGENT_SAY_MAILBOX=$T/rst2/agent-say/mailbox.md REVIVE_SOCKET=$rsock REVIVE_DIR=$T/remote-data HOME=$T/rhome bash "$ROOT/scripts/panel.sh" --rows; }
rows=$(urows)
check "--rows says whose tmux it is" "grep -qx '#owner $(id -un)' <<<\"\$rows\""
check "--rows: a pane running as another user with no tmux-revive: its user, and -" "grep -qx \"#user $(rid as-root) root -\" <<<\"\$rows\""
check "--rows: one whose user recorded a version: that version" "grep -qx \"#user $(rid as-deploy) deploy 1.0.9\" <<<\"\$rows\""
check "--rows: one whose own install can be read: its version, read there" "grep -qx \"#user $(rid as-jarvis) jarvis 1.3.0\" <<<\"\$rows\""
check "--rows: the owner's own: owner" "grep -qx \"#user $(rid 0.1) $(id -un) owner\" <<<\"\$rows\""
check "--rows: the line comes before its row, and a context line still sits right above the row" "grep -A1 \"^#user $(rid as-deploy) \" <<<\"\$rows\" | grep -c $'\x1fas-deploy\x1f' >/dev/null"
far_tm kill-window -t far:as-root; far_tm kill-window -t far:as-deploy; far_tm kill-window -t far:as-jarvis
# Your shell in a git repo on a branch, sudo in it, root's program
# in front. tmux can't read root's folder, so it gives your shell's instead: FOLDER and GIT
# must not show your shell's folder and branch on root's pane. Root's program here: ssh-agent,
# whose folder can't be read either (it makes itself undumpable), so tmux falls back to the
# shell's just as it does for sudo; the ps gives it uid 0. And a pane where root's program
# isn't the one in front (no job control): its folder read, as a panel run as root reads it.
mkdir -p "$T/su-repo" "$T/root-dir"
git -C "$T/su-repo" init -q && git -C "$T/su-repo" checkout -q -b fix/coupon-every-x-all-categories &&
	git -C "$T/su-repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m x
SU_PIDS=()
su_pane() { # su_pane TMUX WINDOW AGENT [unread|read]: your shell in su-repo, root's program in root-dir
	local p a=""
	if [[ ${4:-unread} == unread ]]; then
		"$1" new-window -d -t "${2%%:*}" -n "${2#*:}" -c "$T/su-repo" "bash --norc --noprofile -i"
		"$1" send-keys -t "$2" "(cd '$T/root-dir' && exec ssh-agent -D -a '$T/$3.sock')" Enter
	else
		"$1" new-window -d -t "${2%%:*}" -n "${2#*:}" -c "$T/su-repo" "bash -c '(cd \"$T/root-dir\" && exec sleep 300); :'"
	fi
	"$1" set-option -p -t "$2" @agent "$3"
	p=$("$1" display -p -t "$2" '#{pane_pid}')
	for _ in $(seq 1 50); do a=$(pgrep -P "$p" -x "$([[ ${4:-unread} == unread ]] && echo ssh-agent || echo sleep)") && break; sleep 0.1; done
	[[ -n $a ]] && echo "$a 0" >>"$T/uidmap" && SU_PIDS+=("$a")
}
su_gone() { # su_gone TMUX WINDOW...: those windows closed, their programs gone, their uids forgotten
	local t=$1 w p
	shift
	for w; do "$t" kill-window -t "$w"; done
	for p in ${SU_PIDS[@]+"${SU_PIDS[@]}"}; do kill "$p" 2>/dev/null; grep -v "^$p " "$T/uidmap" >"$T/uidmap.n"; mv "$T/uidmap.n" "$T/uidmap"; done
	SU_PIDS=()
}
# FOLDER|GIT of a --rows row, by its name.
rdir() { grep $'\x1f'"$2"$'\x1f' <<<"$1" | head -1 | awk -F'\x1f' '{print $6 "|" $7}'; }
if command -v ssh-agent >/dev/null; then
	su_pane far_tm far:su-root su-root
	su_pane far_tm far:su-read su-read read
	rows=$(urows)
	check "--rows: root's program in your shell after sudo: root, and not your shell's folder or branch ($(rdir "$rows" su-root))" "grep -qx \"#user $(rid su-root) root -\" <<<\"\$rows\" && [[ \$(rdir \"\$rows\" su-root) == '|' ]]"
	check "--rows: root's program whose folder can be read: that folder, not your shell's ($(rdir "$rows" su-read))" "grep -qx \"#user $(rid su-read) root -\" <<<\"\$rows\" && [[ \$(rdir \"\$rows\" su-read) == 'root-dir|' ]]"
	su_gone far_tm far:su-root far:su-read
else
	echo "  skipped: --rows on a pane after sudo (no ssh-agent to stand in for root's program)"
fi
# Asked again a little later, it measures since the last ask, kept over there, in one look.
sleep 1.2
rows=$(REVIVE_SOCKET=$rsock REVIVE_DIR=$T/remote-data HOME=$T/rhome bash "$ROOT/scripts/panel.sh" --rows)
check "--rows asked again measures since the last ask, kept there ($(rcpu "$rows" far-spin)%)" "(( \$(rcpu \"\$rows\" far-spin) >= 10 )) && grep -q '^%[0-9]*:[0-9]* [0-9]*\$' $st/panel/ticks && [[ \$(stat -c %a $st/panel/ticks) == 600 ]]"
rm -f "$st/panel/far.example.rows"
for c in 80 120 160 200; do
	out=$(tm run-shell "AGENT_SAY_SSH=$T/fakessh COLUMNS=$c LINES=90 REVIVE_PANEL_PEEK=0 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
	((c >= 160)) && check "at $c columns a linked Claude Code shows its account under ACCOUNT, after USER" "grep -q ' NAME *USER *ACCOUNT *VER ' <<<\"\$out\" && grep -q 'cl-fd *[^ ]* *fixture\.acco *' <<<\"\$out\""
	check "at $c columns a linked busy pane shows its CPU, a linked Claude Code its CTX LEFT, rows exactly $c wide" "grep 'far-spin ' <<<\"\$out\" | grep -c '[░▒▓█][░▒▓█·]* *[1-9][0-9]*%' >/dev/null && grep -q 'cl-idle .*M  [█▓▒░·]\{5\}  50% ║\$' <<<\"\$out\" && grep -q 'cl-fd .* 25% ║\$' <<<\"\$out\" && grep -q 'cl-cwd .* 90% ║\$' <<<\"\$out\" && grep -q 'cl-two .*·····    – ║\$' <<<\"\$out\" && [[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '$c ' ]]"
done
# Rows in the older form (no version, no context lines) still draw their CPU and memory.
printf '%%5\x1f0:1.0\x1fold-cl\x1fclaude\x1fwaiting\x1fw\x1fmain\x1f42\x1f2097152\x1f1\n' >"$T/oldrows"
printf '#!/bin/sh\ncat %s\n' "$T/oldrows" >"$T/oldrowssh"; chmod +x "$T/oldrowssh"
rm -f "$st/panel/far.example.rows"
out=$(tm run-shell "AGENT_SAY_SSH=$T/oldrowssh COLUMNS=120 LINES=50 REVIVE_PANEL_PEEK=0 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "an older row still draws: its CPU meter, percent and memory, a dash for context" "grep -q 'old-cl .*██░··   42%    2.0G  ·····    – ║\$' <<<\"\$out\""
# An account line from a linked computer is taken only as a name of up to 12 letters, digits
# and ._+-; any other is skipped, and its row still draws.
{
	printf '#acct %%5 ok.name+1\n%%5\x1f0:1.0\x1facct-ok\x1fclaude\x1fwaiting\x1fw\x1fmain\x1f1\x1f1024\x1f1\n'
	printf '#acct %%6 bad;name\n%%6\x1f0:2.0\x1facct-bad\x1fclaude\x1fwaiting\x1fw\x1fmain\x1f1\x1f1024\x1f1\n'
	printf '#acct %%7 thirteenchars\n%%7\x1f0:3.0\x1facct-long\x1fclaude\x1fwaiting\x1fw\x1fmain\x1f1\x1f1024\x1f1\n'
} >"$T/oldrows"
rm -f "$st/panel/far.example.rows"
out=$(tm run-shell "AGENT_SAY_SSH=$T/oldrowssh COLUMNS=200 LINES=50 REVIVE_PANEL_PEEK=0 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "a linked computer's account line shows in ACCOUNT; one with other characters, or too long, does not" "grep -q 'acct-ok .* ok\.name+1 ' <<<\"\$out\" && ! grep -q 'bad;name\|thirteenchar' <<<\"\$out\" && grep -q 'acct-bad ' <<<\"\$out\" && grep -q 'acct-long ' <<<\"\$out\""
rm -f "$st/panel/far.example.rows"
# A linked pane at its usage limit (a #limit line before its row: the seconds until it lifts, -
# when not known, and 1 when its plan changed since): shown in this computer's time. A row
# without one, as an older panel sends, as before.
{
	printf '#owner tester\n'
	printf '#limit %%5 7200 0\n%%5\x1f0:1.0\x1flim-far\x1fcodex\x1fwaiting\x1fw\x1fmain\x1f1\x1f1024\x1f1\n'
	printf '#limit %%6 0 0\n%%6\x1f0:2.0\x1flim-past\x1fclaude\x1fwaiting\x1fw\x1fmain\x1f1\x1f1024\x1f1\n'
	printf '#limit %%7 - 1\n%%7\x1f0:3.0\x1flim-plan\x1fclaude\x1fwaiting\x1fw\x1fmain\x1f1\x1f1024\x1f1\n'
	printf '#limit %%8 x 0\n%%8\x1f0:4.0\x1flim-bad\x1fclaude\x1fwaiting\x1fw\x1fmain\x1f1\x1f1024\x1f1\n'
	printf '%%9\x1f0:5.0\x1flim-none\x1fclaude\x1fwaiting\x1fw\x1fmain\x1f1\x1f1024\x1f1\n'
} >"$T/oldrows"
lim=$(($(date +%s) + 7200))
out=$(tm run-shell "AGENT_SAY_SSH=$T/oldrowssh COLUMNS=160 LINES=50 REVIVE_PANEL_PEEK=0 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "a linked pane at its limit: LIMIT and when it lifts here" "grep -q 'lim-far .*◷ ' <<<\"\$out\" && grep -qE \"\$(limre \$lim)\" <<<\"\$out\""
check "its limit lifted there: READY TO RESUME; its plan changed: READY · NEW PLAN" "grep -q 'lim-past .*◆ READY TO RESUME' <<<\"\$out\" && grep -q 'lim-plan .*◆ READY · NEW PLAN' <<<\"\$out\""
check "a #limit line out of form, or none (an older panel): its row as before" "grep -q 'lim-bad .*--- ' <<<\"\$out\" && grep -q 'lim-none .*--- ' <<<\"\$out\" && ! grep -q 'lim-bad .*◷\|lim-none .*◷' <<<\"\$out\""
check "ready to resume needs you: its computer's heading counts the two" "grep -q 'FAR.EXAMPLE .* 2 needs you' <<<\"\$out\""
rm -f "$st/panel/far.example.rows"
for w in cl-none cl-busy cl-idle cl-ask spin cl-fd cl-cwd cl-two cl-two2; do far_tm kill-window -t far:$w; done
rm -rf "$T/rhome/.claude" "$st/panel/far.example.rows"*
farsel() { tm run-shell "AGENT_SAY_SSH=$1 REVIVE_PANEL_SEL=$2 COLUMNS=140 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once"; }
peekbox() { sed -n '/PEEK · /,/ART · \|MESSAGES/p'; }
out=$(farsel "$T/fakessh" far-sh@far.example | plain)
check "the peek at a linked computer's pane shows its screen" "peekbox <<<\"\$out\" | grep -c '^║ *│ far-marker-42' >/dev/null"
rm -f "$st/panel/far.example.peek-"*
out=$(farsel "$T/oldssh" far-sh@far.example | plain)
check "a tmux-revive there too old to peek says so" "grep -q 'far-sh' <<<\"\$out\" && peekbox <<<\"\$out\" | grep -cF 'on far.example: no peek (update tmux-revive there)' >/dev/null"
rm -f "$st/panel/far.example.rows"
out=$(farsel "$T/deadssh" far-top@far.example | plain)
check "and an unreachable one has no peek either" "peekbox <<<\"\$out\" | grep -cF 'on far.example: no peek' >/dev/null"
# Versions: a linked computer's rows say its version, which its owner's panes show in VER, in the
# warn colour when it's older than this one's. The headings say no version.
echo 1.1.0 >"$T/remote-version"; echo 1.2.0 >"$T/local-version"
farv() { rm -f "$st/panel/far.example.rows"*; tm run-shell "AGENT_SAY_SSH=$1 REVIVE_VERSION_FILE=$T/${2:-local-version} COLUMNS=140 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once"; }
me=$(id -un)
raw=$(farv "$T/fakessh") out=$(plain <<<"$raw")
check "a linked computer's panes show their user, and its version in VER, older in the warn colour" "grep -c 'far-top *$me *1\.1\.0 *top' <<<\"\$out\" >/dev/null && grep -cF $'\\e[93m1.1.0' <<<\"\$raw\" >/dev/null"
check "this computer's own panes show this one's version" "grep -c ' $me *1\.2\.0 *bash' <<<\"\$out\" >/dev/null"
check "the headings say no version" "grep -c 'FAR.EXAMPLE · linked · [0-9]* panes\{0,1\} *║' <<<\"\$out\" >/dev/null && grep -c 'this computer *║' <<<\"\$out\" >/dev/null && ! grep -c 'out of date' <<<\"\$out\" >/dev/null"
echo 1.2.0 >"$T/remote-version"
raw=$(farv "$T/fakessh")
check "the same version isn't in the warn colour" "grep -cF $'\\e[90m1.2.0' <<<\"\$raw\" >/dev/null && ! grep -cF $'\\e[93m1.2.0' <<<\"\$raw\" >/dev/null"
echo 1.1.0 >"$T/remote-version"
raw=$(farv "$T/fakessh" no-such-file)
check "with this computer's version unknown, none is in the warn colour" "grep -cF $'\\e[90m1.1.0' <<<\"\$raw\" >/dev/null && ! grep -cF $'\\e[93m1.1.0' <<<\"\$raw\" >/dev/null"
# G, live. All that waits, here and on linked computers, is a section of its own at the top,
# under WAITING whichever row is selected, the selected session's first. Then the panel's
# selected row (NAME@HOST, as its grant state reads it): its approvals and declines, under
# headings that name it, in green; everyone else's after, as others. One with under a minute
# left isn't listed, nor counted in MESSAGES; one that gets there while the box is open goes,
# and the highlight stays on the same one.
gnow=$(date +%s)
tm new-window -d -t work -n gn "sleep 900"; tm set -p -t work:gn @agent gsel
printf 'allow s:x1@far.invalid s:y1@near.invalid ann@far.invalid bob@near.invalid %s\nallow s:g1@near.invalid s:g2@far.invalid gsel@near.invalid cat@far.invalid %s\ndeny s:g3@far.invalid s:g4@near.invalid dan@far.invalid gsel@near.invalid %s\nallow s:f1@far.example s:f2@near.invalid far-top@far.example eve@near.invalid %s\nallow s:z1@far.invalid s:z2@near.invalid old@far.invalid gsel@near.invalid %s\n' "$gnow" "$gnow" "$gnow" "$gnow" $((gnow - 86400 + 30)) >"$st/grants"
tm new-window -d -t work -n grp "env AGENT_SAY_SSH=$T/fakessh AGENT_SAY_HOST=near.invalid REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
sgscr() { tm capture-pane -p ${1:+"$1"} -t work:grp; }
sgwait() { for _ in $(seq 1 "${2:-30}"); do sgscr | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
sggone() { for _ in $(seq 1 "${2:-30}"); do sgscr | grep -cF -- "$1" >/dev/null || return 0; sleep 0.2; done; return 1; }
sgkey() { tm send-keys -t work:grp "$@"; sleep 0.4; }
sgto() { for _ in $(seq 1 40); do sgscr | grep -cF "▶ $1" >/dev/null && return 0; tm send-keys -t work:grp Down; sleep 0.3; done; return 1; }
sgwait 'C O N T R O L' >/dev/null
check "G: one with 30 s left isn't counted in MESSAGES: 3 approved, not 4" "sgwait '✓ 3 approved · [G] to see' && ! sgscr | grep -cF '✓ 4 approved' >/dev/null"
check "G: the selected row is the session named gsel here" "sgto gsel"
# Waiting: another session's here, gsel's own, and one on far.example (its link works).
gw1=5555555555555555aaaaaaaaaaaaaaaa gw2=6666666666666666bbbbbbbbbbbbbbbb
intro $gw1 kim@far.invalid lou@near.invalid 'may kim ask lou?'
intro $gw2 gsel@near.invalid nia@far.invalid 'may gsel ask nia?'
printf '%s\tzed@far-self\tamy@far-self\t1\t%s\n' 7777777777777777cccccccccccccccc "$gnow" >"$st/links/far.example/intros"
# One with 75 s left: under a minute 15 s from now, while the box is open.
sed -i "1i allow s:l1@near.invalid s:l2@far.invalid gsel@near.invalid fay@far.invalid $(($(date +%s) - 86400 + 75))" "$st/grants"
sgkey g
check "G: all that waits on top under WAITING, gsel's first, then the far.example one with it" "sgwait 'WAITING' && sgwait '1  gsel@near.invalid → nia@far.invalid' && sgwait '2  kim@far.invalid → lou@near.invalid' && sgwait '3  zed → amy  on far.example' && ! sgscr | grep -cF 'WAITING ·' >/dev/null"
check "G: under it, the selected session's, its headings naming it, then the others" "sgwait 'APPROVED · gsel@near.invalid, the session you selected' && sgwait '4  gsel@near.invalid → fay@far.invalid · 0h 1m left' && sgwait '5  gsel@near.invalid → cat@far.invalid' && sgwait 'DECLINED · gsel@near.invalid, the session you selected' && sgwait '6  dan@far.invalid → gsel@near.invalid' && sgwait 'APPROVED · others' && sgwait '7  ann@far.invalid → bob@near.invalid' && sgwait '8  far-top@far.example → eve@near.invalid' && sgwait '9  Remove all grants and denies' && sgscr | awk '/WAITING/ && !w {w = NR} /session you selected/ && !s {s = NR} /· others/ {o = NR} END {exit !(w && s > w && o > s)}'"
check "G: one with 30 s left isn't listed (it would read 0h 0m)" "! sgscr | grep -cE 'old@far.invalid|0h 0m left' >/dev/null"
check "G: the selected session's approvals and declines are green; WAITING above them and the others not" "sgscr -e | grep -cF $'\\e[92mAPPROVED · gsel@near.invalid, the session you selected' >/dev/null && sgscr -e | grep -cF $'\\e[92mgsel@near.invalid → cat@far.invalid' >/dev/null && sgscr -e | grep -cF $'\\e[96mWAITING' >/dev/null && sgscr -e | grep -cF $'\\e[97mkim@far.invalid → lou' >/dev/null && sgscr -e | grep -cF $'\\e[96mAPPROVED · others' >/dev/null && sgscr -e | grep -cF $'\\e[97mann@far.invalid → bob' >/dev/null"
sgkey Down Down Down Down
check "G: the fifth one highlighted" "sgwait '▶ 5  gsel@near.invalid → cat@far.invalid'"
check "G: the one under a minute from lapsing goes while the box is open, and the highlight stays on the same grant" "sggone 'fay@far.invalid' 150 && sgwait '▶ 4  gsel@near.invalid → cat@far.invalid' && sgwait '7  far-top@far.example → eve@near.invalid' && sgwait '8  Remove all grants and denies'"
check "G: and after it, still green from the right line, under WAITING" "sgscr -e | grep -cF $'\\e[92mAPPROVED · gsel@near.invalid, the session you selected' >/dev/null && sgscr -e | grep -cF $'\\e[92mdan@far.invalid → gsel' >/dev/null && sgscr -e | grep -cF $'\\e[96mWAITING' >/dev/null && sgscr -e | grep -cF $'\\e[97mzed → amy' >/dev/null && sgscr -e | grep -cF $'\\e[96mAPPROVED · others' >/dev/null"
sgkey Enter
check "G: Enter then acts on that green grant" "sgwait 'gsel@near.invalid → cat@far.invalid · ' && sgwait '1  Refresh' && sgwait '2  Remove'"
sgkey 2
check "G: and Remove takes that one away, and only it" "sgwait 'removed: gsel@near.invalid → cat@far.invalid' && ! grep -q 'cat@far.invalid' $st/grants && grep -q 'dan@far.invalid' $st/grants && grep -q 'ann@far.invalid' $st/grants && grep -q 'far-top@far.example' $st/grants"
sgkey g; sgwait '2  kim@far.invalid → lou@near.invalid' >/dev/null; sgkey 2
check "G: picking a waiting row opens that one" "sgwait 'may kim ask lou?' && sgwait '2  Deny'"
sgkey 2
check "G: and Deny declines that one, and only it" "sgwait \"declined: kim@far.invalid and lou@near.invalid can't talk\" && [[ ! -e $st/intros/$gw1 && -e $st/intros/$gw2 ]] && grep -q '^deny .* kim@far.invalid lou@near.invalid ' $st/grants"
rm -rf "$st/intros/$gw2"
# A linked computer's selected row: far-top@far.example, as its approvals carry it, and one waiting
# there by its name on that computer.
printf '%s\tfar-top@far-self\tzed@far-self\t1\t%s\n' 7777777777777777cccccccccccccccc "$gnow" >"$st/links/far.example/intros"
check "G: a linked computer's row selected" "sgwait 'far-top' 50 && sgto far-top"
sgkey g
check "G: a linked computer's session: its waiting one on top under WAITING, then its approval, then the others" "sgwait '1  far-top → zed  on far.example' && ! sgscr | grep -cF 'WAITING ·' >/dev/null && sgwait 'APPROVED · far-top@far.example, the session you selected' && sgwait '2  far-top@far.example → eve@near.invalid' && sgwait 'APPROVED · others' && sgwait '3  ann@far.invalid → bob@near.invalid' && sgwait 'DECLINED · others' && sgwait '4  dan@far.invalid → gsel@near.invalid'"
sgkey 2; sgwait '2  Remove' >/dev/null; sgkey 2
check "G: picking its regrouped approval acts on that one" "sgwait 'removed: far-top@far.example → eve@near.invalid' && ! grep -q 'far-top@far.example' $st/grants && grep -q 'ann@far.invalid' $st/grants && grep -q 'dan@far.invalid' $st/grants"
sgkey g
check "G: a selected session with only a waiting one: it's first under WAITING, the headings below plain, nothing green" "sgwait '1  far-top → zed  on far.example' && sgwait 'APPROVED' && sgwait '2  ann@far.invalid → bob@near.invalid' && ! sgscr | grep -cE 'session you selected|· others' >/dev/null && sgscr -e | grep -cF $'\\e[96mAPPROVED' >/dev/null && ! sgscr -e | grep -cF $'\\e[92mann@far.invalid' >/dev/null && ! sgscr -e | grep -cF $'\\e[92mdan@far.invalid' >/dev/null"
sgkey Escape; sggone 'LINK AGENTS TOGETHER' >/dev/null
rm -f "$st/links/far.example/intros"
# No match: the selected row's name is on none of them: the list as it always was.
tm set -p -t work:gn @agent gnone
check "G: a selected session with none of them" "sgwait 'gnone' 50 && sgto gnone"
sgkey g
check "G: with no match, the list and headings as before: no group, no green" "sgwait 'LINK AGENTS TOGETHER' && sgwait '1  ann@far.invalid → bob@near.invalid' && sgwait 'DECLINED' && sgwait '2  dan@far.invalid → gsel@near.invalid' && ! sgscr | grep -cE 'session you selected|· others' >/dev/null && sgscr -e | grep -cF $'\\e[96mAPPROVED' >/dev/null && ! sgscr -e | grep -cF $'\\e[92mann@far.invalid' >/dev/null"
sgkey Escape; sggone 'LINK AGENTS TOGETHER' >/dev/null
# B, grouped as G is: what needs you (a login, a link paused or failing) on top under NEEDS
# YOU, whichever row is selected, the selected server's first; then the selected server's line,
# green, under a heading naming it (its pane's ssh, its pane on a linked computer, or its
# heading); then the rest under OTHERS; a blank line before Unlink all and other host….
# Nothing needs you and no server selected: the list as it always was, no headings.
check "B: nothing needs you, no server selected: no headings" "sgto gnone"
sgkey B
check "B: the list as before: no NEEDS YOU, OTHERS or selected server" "sgwait 'ATTACH SERVERS' && sgwait '1  far.example  · linked · link again' && sgwait '2  other host' && ! sgscr | grep -cE 'NEEDS YOU|OTHERS|server you selected' >/dev/null"
sgkey Escape; sggone 'ATTACH SERVERS' >/dev/null
mkdir -p "$st/links/x.invalid" "$st/links/slow.invalid"; touch "$st/links/x.invalid/on" "$st/links/x.invalid/login" "$st/links/slow.invalid/on" "$st/links/slow.invalid/paused"
echo "can't reach (connection timed out) · B to try again" >"$st/links/slow.invalid/error"
tm new-window -d -t work -n bs "bash -c 'exec -a \"ssh y.invalid\" sleep 300'"; tm set -p -t work:bs @agent bsel
tm new-window -d -t work -n bs2 "bash -c 'exec -a \"ssh slow.invalid\" sleep 300'"; tm set -p -t work:bs2 @agent bsl
sgwait 'bsel' 50 >/dev/null; sgwait 'bsl' 50 >/dev/null
bsorder() { sgscr | awk '/NEEDS YOU/ && !n {n = NR} /server you selected/ && !s {s = NR} /OTHERS/ && !o {o = NR} END {exit !(n && o > n && (!s || (s > n && o > s)))}'; }
check "B: a row with no server selected" "sgto gnone"
sgkey B
check "B: the login and the paused link on top under NEEDS YOU, the rest under OTHERS, nothing green" "sgwait 'NEEDS YOU' && sgwait '1  x.invalid  · needs login: type its password' && sgwait \"2  slow.invalid  · can't reach (connection timed out) · try again\" && sgwait 'OTHERS' && sgwait '3  y.invalid  · ssh in bsel' && sgwait '4  far.example  · linked · link again' && sgwait '5  Unlink all' && sgwait '6  other host' && ! sgscr | grep -cF 'server you selected' >/dev/null && bsorder"
check "B: Unlink all and other host… stand apart: the line above them is no host's" "sgscr | grep -B1 -E '[0-9]  Unlink all' | head -n 1 | grep -vcE '[0-9]  [a-z]' >/dev/null"
sgkey Escape; sggone 'ATTACH SERVERS' >/dev/null
check "B: far-top, a pane on far.example, selected" "sgto far-top"
sgkey B
check "B: far.example next, under a heading naming it, between NEEDS YOU and OTHERS" "sgwait 'far.example, the server you selected' && sgwait '1  x.invalid' && sgwait '2  slow.invalid' && sgwait '3  far.example  · linked · link again' && sgwait '4  y.invalid  · ssh in bsel' && bsorder"
check "B: its heading and line green; NEEDS YOU, OTHERS and the others not" "sgscr -e | grep -cF $'\\e[92mfar.example, the server you selected' >/dev/null && sgscr -e | grep -cF $'\\e[92mfar.example  · linked' >/dev/null && sgscr -e | grep -cF $'\\e[96mNEEDS YOU' >/dev/null && sgscr -e | grep -cF $'\\e[96mOTHERS' >/dev/null && sgscr -e | grep -cF $'\\e[97my.invalid' >/dev/null && sgscr -e | grep -cF $'\\e[97mx.invalid' >/dev/null"
sgkey 3
check "B: picking the green line acts on far.example" "sgwait 'LINK far.example AGAIN?'"
sgkey Escape; sgwait 'ATTACH SERVERS' >/dev/null; sgkey Escape; sggone 'ATTACH SERVERS' >/dev/null
sgkey f # far.example folded to its heading, which the selection moves to
check "B: far.example's heading selected" "sgwait '▶▒░ FAR.EXAMPLE' && ! sgscr | grep -cF '▶ far-top' >/dev/null"
sgkey B
check "B: with its heading selected, far.example is the server selected too" "sgwait 'far.example, the server you selected' && sgwait '3  far.example  · linked' && sgscr -e | grep -cF $'\\e[92mfar.example  · linked' >/dev/null"
sgkey Escape; sggone 'ATTACH SERVERS' >/dev/null
sgkey f; sgwait 'far-top' >/dev/null # and opened again
check "B: a pane with ssh open to y.invalid, not linked, selected" "sgto bsel"
sgkey B
check "B: y.invalid next, green, under a heading naming it; far.example under OTHERS" "sgwait 'y.invalid, the server you selected' && sgwait '3  y.invalid  · ssh in bsel' && sgwait '4  far.example  · linked' && sgscr -e | grep -cF $'\\e[92my.invalid  · ssh in bsel' >/dev/null && sgscr -e | grep -cF $'\\e[97mfar.example  · linked' >/dev/null && bsorder"
sgkey Escape; sggone 'ATTACH SERVERS' >/dev/null
check "B: a pane with ssh open to slow.invalid, its link paused, selected" "sgto bsl"
sgkey B
check "B: slow.invalid first under NEEDS YOU, once, with no green heading for it" "sgwait '1  slow.invalid  · ' && sgwait '2  x.invalid  · needs login' && [[ \$(sgscr | grep -c 'slow.invalid  · ') == 1 ]] && ! sgscr | grep -cF 'server you selected' >/dev/null"
sgkey u
check "B: U on it, under NEEDS YOU, unlinks slow.invalid, and only it" "for _ in \$(seq 1 50); do [[ -e $st/links/slow.invalid ]] || break; sleep 0.2; done; [[ ! -e $st/links/slow.invalid && -e $st/links/x.invalid/on && -e $st/links/far.example/on ]]"
sggone 'ATTACH SERVERS' >/dev/null
tm kill-window -t work:bs 2>/dev/null; tm kill-window -t work:bs2 2>/dev/null
rm -rf "$st/links/x.invalid" "$st/links/slow.invalid"
tm kill-window -t work:grp 2>/dev/null; tm kill-window -t work:gn 2>/dev/null
rm -rf "$st/grants" "$st/intros"
# One from before users (1.2.4): rows with no #owner or #user lines. Its rows show [U] in VER, in
# the warn colour, with no user, and U updates it over ssh, as it does every linked computer.
printf '#!/bin/bash\nif [[ ${!#} == *--rows ]]; then %q "$@" | grep -v "^#owner \\|^#user "; else exec %q "$@"; fi\n' "$T/fakessh" "$T/fakessh" >"$T/preuserssh"
chmod +x "$T/preuserssh"
rm -f "$st/panel/far.example.rows"*
raw=$(tm run-shell "AGENT_SAY_SSH=$T/preuserssh REVIVE_PANEL_SEL=far-top@far.example REVIVE_VERSION_FILE=$T/local-version COLUMNS=140 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once") out=$(plain <<<"$raw")
check "a linked computer from before users: its rows show [U] in VER, in the warn colour, no user" "grep -c '▶ far-top  *\[U\] *top' <<<\"\$out\" >/dev/null && grep -c 'far-sh  *\[U\] *bash' <<<\"\$out\" >/dev/null && grep -cF $'\\e[93m[U]' <<<\"\$raw\" >/dev/null"
check "and the bar offers U: update" "grep -F '[B]ridge' <<<\"\$out\" | grep -cF '[U]pdate' >/dev/null"
check "this computer's own panes don't show [U]" "grep -c ' $me *1\.2\.0 *bash' <<<\"\$out\" >/dev/null"
rm -f "$st/panel/far.example.rows"* "$T/update.cmd"
tm new-window -d -t work -n oldpanel "env AGENT_SAY_SSH=$T/preuserssh REVIVE_VERSION_FILE=$T/local-version REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
oscreen() { tm capture-pane -p -t work:oldpanel; }
wait_o() { for _ in $(seq 1 ${2:-60}); do oscreen | grep -c -- "$1" >/dev/null && return 0; sleep 0.25; done; return 1; }
wait_o 'far-top  *\[U\]' >/dev/null
tm send-keys -t work:oldpanel u
check "U updates it over ssh, with no [I]: its users aren't known" "wait_o 'far.example  *1\.2\.0 → 9\.9\.9' && [[ -e $T/update.cmd ]] && ! oscreen | grep -c '\[I\]' >/dev/null"
tm send-keys -t work:oldpanel Escape; sleep 0.5
tm send-keys -t work:oldpanel q
tm kill-window -t work:oldpanel 2>/dev/null
rm -f "$st/panel/far.example.rows"*
out=$(farv "$T/norowssh" | plain)
check "one that answers no rows shows its names, with no user or version" "grep -c 'FAR.EXAMPLE · linked · [0-9]* panes\{0,1\} *║' <<<\"\$out\" >/dev/null && grep -c 'far-two *◌ linked' <<<\"\$out\" >/dev/null"
# Its pane names alone carry no window.pane: those rows are counted instead.
check "and its names-only rows are numbered by their count" "grep -q '║ \[[1-9]\] *far-two ' <<<\"\$out\" && ! grep -q '\[[0-9]*\.[0-9]*\] *far-two' <<<\"\$out\""
out=$(farv "$T/deadssh" | plain)
check "one that can't be reached still has its heading" "grep -c 'FAR.EXAMPLE · linked · [0-9]* panes\{0,1\} *║' <<<\"\$out\" >/dev/null"
# Its link not working, whatever the reason (here stopped on a failure, its error as agent-say
# writes it): not connected and [B]ridge, on its heading and in LINKS, never the error itself;
# its panes still listed, as last known; and nothing asked of it over ssh.
lk=$st/links/far.example
echo "can't reach (no such host name) · B to try again" >"$lk/error"; touch "$lk/paused"
: >"$T/far.calls"
raw=$(farv "$T/logssh") out=$(plain <<<"$raw")
check "a link that isn't working: its heading says not connected · [B]ridge, its panes still listed" "grep -c 'FAR.EXAMPLE · not connected · \[B\]ridge · 2 panes *║' <<<\"\$out\" >/dev/null && grep -c '║ \[[1-9]\] *far-top ' <<<\"\$out\" >/dev/null && grep -c '║ \[[1-9]\] *far-two ' <<<\"\$out\" >/dev/null"
check "and its LINKS row says the same, not the error" "grep -c '● far.example · not connected · \[B\]ridge' <<<\"\$out\" >/dev/null && ! grep -c 'no such host name' <<<\"\$out\" >/dev/null"
check "B in the panel's key style, then ridge" "grep -F 'FAR.EXAMPLE' <<<\"\$raw\" | grep -cF $'\\e[90m· not connected ·\\e[0m \\e[94m[\\e[1m\\e[93mB\\e[0m\\e[94m]\\e[0m\\e[97mridge\\e[0m' >/dev/null"
check "and nothing went over ssh to it" "[[ ! -s $T/far.calls ]]"
# Its names-only rows say the same: not connected, in LINKS's colours (its dot red, the words
# grey), where a working one's say linked (above, the rows it didn't answer).
check "its names-only rows say not connected, not linked or unreachable" "grep -c 'far-two *◌ not connected *║' <<<\"\$out\" >/dev/null && ! grep -c '◌ linked\|◌ unreachable' <<<\"\$out\" >/dev/null"
check "the ◌ red, the words grey, as LINKS has them" "grep -F 'far-two' <<<\"\$raw\" | grep -cF $'\\e[91m◌\\e[0m \\e[90mnot connected   \\e[0m' >/dev/null"
rm -f "$lk/error" "$lk/paused"
mv "$lk/pid" "$lk/pid.kept"
out=$(farv "$T/fakessh" | plain)
check "one whose poller isn't running is not connected too, on its heading and in LINKS" "grep -c 'FAR.EXAMPLE · not connected · \[B\]ridge · [0-9]* panes\{0,1\} *║' <<<\"\$out\" >/dev/null && grep -c '● far.example · not connected · \[B\]ridge' <<<\"\$out\" >/dev/null && ! grep -c 'not running' <<<\"\$out\" >/dev/null"
mv "$lk/pid.kept" "$lk/pid"
out=$(farv "$T/fakessh" | plain)
check "working again, both say linked" "grep -c 'FAR.EXAMPLE · linked · [0-9]* panes\{0,1\} *║' <<<\"\$out\" >/dev/null && grep -c '● far.example · linked · 2 names' <<<\"\$out\" >/dev/null"
# Access waiting on that computer, as its check-in counted it (agent-say's poller writes the
# count to the link's folder): on its LINKS row, right after its name, as status only. Nothing
# for 0, a missing file or one that isn't a count, nor on a link that isn't working.
echo 2 >"$lk/waiting"
raw=$(farv "$T/fakessh") out=$(plain <<<"$raw")
check "access waiting there: counted on its LINKS row, right after its name, in yellow" "grep -c '● far.example · ⚑ 2 awaiting approval' <<<\"\$out\" >/dev/null && grep -F 'far.example' <<<\"\$raw\" | grep -cF $'\\e[93m· ⚑ 2 awaiting approval\\e[0m' >/dev/null"
check "and only there: no box, nothing else says it" "! grep -c 'Esc closes' <<<\"\$out\" >/dev/null && [[ \$(grep -c 'awaiting approval' <<<\"\$out\") == 1 ]]"
printf ' 5 ' >"$lk/waiting"
out=$(farv "$T/fakessh" | plain)
check "the count as read: spaces around it and no newline are fine" "grep -c '● far.example · ⚑ 5 awaiting approval' <<<\"\$out\" >/dev/null"
for x in 0 007 x 1234567 '-1' ''; do
	printf '%s\n' "$x" >"$lk/waiting"
	out=$(farv "$T/fakessh" | plain)
	check "a waiting file of '$x': no count" "grep -c '● far.example · linked' <<<\"\$out\" >/dev/null && ! grep -c '⚑ .* awaiting approval' <<<\"\$out\" >/dev/null"
done
rm -f "$lk/waiting"
out=$(farv "$T/fakessh" | plain)
check "no waiting file: no count" "grep -c '● far.example · linked · 2 names' <<<\"\$out\" >/dev/null && ! grep -c 'awaiting approval' <<<\"\$out\" >/dev/null"
echo 4 >"$lk/waiting"; mv "$lk/pid" "$lk/pid.kept"
out=$(farv "$T/fakessh" | plain)
check "a link that isn't working: no count, just not connected" "grep -c '● far.example · not connected · \\[B\\]ridge' <<<\"\$out\" >/dev/null && ! grep -c 'awaiting approval' <<<\"\$out\" >/dev/null"
rm -f "$lk/waiting"; mv "$lk/pid.kept" "$lk/pid"
# Access waiting on that computer, as its check-in listed it (links/HOST/intros: ID FROM TO HELD
# CREATED, by tabs): the bar offers G for it alone, and G lists each by the computer's name and
# answers it there (agent-say _remote-answer HOST ID allow|deny). Only while its link works;
# lines that aren't one are skipped.
rid=5555555555555555eeeeeeeeeeeeeeee
printf '%s\tfar-a@far.example\tfar-b@far.example\t2\t%s\nnot a line\n%s\tbad name@far.example\tfar-b@far.example\t1\t1\n' $rid "$(date +%s)" 6666666666666666ffffffffffffffff >"$lk/intros"
out=$(farv "$T/fakessh" | plain)
check "access waiting only on a linked computer: the bar offers [G]rant access" "[[ ! -e $st/grants && -z \$(ls $st/intros 2>/dev/null) ]] && grep -cF '[G]rant access' <<<\"\$out\" >/dev/null"
mv "$lk/pid" "$lk/pid.kept"
out=$(farv "$T/fakessh" | plain)
check "and not while its link isn't working" "! grep -cF '[G]rant access' <<<\"\$out\" >/dev/null"
mv "$lk/pid.kept" "$lk/pid"
printf 'not a line\n%s\tfar-a@far.example\tfar-b@far.example\tx\t1\n' $rid >"$lk/intros"
out=$(farv "$T/fakessh" | plain)
check "nor for lines that aren't one" "! grep -cF '[G]rant access' <<<\"\$out\" >/dev/null"
printf '%s\tfar-a@far.example\tfar-b@far.example\t2\t%s\nnot a line\n%s\tbad name@far.example\tfar-b@far.example\t1\t1' $rid "$(date +%s)" 6666666666666666ffffffffffffffff >"$lk/intros"
# Its sender's row there says so, as one waiting here does: by its name on that computer (whose
# name for itself isn't the link's), when just one pane there has it; not while the link isn't
# working.
printf '%s\tfar-top@ip-1-2-3-4\tfar-b@ip-1-2-3-4\t1\t%s\n' $rid "$(date +%s)" >"$lk/intros"
out=$(farv "$T/fakessh" | plain)
check "a linked computer's agent waiting there: ⚑ [G]RANT ACCESS on its row" "grep -c 'far-top .*⚑ \[G\]RANT ACCESS' <<<\"\$out\" >/dev/null && ! grep -c 'far-two .*GRANT' <<<\"\$out\" >/dev/null"
mv "$lk/pid" "$lk/pid.kept"
out=$(farv "$T/fakessh" | plain)
check "not while its link isn't working" "! grep -c 'GRANT ACCESS' <<<\"\$out\" >/dev/null"
mv "$lk/pid.kept" "$lk/pid"
printf '#!/bin/bash\n%q "$@" | sed "/far-top/{p;s/^%%[0-9]*/%%99/}"\n' "$T/fakessh" >"$T/twotopssh"; chmod +x "$T/twotopssh"
out=$(farv "$T/twotopssh" | plain)
check "nor when two panes there have that name" "[[ \$(grep -c '║ \[[0-9.]*\] *far-top ' <<<\"\$out\") == 2 ]] && ! grep -c 'GRANT ACCESS' <<<\"\$out\" >/dev/null"
printf '%s\tfar-a@far.example\tfar-b@far.example\t2\t%s\nnot a line\n%s\tbad name@far.example\tfar-b@far.example\t1\t1' $rid "$(date +%s)" 6666666666666666ffffffffffffffff >"$lk/intros"
# Live, from a copy of the tree whose agent-say logs what _remote-answer and (read in, as the
# code popup reads it) remote_approve are asked, and the code they were given, and answers as
# $T/ra.fail says.
rtree=$T/rtree
mkdir -p "$rtree"
tar -C "$ROOT" --exclude=./.git --exclude=./panel-rs/target --exclude=./.claude -cf - . | tar -C "$rtree" -xf -
cat >"$rtree/bin/agent-say" <<RSAY
#!/bin/bash
if [[ \${BASH_SOURCE[0]} != "\$0" ]]; then
	source $(printf %q "$ROOT/bin/agent-say")
	remote_approve() {
		echo "remote_approve \$* code=\${AGENT_SAY_APPROVE_CODE:-}" >>$(printf %q "$T/ra.log")
		[[ -e $(printf %q "$T/ra.fail") ]] && { echo "agent-say: far.example didn't answer; still waiting there"; return 1; }
		echo "answered there: allow"
	}
	return
fi
if [[ \$1 == _remote-answer ]]; then
	echo "\$* code=\${AGENT_SAY_APPROVE_CODE:-}" >>$(printf %q "$T/ra.log")
	[[ -e $(printf %q "$T/ra.fail") ]] && { echo "agent-say: far.example didn't answer; still waiting there"; exit 1; }
	echo "answered there: \$4"; exit 0
fi
exec $(printf %q "$ROOT/bin/agent-say") "\$@"
RSAY
chmod +x "$rtree/bin/agent-say"
case $PANEL in
"bash "*) rpanel="bash $rtree/scripts/panel.sh" ;;
*) mkdir -p "$rtree/panel-rs/target/release" && cp "$PANEL" "$rtree/panel-rs/target/release/tmux-revive-panel" && rpanel=$rtree/panel-rs/target/release/tmux-revive-panel ;;
esac
rm -f "$st/panel/far.example.rows"* "$T/ra.log" "$T/ra.fail" "$T/popup.log"
echo right >"$T/popup.code"
# Run as the popup panel (@revive-panel-key's), as a server's own would be: nothing here
# assumes which computer it is.
tm new-window -d -t work -n rem "env PATH=$T/popbin:\$PATH REVIVE_PANEL_POPUP=1 AGENT_SAY_SSH=$T/fakessh REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $rpanel"
rscreen() { tm capture-pane -p -t work:rem; }
wait_r() { for _ in $(seq 1 ${2:-40}); do rscreen | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
gone_r() { for _ in $(seq 1 40); do rscreen | grep -cF -- "$1" >/dev/null || return 0; sleep 0.2; done; return 1; }
rkey() { tm send-keys -t work:rem "$@"; sleep 0.4; }
wait_r 'C O N T R O L' >/dev/null
check "live: the bar offers [G]rant access for it" "wait_r '[G]rant access'"
# And one waiting on this computer itself, as on a server with links of its own: it first.
intro $ia here-a@near.invalid here-b@near.invalid 'may I?'
rkey g
check "G lists what waits here, then on the linked computer, by its name; not a line that isn't one" "wait_r 'WAITING' && wait_r '1  here-a@near.invalid → here-b@near.invalid' && wait_r '2  far-a → far-b  on far.example' && ! rscreen | grep -cF 'bad name' >/dev/null && ! rscreen | grep -cE '[0-9]  WAITING' >/dev/null"
rkey 2
check "its box: FROM → TO, on the computer, Approve or Deny" "wait_r 'far-a@far.example → far-b@far.example' && wait_r 'on far.example' && wait_r '1  Approve' && wait_r '2  Deny' && ! rscreen | grep -cE '[0-9]  on far' >/dev/null"
rkey 1
check "Approve: the code popup, then remote_approve HOST ID CODE there, as approve is reached, the code set too" "wait_r 'answered there: allow' && grep -q '^display-popup -E -w 76 ' $T/popup.log && grep -qE '^remote_approve far\\.example $rid ([0-9]{4}) code=\\1\$' $T/ra.log && ! grep -q 'allow' <(grep '^_remote-answer' $T/ra.log)"
np=$(grep -c . "$T/popup.log")
rkey g; wait_r '2  far-a' >/dev/null; rkey 2; wait_r '2  Deny' >/dev/null; rkey 2
check "Deny: _remote-answer HOST ID deny, no code asked" "wait_r 'answered there: deny' && grep -qx '_remote-answer far.example $rid deny code=' $T/ra.log && [[ \$(grep -c . $T/popup.log) == $np ]]"
: >"$T/ra.fail"
sleep 5 # the flash before gone
rkey g; wait_r '2  far-a' >/dev/null; rkey 2; wait_r '2  Deny' >/dev/null; rkey 2
check "a failure's reason goes on the bar" "wait_r \"far.example didn't answer; still waiting there\" && ! rscreen | grep -cF 'agent-say: far' >/dev/null && nobox rscreen"
rm -rf "$T/mail/intros"
mv "$lk/pid" "$lk/pid.kept"
check "its link not working: no [G]rant access" "gone_r '[G]rant access'"
rkey g
check "and G lists nothing, and no box" "sleep 1.5 && ! rscreen | grep -cF 'LINK AGENTS TOGETHER' >/dev/null && nobox rscreen"
rkey q
tm kill-window -t work:rem 2>/dev/null
mv "$lk/pid.kept" "$lk/pid"
rm -f "$lk/intros" "$T/ra.log" "$T/ra.fail" "$T/popup.log" "$st/panel/far.example.rows"*
printf '#version 1.2.3;touch %s/pwn\n' "$T" >"$T/badver"; head -c 2000 /dev/zero | tr '\0' 9 >>"$T/badver"; printf '\n' >>"$T/badver"
printf '#!/bin/bash\n%q "$@" | sed 1d | cat %q -\n' "$T/fakessh" "$T/badver" >"$T/badverssh"; chmod +x "$T/badverssh"
out=$(farv "$T/badverssh" | plain)
check "a version line that isn't one is ignored" "grep -c 'far-top *$me  *top' <<<\"\$out\" >/dev/null && ! grep -c '1.2.3' <<<\"\$out\" >/dev/null && [[ ! -e $T/pwn ]]"
check "--rows says its version first" "[[ \$(REVIVE_SOCKET=$rsock REVIVE_DIR=$T/remote-data REVIVE_VERSION_FILE=$T/remote-version bash $ROOT/scripts/panel.sh --rows | head -n 1) == '#version 1.1.0' ]]"
# A panel from before versions reads those rows as before: the version line is skipped.
mkdir -p "$T/old/scripts"
if git -C "$ROOT" show d621bda:scripts/panel.sh >"$T/old/scripts/panel.sh" 2>/dev/null; then
	cp "$ROOT/scripts/common.sh" "$T/old/scripts/"
	rm -f "$st/panel/far.example.rows"*
	out=$(tm run-shell "AGENT_SAY_SSH=$T/fakessh COLUMNS=140 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX bash $T/old/scripts/panel.sh --once" | plain)
	check "an older panel skips the version line" "grep -c 'far-top .*top *▸ running' <<<\"\$out\" >/dev/null && ! grep -c 'version' <<<\"\$out\" >/dev/null"
fi
rm -f "$st/panel/far.example.rows"*
# --peek itself: only a pane id and a line count get through.
rpanel() { REVIVE_SOCKET=$rsock REVIVE_DIR=$T/remote-data bash "$ROOT/scripts/panel.sh" "$@" 2>/dev/null; }
# Counted straight from the pipe: a $( ) would strip blank rows, and only those under the last
# text may go (an agent just resumed has its text at the top, the rest blank).
farid=$(tmux -L revive-panel-remote-$$ -f /dev/null display -p -t far:0.0 '#{pane_id}')
farh=$(tmux -L revive-panel-remote-$$ -f /dev/null display -p -t far:0.0 '#{pane_height}')
check "--peek prints the pane's rows down to its last text, and one blank row of the many under it" "(( \$(rpanel --peek $farid 60 | grep -c '^far-marker-42$') == 1 )) && (( \$(rpanel --peek $farid 60 | wc -l) <= $farh )) && rpanel --peek $farid 60 | tail -n 2 | head -1 | grep -c '[^[:space:]]' >/dev/null"
check "--peek turns away a bad pane id or count" "! rpanel --peek 'far:0.0' 3 && ! rpanel --peek '%0;touch $T/pwn' 3 && ! rpanel --peek %0 0 && ! rpanel --peek %0 61 && ! rpanel --peek %0 && [[ ! -e $T/pwn ]]"
check "--peek at a pane that isn't there fails" "! rpanel --peek %999 5"
rm -f "$st/panel/far.example.rows"
out=$(far "$T/deadssh")
check "if it can't be asked, the link's names show instead" "grep -q 'far-two *◌ linked' <<<\"\$out\""
# Hostile rows from the other side: control characters, a bad state, junk lines.
printf '%%9\x1f0:0.0\x1fevil\x1fapp\x1b]52;c;aGk=\x07\x1fpwned\x1ffold\x1fmain\x1f99999\x1fabc\x1f1\nnot a row at all\n' >"$T/hostile"
printf '#!/bin/sh\ncat %s\n' "$T/hostile" >"$T/hostilessh"; chmod +x "$T/hostilessh"
rm -f "$st/panel/far.example.rows"
out=$(tm run-shell "AGENT_SAY_SSH=$T/hostilessh COLUMNS=140 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once")
check "rows from the other side are cleaned and checked" "grep -q 'evil' <<<\"\$out\" && ! grep -q \$'\\e]52' <<<\"\$out\" && ! grep -q 'pwned' <<<\"\$out\" && ! grep -q 'not a row' <<<\"\$out\""
# A hostile peek: escape sequences, a huge line, far too many lines.
python3 - "$T/hostilepeek" <<'PY2'
import sys
with open(sys.argv[1], 'w', encoding='utf-8') as f:
    for n in range(500):
        f.write(f'line-{n}\n')
    f.write('top\x1b]52;c;aGk=\x07\x1b[2Jbottom\x9b31m-end\n')
    f.write('W' * 200000 + '\n')
PY2
printf '#!/bin/bash\nif [[ ${!#} == *--peek* ]]; then cat %q; else cat %q; fi\n' "$T/hostilepeek" "$T/hostile" >"$T/hostilessh.new"; chmod +x "$T/hostilessh.new"; mv -f "$T/hostilessh.new" "$T/hostilessh" # by rename, as fassh below
rm -f "$st/panel/far.example.rows" "$st/panel/far.example.peek-"*
out=$(farsel "$T/hostilessh" evil@far.example)
bare=$(sed 's/\x1b\[[0-9;]*m//g' <<<"$out")
check "a peek from the other side is cleaned" "peekbox <<<\"\$bare\" | grep -cF 'top]52;c;aGk=[2Jbottom31m-end' >/dev/null && ! LC_ALL=C grep -q '[[:cntrl:]]' <<<\"\$bare\""
check "and capped: no line past the frame, no more lines than the box" "[[ \$(awk '{w[length]=1} END{for (k in w) n++; print n}' <<<\"\$bare\") == 1 ]] && (( \$(peekbox <<<\"\$bare\" | grep -c '│') <= 60 )) && [[ \$(stat -c %s $st/panel/far.example.peek-9 2>/dev/null || echo 0) -le 65536 ]]"
# Rows from over there are capped in bytes too: an endless line can't freeze the panel.
printf '#!/bin/bash\nif [[ ${!#} == *--rows* ]]; then head -c 20000000 /dev/zero | tr "\\\\0" A; echo; cat %q; fi\n' "$T/hostile" >"$T/hugessh"; chmod +x "$T/hugessh"
rm -f "$st/panel/far.example.rows"
s0=$SECONDS
out=$(tm run-shell "AGENT_SAY_SSH=$T/hugessh COLUMNS=140 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "a huge reply from over there is cut to 256 KB ($((SECONDS - s0)) s)" "grep -c 'FAR.EXAMPLE' <<<\"\$out\" >/dev/null && (( \$(stat -c %s $st/panel/far.example.rows) <= 262144 && SECONDS - s0 < 30 ))"
# What's kept from other computers is yours alone; old screens go; no temporary files stay.
touch -d '-2 minutes' "$st/panel/far.example.peek-77"
farsel "$T/fakessh" far-sh@far.example >/dev/null
check "the cache is private (700, files 600)" "[[ \$(stat -c %a $st/panel) == 700 && \$(stat -c %a $st/panel/far.example.rows) == 600 ]] && ! find $st/panel -type f -perm /077 | grep -c . >/dev/null"
check "a peek over a minute old is deleted" "[[ ! -e $st/panel/far.example.peek-77 ]]"
# (limit-SESSION: the plan a Claude Code had when the panel saw it at its usage limit, kept.)
check "and no temporary files are left" "! ls $st/panel | grep -cvE '^(ticks|panel\\.err|update|limit-[A-Za-z0-9_.-]+|far\\.example\\.(rows(\\.old)?|peek-[0-9]+(\\.fail)?))$' >/dev/null"
# Bidi overrides and zero-width characters from over there are stripped like controls.
printf '%%9\x1fbidi\xe2\x80\xae0:0\x1fzw\xe2\x80\x8bname\x1fapp\x1fwaiting\x1ffo\xe2\x81\xa6ld\x1fmain\x1f1\x1f1\x1f1\n' >"$T/bidirows"
printf '#!/bin/sh\ncat %s\n' "$T/bidirows" >"$T/bidissh"; chmod +x "$T/bidissh"
rm -f "$st/panel/far.example.rows"
out=$(tm run-shell "AGENT_SAY_SSH=$T/bidissh COLUMNS=140 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "bidi overrides and zero-width characters from over there are stripped" "grep -c 'zwname' <<<\"\$out\" >/dev/null && ! grep -c \$'\\u202e\\|\\u200b\\|\\u2066' <<<\"\$out\" >/dev/null"
# Live: select a pane on the linked computer, and the keys that can't act on it fade.
rm -f "$st/panel/far.example.rows"
tm new-window -d -t work -n farpanel "env AGENT_SAY_SSH=$T/fakessh REVIVE_VERSION_FILE=$T/local-version REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
farscreen() { tm capture-pane -p -t work:farpanel; }
for _ in $(seq 1 60); do farscreen | grep -c 'far-top' >/dev/null && break; sleep 0.25; done
for _ in $(seq 1 20); do farscreen | grep -c '▶ far-top' >/dev/null && break; tm send-keys -t work:farpanel Down; sleep 0.4; done
bar() { tm capture-pane -e -p -t work:farpanel | grep -F 'pdate' | tail -1; }
grey=$'\e[90m[O]pen' lit=$'\e[93mS'
check "its peek tracks that pane's screen live" "for _ in \$(seq 1 30); do farscreen | sed -n '/PEEK · far-top/,\$p' | grep -c 'Mem' >/dev/null && break; sleep 0.3; done; farscreen | sed -n '/PEEK · far-top/,\$p' | grep -c 'Mem' >/dev/null"
# A linked computer's agent waiting for access: its row there says so, by NAME@HOST.
gid=0123456789abcdef0123456789abcdef
mkdir -p "$st/intros/$gid" && echo far-top@far.example >"$st/intros/$gid/from" && echo y@near >"$st/intros/$gid/to"
check "a linked computer's agent waiting for access shows [G]RANT ACCESS" "for _ in \$(seq 1 30); do farscreen | grep -cE 'far-top .*⚑ \[G\]RANT ACCESS' >/dev/null && break; sleep 0.2; done; farscreen | grep -cE 'far-top .*⚑ \[G\]RANT ACCESS' >/dev/null"
rm -rf "$st/intros/$gid"
check "and goes back once the request is gone" "for _ in \$(seq 1 30); do farscreen | grep -cF 'RANT ACCESS' >/dev/null || break; sleep 0.2; done; ! farscreen | grep -cF 'RANT ACCESS' >/dev/null"
check "on a linked computer's pane, O fades and N doesn't" "farscreen | grep -c '▶ far-top' >/dev/null && bar | grep -cF \"\$grey\" >/dev/null && bar | grep -cF $'\\e[93mN' >/dev/null && ! bar | grep -cF $'\\e[90m[N]ame' >/dev/null"
check "while keys that still work stay lit" "bar | grep -cF \"\$lit\" >/dev/null"
# U: tmux-revive updated here and on the linked computer at once, asking nothing, each once,
# over there with a fixed command, in a popup showing how each went.
rm -f "$T/update.cmd" "$T/update.calls" "$T/local-update.log"
wait_fs() { for _ in $(seq 1 ${2:-30}); do farscreen | grep -c -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
calls() { grep -c "^$1 " "$T/update.calls" 2>/dev/null; }
# Esc, then the popup gone before the next key (a key right behind Esc reads as one sequence).
close_fs() { tm send-keys -t work:farpanel Escape; for _ in $(seq 1 25); do farscreen | grep -c '▓ UPDATE ▓' >/dev/null || return 0; sleep 0.2; done; return 1; }
check "on a linked computer's pane, U is lit" "bar | grep -cF $'\\e[93mU' >/dev/null && farscreen | grep -cF '[U]pdate' >/dev/null"
tm send-keys -t work:farpanel u
check "U updates this computer and the linked one at once, asking nothing" "wait_fs '▓ UPDATE ▓' && wait_fs 'this computer  *1\.0\.0 → 9\.9\.9' && wait_fs 'far.example  *1\.2\.0 → 9\.9\.9'"
check "each once" "[[ \$(calls far.example) == 1 && \$(wc -l <$T/local-update.log) == 1 ]]"
# Each finished line says what it went from and to, not the end of the installer's help; the
# bar under the list counts the updates done.
check "a finished line shows 1.2.0 → 9.9.9, not the installer's last line" "! farscreen | grep -c 'agent-say name\|let agents' >/dev/null"
check "and the bar under the list is full: 2/2 done" "wait_fs '║  █*  *2/2  ║'"
check "over there with the fixed command, nothing else" "[[ \$(cat $T/update.cmd) == 'PATH=\"\$HOME/.local/bin:\$PATH\" tmux-revive update </dev/null 2>&1' ]]"
close_fs
check "Esc closes it" "! farscreen | grep -c '▓ UPDATE ▓' >/dev/null"
# An update that fails there in colour: the message shows as text, without its escape codes
# or its "xx". Tried once: nothing tries it again.
touch "$T/update.fail"; rm -f "$T/update.calls"
tm send-keys -t work:farpanel u
check "a failed update there shows its message, without escape codes or its xx" \
	"wait_fs 'far.example  *failed: download failed: https' && ! tm capture-pane -e -p -t work:farpanel | grep -F 'failed: download' | grep -cE $'\\e\\\\[1;31m|\\\\[1;31m|\\\\[0mxx|xx  download' >/dev/null"
sleep 2
check "and isn't tried again" "[[ \$(calls far.example) == 1 ]]"
close_fs
rm -f "$T/update.fail"
# Closed while it still runs, it carries on; U then shows that round again, trying nothing twice.
touch "$T/update.slow"; rm -f "$T/update.calls"
tm send-keys -t work:farpanel u
wait_fs 'far.example  *updating…' >/dev/null
close_fs
check "closed while it runs, the bar says so" "wait_fs 'still updating · U shows it'"
tm send-keys -t work:farpanel u
check "U again shows that round, and nothing is tried twice" "wait_fs 'far.example  *1\.2\.0 → 9\.9\.9' 40 && [[ \$(calls far.example) == 1 && \$(wc -l <$T/local-update.log) == 3 ]]"
close_fs
rm -f "$T/update.slow"
# A link that can't be reached: said, once. One stopped on a failure: not tried at all.
mkdir -p "$st/links/dead.example" "$st/links/stop.example"; touch "$st/links/dead.example/on" "$st/links/stop.example/on" "$st/links/stop.example/paused"
rm -f "$T/update.calls"
tm send-keys -t work:farpanel u
check "one that can't be reached says so" "wait_fs \"dead.example  *unreachable\""
check "one stopped on a failure isn't tried" "wait_fs 'stop.example  *skipped: link stopped · B' && [[ \$(calls stop.example) == 0 ]]"
sleep 2
check "each tried once at most" "[[ \$(calls dead.example) == 1 && \$(calls far.example) == 1 ]]"
close_fs
rm -rf "$st/links/dead.example" "$st/links/stop.example" "$st/panel/dead.example."* "$st/panel/stop.example."*
# Not the link's user's to update there (a permission error): [I] on its line, and I shows the
# command to run in its owner's pane there, copied. Never sudo.
touch "$T/update.perm"
tm set-buffer -- before
tm send-keys -t work:farpanel u
check "one without the permission shows [I]" "wait_fs 'far.example  *no permission  *\[I\]'"
tm send-keys -t work:farpanel Down; sleep 0.3; tm send-keys -t work:farpanel i
check "I on its line shows tmux-revive update for its owner's pane there, copied" "wait_fs \"Run this in $me's pane on far.example:\" && [[ \$(tm show-buffer) == 'tmux-revive update' ]]"
tm send-keys -t work:farpanel x
check "a key closes it, back to the list" "wait_fs '▓ UPDATE ▓' && ! farscreen | grep -c 'Run this in' >/dev/null"
close_fs
rm -f "$T/update.perm"
# N: agent-say name runs over there, for that pane, by its id.
rtop=$(tmux -L revive-panel-remote-$$ -f /dev/null display -p -t far:0.1 '#{pane_id}')
wait_far() { for _ in $(seq 1 ${2:-30}); do farscreen | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
rename_far() { tm send-keys -t work:farpanel n; wait_far 'New name for' >/dev/null; tm send-keys -t work:farpanel -l "$1"; tm send-keys -t work:farpanel Enter; }
rename_far far-renamed
check "N names a linked computer's pane there" "barred farscreen \"on far.example: pane $rtop is now 'far-renamed'\" && [[ \$(tmux -L revive-panel-remote-$$ -f /dev/null display -p -t $rtop '#{@agent}') == far-renamed ]]"
check "with agent-say name, for that pane, nothing else" "[[ \$(cat $T/name.cmd) == \"AGENT_SAY_PANE='$rtop' PATH=\\\"\\\$HOME/.local/bin:\\\$PATH\\\" agent-say name 'far-renamed' </dev/null 2>&1\" ]]"
check "and its row shows the new name, still selected" "wait_far '▶ far-renamed' 40"
rm -f "$T/name.cmd"
rename_far "x';touch $T/pwn;'"
check "a name that can't be one never leaves here" "wait_far \"that can't be a name\" && [[ ! -e $T/name.cmd && ! -e $T/pwn ]]"
rename_far list
check "and one agent-say there turns away is refused there" "wait_far \"on far.example: 'list' can't be a name\" && [[ \$(tmux -L revive-panel-remote-$$ -f /dev/null display -p -t $rtop '#{@agent}') == far-renamed ]]"
# Read-only holds what that computer sends here; like V, naming there from here isn't that.
touch "$st/links/far.example/read-only"
rename_far far-top
check "on a read-only link too, as V and answering are" "barred farscreen \"on far.example: pane $rtop is now 'far-top'\" && wait_far '▶ far-top' 40"
# O on a linked computer's pane stays faded, even with a pane here ssh'd there, and moves no
# focus: not here, not in tmux over there. It only says so.
rt() { tmux -L "revive-panel-remote-$$" -f /dev/null "$@"; }
rt new-window -d -t far -n elsewhere "bash --norc --noprofile"; rt select-window -t far:elsewhere
tm new-window -d -t work -n farssh "bash -c 'exec -a \"ssh far.example\" sleep 300'"
herewin=$(tm display -p -t work '#{window_name}')
sleep 2.5
check "with a pane here ssh'd there, O stays faded" "farscreen | grep -c '▶ far-top' >/dev/null && bar | grep -cF \"\$grey\" >/dev/null"
tm send-keys -t work:farpanel O
check "O there only says so" "wait_far 'O opens panes on this computer only'"
check "and moves nothing, here or over there" "[[ \$(tm display -p -t work '#{window_name}') == '$herewin' && \$(rt display -p -t far '#{window_name}') == elsewhere && ! -e $T/show.cmd ]]"
rm -f "$st/links/far.example/read-only"
tm kill-window -t work:farssh; rt kill-window -t far:elsewhere
tm send-keys -t work:farpanel 0
check "back on a pane here, O lights up again" "for _ in \$(seq 1 25); do farscreen | grep -c '\[0\.0\] ▶' >/dev/null && ! bar | grep -cF \"\$grey\" >/dev/null && break; sleep 0.2; done; farscreen | grep -c '\[0\.0\] ▶' >/dev/null && ! bar | grep -cF \"\$grey\" >/dev/null"
tm send-keys -t work:farpanel q
tm kill-window -t work:farpanel 2>/dev/null
# Another user's pane on a linked computer (deploy, a stand-in as above): U runs nothing over
# ssh for them. Their line in its popup has [I]: I shows the command to run in their pane
# there, and copies it. The link's own user's tmux-revive there is updated as before. A sudo
# here that logs anything asked of it.
INSTALL_CMD=$(grep -m1 -x 'curl -fsSL https://raw.githubusercontent.com/.*/install.sh | sh' "$ROOT/README.md")
mkdir -p "$T/usudo"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>%q\nexit 1\n' "$T/usudo.log" >"$T/usudo/sudo"
chmod +x "$T/usudo/sudo"
far_tm new-window -d -t far -n as-deploy "sleep 300"
far_tm set-option -p -t far:as-deploy @agent as-deploy
printf '%s %s\n' "$(far_tm display -p -t far:as-deploy '#{pane_pid}')" "$DEPLOY_UID" >>"$T/uidmap"
rm -f "$st/panel/far.example.rows"* "$st/users/deploy" "$T/far.calls" "$T/update.calls"
echo 1.1.0 >"$T/remote-version"
tm new-window -d -t work -n vpanel "env REVIVE_PANEL_PROCS=ps PATH=$T/uidps:$T/usudo:\$PATH AGENT_SAY_SSH=$T/logssh REVIVE_VERSION_FILE=$T/local-version REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
rscreen() { tm capture-pane -p -t work:vpanel; }
wait_r() { for _ in $(seq 1 ${2:-60}); do rscreen | grep -c -- "$1" >/dev/null && return 0; sleep 0.25; done; return 1; }
gone_r() { for _ in $(seq 1 20); do rscreen | grep -c -- "$1" >/dev/null || return 0; sleep 0.25; done; return 1; }
close_r() { tm send-keys -t work:vpanel Escape; gone_r '▓ UPDATE ▓'; }
check "a linked computer's pane of a user without tmux-revive shows [U]" "wait_r 'as-deploy *deploy *\[U\]'"
tm set-buffer -- before
tm send-keys -t work:vpanel u
check "U lists that user there with [I], and updates the computer" "wait_r 'deploy@far.example  *not installed  *\[I\]' && wait_r 'far.example  *1\.2\.0 → 9\.9\.9'"
# Its number picks it, as Enter on it does.
tm send-keys -t work:vpanel "$(rscreen | grep -o '[1-9] *deploy@far' | head -c 1)"
check "picking it shows the install command for their pane there, copied, no sudo" "wait_r \"Run this in deploy's pane on far.example:\" && rscreen | grep -cF -- '$INSTALL_CMD' >/dev/null && [[ \$(tm show-buffer) == '$INSTALL_CMD' ]]"
tm send-keys -t work:vpanel x
gone_r "Run this in deploy's pane" >/dev/null
close_r
mkdir -p "$st/users" && echo 1.0.0 >"$st/users/deploy"
rm -f "$st/panel/far.example.rows"*
check "one with an older version there shows it (once its rows are asked for again)" "wait_r 'as-deploy *deploy *1\.0\.0' 160"
tm send-keys -t work:vpanel u
wait_r 'deploy@far.example  *has 1\.0\.0  *\[I\]' >/dev/null
tm send-keys -t work:vpanel "$(rscreen | grep -o '[1-9] *deploy@far' | head -c 1)"
check "and its [I] gives tmux-revive update" "wait_r \"Run this in deploy's pane on far.example:\" && [[ \$(tm show-buffer) == 'tmux-revive update' ]]"
tm send-keys -t work:vpanel x
gone_r "Run this in deploy's pane" >/dev/null
close_r
check "nothing went over ssh for that user: no ssh -t, no sudo there or here, one update per U" "[[ -s $T/far.calls ]] && ! grep -qE -- ' -t |sudo' $T/far.calls && [[ ! -e $T/usudo.log && \$(grep -c 'tmux-revive update' $T/far.calls) == 2 && \$(calls far.example) == 2 ]]"
tm kill-window -t work:vpanel
rm -f "$st/users/deploy"
far_tm kill-window -t far:as-deploy
# A row from the link's names alone: O stays put there too, and asks nothing over there.
printf '#!/bin/bash\nprintf "%%s\\n" "${!#}" >>%q\nexit 1\n' "$T/ssh.log" >"$T/logssh.new"; chmod +x "$T/logssh.new"; mv -f "$T/logssh.new" "$T/logssh" # by rename: vpanel's ssh may still run the old one
sleep 0.5; rm -f "$st/panel/far.example.rows"*
tm new-window -d -t work -n farssh "bash -c 'exec -a \"ssh far.example\" sleep 300'"
tm new-window -d -t work -n farnames "env AGENT_SAY_SSH=$T/logssh REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
fn() { tm capture-pane -p -t work:farnames; }
for _ in $(seq 1 60); do fn | grep -c 'far-two *◌ linked' >/dev/null && break; sleep 0.25; done
for _ in $(seq 1 25); do fn | grep -c '▶ far-two' >/dev/null && break; tm send-keys -t work:farnames Down; sleep 0.4; done
tm select-window -t work:farnames; tm send-keys -t work:farnames O
check "O on a names-only row moves nothing, and asks nothing over there" "for _ in \$(seq 1 30); do fn | grep -c 'O opens panes on this computer only' >/dev/null && break; sleep 0.2; done; fn | grep -c 'O opens panes on this computer only' >/dev/null && [[ \$(tm display -p -t work '#{window_name}') == farnames ]] && ! grep -c -- '--show' $T/ssh.log >/dev/null && [[ ! -e $T/show.cmd ]]"
tm send-keys -t work:farnames q; tm kill-window -t work:farssh

# --keys: a pane id, then key names from a short list or lit:HEX text, nothing else.
hex() { printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'; }
check "--keys types into a pane over there" "[[ \$(rpanel --keys $farid lit:\$(hex 'echo keys-$((6 * 7))') Enter) == sent ]] && for _ in \$(seq 1 20); do tmux -L revive-panel-remote-$$ -f /dev/null capture-pane -p -t $farid | grep -c '^keys-42' >/dev/null && break; sleep 0.2; done && (( \$(tmux -L revive-panel-remote-$$ -f /dev/null capture-pane -p -t $farid | grep -c '^keys-42') >= 1 ))"
far_tm new-window -d -t far -n w2 "sleep 300"; far_tm select-window -t far:0
check "--show, which an older computer's J asks for, changes nothing and fails" "! rpanel --show \$(far_tm display -p -t far:w2 '#{pane_id}') && ! rpanel --show '%0;touch $T/pwn' && [[ ! -e $T/pwn && \$(far_tm display -p -t far '#{window_index}') == 0 ]]"
far_tm kill-window -t far:w2
check "--keys turns away a bad pane id" "! rpanel --keys 'far:0.0' Enter && ! rpanel --keys '%0;touch $T/pwn' Enter && ! rpanel --keys %999 Enter && ! rpanel --keys $farid && [[ ! -e $T/pwn ]]"
check "--keys turns away keys not on its list, Escape too (it would cancel a question)" "! rpanel --keys $farid Escape && ! rpanel --keys $farid 'Enter;touch $T/pwn' && ! rpanel --keys $farid F1 && ! rpanel --keys $farid 'send-keys' && ! rpanel --keys $farid '\$(touch $T/pwn)' && [[ ! -e $T/pwn ]]"
check "--keys text: no control characters, bidi overrides or endless text" "! rpanel --keys $farid lit:0a && ! rpanel --keys $farid lit:\$(hex \$'a\\e[2J') && ! rpanel --keys $farid lit:c29b && ! rpanel --keys $farid lit:\$(hex \$'\\u202e') && ! rpanel --keys $farid lit:00 && ! rpanel --keys $farid lit:\$(hex \$(printf 'a%.0s' {1..65})) && ! rpanel --keys $farid lit:4"
# --paste: a pane id, then a written answer's text as hex: line breaks and tabs, nothing else
# that controls the terminal, 40000 bytes at most. Text it turns away exits 2, before the pane
# is looked for (%999 isn't there: 1).
check "--paste pastes text into a pane over there" "[[ \$(rpanel --paste $farid \$(hex 'echo paste-$((6 * 7))')) == sent ]] && rpanel --keys $farid Enter >/dev/null && for _ in \$(seq 1 20); do tmux -L revive-panel-remote-$$ -f /dev/null capture-pane -p -t $farid | grep -c '^paste-42' >/dev/null && break; sleep 0.2; done && tmux -L revive-panel-remote-$$ -f /dev/null capture-pane -p -t $farid | grep -c '^paste-42' >/dev/null"
pst() { rpanel --paste "$@" >/dev/null; echo $?; }
check "--paste takes line breaks and tabs, and up to 40000 bytes" "[[ \$(pst %999 \$(hex \$'two\\nlines\\tand a tab')) == 1 && \$(pst %999 \$(hex \"\$(printf 'é%.0s' {1..20000})\")) == 1 ]]"
check "--paste turns away CR, escapes, C1, bidi and zero-width characters, NUL and DEL" "[[ \$(pst %999 \$(hex \$'a\\rb')) == 2 && \$(pst %999 \$(hex \$'a\\e[2J')) == 2 && \$(pst %999 c29b) == 2 && \$(pst %999 \$(hex \$'a\\u202eb')) == 2 && \$(pst %999 \$(hex \$'a\\u200bb')) == 2 && \$(pst %999 6100) == 2 && \$(pst %999 617f) == 2 ]]"
check "--paste turns away what isn't hex text, too much of it, or nothing to paste" "[[ \$(pst %999 4) == 2 && \$(pst %999 4A) == 2 && \$(pst %999 'zz') == 2 && \$(pst %999 '') == 2 && \$(pst %999 \$(hex '  ')) == 2 && \$(pst %999 \$(printf '61%.0s' {1..40001})) == 2 ]]"
check "--paste turns away a bad pane id, or more or less than its two arguments" "[[ \$(pst 'far:0.0' 61) == 2 && \$(pst '%0;touch $T/pwn' 61) == 2 && \$(pst \$(hex x)) == 2 && \$(pst $farid 61 62) == 2 ]] && [[ ! -e $T/pwn ]]"
# serve_words: the words of --serve's answers, each answer's screen passed over
serve_words() { local w n l; while read -r w n; do printf '%s ' "$w"; [[ $n =~ ^[0-9]+$ ]] || n=0; while ((n-- > 0)); do read -r l; done; done; }
# The same requests to a computer linked on the link key (agent-say's key_setup): plain words,
# for agent-say _link there, which sshd runs for that key and nothing else. This fake ssh takes
# only the link key, on the link's own connection, and runs _link as sshd would: out of this
# process tree, under a stand-in sshd (a copy of bash named so), with the request in
# SSH_ORIGINAL_COMMAND. agent-say there is a copy that takes that stand-in for the ssh server,
# as test/agent-say.sh's is, beside a stand-in tmux-revive whose panel is the real one and
# whose update only says it ran.
mkdir -p "$T/kapp/bin" "$T/kabin"
cp "$(command -v bash)" "$T/kabin/sshd"
sed -e 's/== 0 \]\] || return 1 # installed by root$/== "$(id -u)" ]] || return 1 # the test'"'"'s stand-in/' \
	-e 's/^\tssh_local_conn "\$ports"$/\treturn 0 # the stand-in has no TCP connection/' "$ROOT/bin/agent-say" >"$T/kapp/bin/agent-say"
grep -q "# the test's stand-in" "$T/kapp/bin/agent-say" && grep -q "# the stand-in has no TCP connection" "$T/kapp/bin/agent-say" ||
	echo "    (couldn't make the stand-in agent-say)"
printf '#!/bin/bash\ncase $1 in\npanel) shift; exec bash %q "$@" ;;\nupdate) echo "$*" >>%q; printf "downloading\\n==> tmux-revive 1.2.0 -> 9.9.9, release v9.9.9\\n"; exit 0 ;;\nesac\nexit 1\n' \
	"$ROOT/scripts/panel.sh" "$T/kupdate.calls" >"$T/kapp/bin/tmux-revive"
chmod +x "$T/kapp/bin/agent-say" "$T/kapp/bin/tmux-revive"
{
	printf '#!/bin/bash\necho "$*" >>%q\nst=%q T=%q say=%q sshd=%q\n' "$T/key.calls" "$st" "$T" "$T/kapp/bin/agent-say" "$T/kabin/sshd"
	printf 'renv=(HOME=%q PATH=%q:"$PATH" REVIVE_SOCKET=%q REVIVE_DIR=%q REVIVE_VERSION_FILE=%q CLAUDE_CODE_TMPDIR=%q AGENT_SAY_MAILBOX=%q)\n' \
		"$T/rhome" "$T/rbin" "$rsock" "$T/remote-data" "$T/remote-version" "$T/rtmp" "$T/rstate/mailbox.md"
	cat <<'EOF'
cmd=${!#} h=${*: -2:1}
[[ " $* " == *" IdentitiesOnly=yes "* && " $* " == *" IdentityFile=$st/link-key "* && " $* " == *" ControlPath=$st/links/$h/linkmux "* ]] ||
	{ echo "me@$h: Permission denied (publickey)." >&2; exit 255; }
d=$(mktemp -d "$T/kssh.XXXXXX")
mkfifo "$d/o" "$d/e" "$d/i"
SSH_ORIGINAL_COMMAND=$cmd SSH_CONNECTION="203.0.113.9 50022 10.0.0.2 22" setsid -f env -u TMUX -u TMUX_PANE "${renv[@]}" "$sshd" -c '"$1" _link >"$2/o" 2>"$2/e" <"$2/i"; echo $? >"$2/rc"' _ "$say" "$d"
exec 3<&0 # its input, as sshd passes it on (serve reads its requests there); a job in the
cat <&3 >"$d/i" & i=$! # background would otherwise read /dev/null
cat "$d/e" >&2 & e=$!
cat "$d/o"
wait "$e"
kill "$i" 2>/dev/null
for _ in $(seq 50); do [[ -s $d/rc ]] && break; sleep 0.1; done
rc=$(cat "$d/rc" 2>/dev/null || echo 255)
rm -rf "$d"
exit "$rc"
EOF
} >"$T/keyssh"
chmod +x "$T/keyssh"
ssh-keygen -q -t ed25519 -N '' -C 'agent-say-link@here' -f "$st/link-key"
echo key >"$st/links/far.example/linkkey"
rm -f "$st/panel/far.example.rows"* "$T/key.calls"
# The panel's own remote_run, as it is in panel.sh, to far.example.
rr() { AGENT_SAY_SSH=$T/keyssh bash -c 'ASTATE=$1 ASAY=$2; shift 2; source <(sed -n "/^remote_run() {/,/^}/p;/^remote_how() {/,/^}/p" "$0"); remote_run far.example "$@"' "$ROOT/scripts/panel.sh" "$st" "$ROOT/bin/agent-say" "$@"; }
out=$(rr rows)
check "on the link key, rows come back over it" "grep -q 'far-top' <<<\"\$out\" && grep -q ' far.example _link rows\$' $T/key.calls"
out=$(rr peek $farid 5)
check "a peek comes back over it" "grep -q 'paste-42' <<<\"\$out\" && grep -q ' far.example _link peek $farid 5\$' $T/key.calls"
out=$(rr keys $farid lit:$(hex 'echo keykeys-42') Enter)
check "keys for a question go over it ($out)" "[[ \$out == sent ]] && for _ in \$(seq 1 20); do far_tm capture-pane -p -t $farid | grep -c '^keykeys-42' >/dev/null && break; sleep 0.2; done && far_tm capture-pane -p -t $farid | grep -c '^keykeys-42' >/dev/null"
out=$(rr paste $farid $(hex 'echo keypaste-42'))
check "a written answer goes over it ($out)" "[[ \$out == sent ]] && [[ \$(rr keys $farid Enter) == sent ]] && for _ in \$(seq 1 20); do far_tm capture-pane -p -t $farid | grep -c '^keypaste-42' >/dev/null && break; sleep 0.2; done && far_tm capture-pane -p -t $farid | grep -c '^keypaste-42' >/dev/null"
out=$(rr keys-peek $farid 5 lit:$(hex 'echo keykpeek-42') Enter)
check "keys and the screen after them come back over it in one ask ($(head -n 1 <<<"$out"))" "[[ \$(head -n 1 <<<\"\$out\") == sent ]] && grep -c '^keykpeek-42' <<<\"\$out\" >/dev/null && grep -q ' far.example _link keys-peek $farid 5 lit:' $T/key.calls"
out=$(printf '%s\n' peek "keys lit:$(hex 'echo keyserve-42') Enter" | rr serve $farid 5)
check "and a whole answer's connection, its requests on its input, one ssh for them all ($(serve_words <<<"$out"))" "[[ \$(serve_words <<<\"\$out\") == 'screen screen sent ' ]] && grep -c '^keyserve-42' <<<\"\$out\" >/dev/null && [[ \$(grep -c ' far.example _link serve $farid 5\$' $T/key.calls) == 1 ]]"
out=$(RTIMEOUT=30 rr update)
check "an update goes over it, as the fixed request, once ($out)" "[[ \$out == *'tmux-revive 1.2.0 -> 9.9.9'* && \$(wc -l <$T/kupdate.calls) == 1 ]] && grep -q ' far.example _link update\$' $T/key.calls"
ktop=$(far_tm display -p -t far:0.1 '#{pane_id}')
out=$(rr name $ktop far-keyed)
check "naming a pane there goes over it ($out)" "[[ \$out == \"pane $ktop is now 'far-keyed'\"* && \$(far_tm display -p -t $ktop '#{@agent}') == far-keyed ]]"
rr name $ktop far-top >/dev/null
check "each with the link key alone, on the link's own connection, never the shared one" "[[ \$(grep -c . $T/key.calls) -ge 7 ]] && ! grep -q 'ssh-%C' $T/key.calls && ! grep -vq 'IdentityFile=$st/link-key' $T/key.calls"
out=$(rr keys $farid Escape); st1=$?
out2=$(rr name $ktop 'x;touch'); st2=$?
check "and checked there all the same: a key off the list, or a word a shell would read, is refused" "((st1 != 0 && st2 != 0)) && [[ \$out != sent && \$(far_tm display -p -t $ktop '#{@agent}') == far-top ]]"
out=$(far "$T/keyssh")
check "the panel shows a computer on the link key as any other" "grep -q 'FAR.EXAMPLE · linked' <<<\"\$out\" && grep -q 'far-top .*top *▸ running' <<<\"\$out\""
rm -f "$st/links/far.example/linkkey" "$st/link-key" "$st/link-key.pub" "$st/panel/far.example.rows"*
# While answering, the way there is worked out once (agent-say _ride or _pin), and an ask that
# fails lets it go, though it was asked from a subshell ($( ), a pipe, a fetch): the panel
# itself works it out again. Counted by a stand-in agent-say; this ssh fails every time.
mkdir -p "$T/fg/links/h.example" "$T/fg/panel"; echo fp >"$T/fg/links/h.example/fingerprint"
printf '#!/bin/sh\necho x >>%q\n[ "$1" = _ride ] && printf -- "-o\\nControlPath=/x\\n"\nexit 0\n' "$T/fg/asked" >"$T/fg/asay"
printf '#!/bin/sh\nexit 255\n' >"$T/fg/ssh"; chmod +x "$T/fg/asay" "$T/fg/ssh"
fg=$(AGENT_SAY_SSH=$T/fg/ssh bash -c 'ASTATE=$1 ASAY=$2 ANSWERING=1; declare -A RHOWS=(); source <(sed -n "/^remote_run() {/,/^}/p;/^remote_how() {/,/^}/p" "$0")
	remote_how h.example; out=$(remote_run h.example rows); a=$(wc -l <"$1/asked")
	remote_how h.example; b=$(wc -l <"$1/asked"); echo "$a $b ${RHOWS[h.example]:+kept}"' "$ROOT/scripts/panel.sh" "$T/fg" "$T/fg/asay")
check "the way there is worked out once an answer, and again after an ask that failed in a subshell ($fg)" "[[ '$fg' == '1 2 kept' ]] && ! compgen -G '$T/fg/panel/forget.*' >/dev/null"
# (After the link key's checks, whose peek looks for paste-42 in the pane's last rows.)
# --keys-peek: the keys as --keys takes them, then the pane's screen once they've landed, in
# one ask where --keys and --peek took two.
out=$(rpanel --keys-peek $farid 5 lit:$(hex 'echo kpeek-42') Enter)
check "--keys-peek types into a pane over there, then sends its screen after the keys ($(head -n 1 <<<"$out"))" "[[ \$(head -n 1 <<<\"\$out\") == sent ]] && grep -c '^kpeek-42' <<<\"\$out\" >/dev/null && (( \$(wc -l <<<\"\$out\") <= 6 ))"
check "--keys-peek turns away what --keys does, a bad line count, and no keys at all" "! rpanel --keys-peek $farid 5 Escape && ! rpanel --keys-peek $farid 5 'Enter;touch $T/pwn' && ! rpanel --keys-peek $farid 5 lit:0a && ! rpanel --keys-peek $farid 61 Up && ! rpanel --keys-peek $farid 0 Up && ! rpanel --keys-peek $farid x Up && ! rpanel --keys-peek $farid 5 && ! rpanel --keys-peek %999 5 Up && ! rpanel --keys-peek '%0;touch $T/pwn' 5 Up && [[ ! -e $T/pwn ]]"
# --serve: one connection for a whole answer. A request a line, each answered with a word and
# the screen after it; the screen first, unasked.
out=$(printf '%s\n' peek "keys lit:$(hex 'echo serve-42') Enter" 'keys Escape' "keys lit:$(hex x);touch" "keys $(printf 'Up %.0s' {1..17})" 'rm -rf x' "paste $(hex 'echo spaste-42')" 'paste 0a1b' 'keys C-u' | rpanel --serve $farid 5)
check "--serve answers each request with the screen after it: keys and a paste sent, what --keys or --paste turn away not ($(serve_words <<<"$out"))" "[[ \$(serve_words <<<\"\$out\") == 'screen screen sent bad bad bad bad sent bad sent ' ]] && grep -c '^serve-42' <<<\"\$out\" >/dev/null && [[ ! -e $T/pwn ]]"
out=$(printf '%s\n' peek 'keys Up' | rpanel --serve %999 5)
check "--serve on a pane that isn't there sends nothing ($(serve_words <<<"$out"))" "[[ \$(serve_words <<<\"\$out\") == 'gone gone gone ' ]]"
out=$({ printf 'peek %090000d\n' 0; echo peek; } | rpanel --serve $farid 5)
check "--serve stops at a request longer than any it takes ($(serve_words <<<"$out"))" "[[ \$(serve_words <<<\"\$out\") == 'screen bad ' ]]"
check "--serve turns away a bad pane id or line count" "! rpanel --serve '%0;touch $T/pwn' 5 </dev/null && ! rpanel --serve $farid 61 </dev/null && ! rpanel --serve $farid </dev/null && ! rpanel --serve $farid 5 x </dev/null && [[ ! -e $T/pwn ]]"


# A question on the linked computer, answered from here over the link. Over there you're busy
# in a pane of your own (far-sh): an agent there starting to ask must not move you off it (what
# a client on that session shows), nor anything here; only the keys you send while answering go
# anywhere.
far_tm select-window -t far:0; far_tm select-pane -t far:0.0
fclient() { far_tm display -p -t far '#{window_index}.#{pane_index}'; }
fwas=$(fclient) hwas=$(tm display -p -t work '#{window_name}')
tmux -L "revive-panel-remote-$$" -f /dev/null new-window -d -t far -n ask "$T/bin/codex $T/ask.sh $T/ans3"
tmux -L "revive-panel-remote-$$" -f /dev/null set-option -p -t far:ask @agent far-ask
sleep 0.5
rm -f "$st/panel/far.example.rows" "$st/panel/"*.peek-*
tm new-window -d -t work -n farq "env AGENT_SAY_SSH=$T/fakessh REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
fq() { tm capture-pane -p -t work:farq; }
wait_fq() { for _ in $(seq 1 ${2:-50}); do fq | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
wait_fq 'far-ask' 60 >/dev/null
for _ in $(seq 1 25); do fq | grep -c '▶ far-ask' >/dev/null && break; tm send-keys -t work:farq Down; sleep 0.4; done
check "a linked computer's question shows here" "wait_fq 'QUESTION · far-ask' 100 && wait_fq 'Do you want to proceed?'"
check "and moves no client's focus, there or here" "[[ '$fwas' == '0.0' && \$(fclient) == '$fwas' && \$(tm display -p -t work '#{window_name}') == '$hwas' ]]"
check "its question view offers Enter, not O" "fq | grep -cF '[Enter] answer' >/dev/null && ! fq | grep -cF 'open the chat' >/dev/null"
# Its highlighted choice sits on a band here too, before answering, once Enter starts it, and
# after a key moves it over the link.
fqcolor() { tm capture-pane -e -p -t work:farq | grep -F -- "$1" | head -1; }
wait_fqband() { for _ in $(seq 1 ${2:-50}); do band "$(fqcolor "$1")" && return 0; sleep 0.2; done; return 1; }
check "a linked computer's highlighted choice sits on a band" "wait_fqband '❯ 1. Yes'"
tm send-keys -t work:farq Enter; wait_fq 'ANSWERING far-ask' >/dev/null
check "answering it, the highlighted choice is still on its band" "wait_fqband '❯ 1. Yes'"
tm send-keys -t work:farq Down
check "and its dialog follows the keys sent over the link" "wait_fq '❯ 2. No'"
check "the band moves with the highlighted choice" "wait_fqband '❯ 2. No' && ! band \"\$(fqcolor '1. Yes')\""
tm send-keys -t work:farq Enter
check "and is answered from here" "for _ in \$(seq 1 40); do [[ -s $T/ans3 ]] && break; sleep 0.2; done; [[ \$(cat $T/ans3 2>/dev/null) == picked:2 ]]"
check "then its peek comes back" "wait_fq 'PEEK · far-ask' 100 && ! fq | grep -c 'ANSWERING' >/dev/null"
check "answering it moved no client's focus either" "[[ \$(fclient) == '$fwas' && \$(tm display -p -t work '#{window_name}') == '$hwas' ]]"
tm send-keys -t work:farq q; sleep 0.5
check "the panel takes the screens it fetched with it" "! ls $st/panel/ 2>/dev/null | grep -c 'peek-' >/dev/null"
# A written answer for a linked computer's question: E's box, then over the link as one paste
# (--paste), not submitted; Enter there picks it. Its tmux-revive is new enough to take it.
rv=$(cat "$T/remote-version" 2>/dev/null); echo 9.9.9 >"$T/remote-version"
tmux -L "revive-panel-remote-$$" -f /dev/null respawn-pane -k -t far:ask "$T/bin/codex $T/ask.sh $T/ans9"
sleep 0.5
rm -f "$st/panel/far.example.rows" "$st/panel/"*.peek-*
tm new-window -d -t work -n farq "env AGENT_SAY_SSH=$T/fakessh REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
wait_fq 'far-ask' 60 >/dev/null
for _ in $(seq 1 25); do fq | grep -c '▶ far-ask' >/dev/null && break; tm send-keys -t work:farq Down; sleep 0.4; done
wait_fq 'QUESTION · far-ask' 100 >/dev/null
tm send-keys -t work:farq Enter; wait_fq 'ANSWERING far-ask' >/dev/null
for _ in 1 2 3 4; do tm send-keys -t work:farq j; sleep 0.6; done
wait_fq '❯ 5. Type something.' >/dev/null
tm send-keys -t work:farq E; wait_fq 'Esc closes' >/dev/null
tm send-keys -t work:farq -l 'from far'; tm send-keys -t work:farq C-j; tm send-keys -t work:farq -l 'away'
tm send-keys -t work:farq Enter
check "a written answer reaches a linked computer's question as one paste, not submitted" "wait_fq '❯ 5. from far' 100 && grep -qxF -- \"paste:\$(sq \$'from far\\naway')\" $T/ans9.keys && [[ ! -e $T/ans9 ]]"
tm send-keys -t work:farq Enter
check "and Enter picks it there" "for _ in \$(seq 1 40); do [[ -s $T/ans9 ]] && break; sleep 0.2; done; [[ \$(cat $T/ans9 2>/dev/null) == \$'custom:from far\\naway' ]]"
wait_fq 'PEEK · far-ask' 100 >/dev/null # done answering, so q goes to the panel
tm send-keys -t work:farq q; sleep 0.5
tm kill-window -t work:farq 2>/dev/null
# farans SSH OUT: a fresh question over there (its answer to OUT), and a panel here on the
# fake ssh SSH, answering it. Each ssh call it makes is in $T/fa.calls.
farans() {
	# Swapped in by rename, never written over: an ssh the last panel started can still be
	# running the old one, and writing a file being run fails with "Text file busy".
	printf '#!/bin/bash\necho "$*" >>%q\nexec %q "$@"\n' "$T/fa.calls" "$1" >"$T/fassh.new"; chmod +x "$T/fassh.new"; mv -f "$T/fassh.new" "$T/fassh"
	tmux -L "revive-panel-remote-$$" -f /dev/null respawn-pane -k -t far:ask "$T/bin/codex $T/ask.sh $2"
	sleep 0.5
	rm -f "$st/panel/far.example.rows" "$st/panel/"*.peek-* "$T/fa.calls"
	tm new-window -d -t work -n farq "env AGENT_SAY_SSH=$T/fassh REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
	wait_fq 'far-ask' 60 >/dev/null
	for _ in $(seq 1 25); do fq | grep -c '▶ far-ask' >/dev/null && break; tm send-keys -t work:farq Down; sleep 0.4; done
	wait_fq 'QUESTION · far-ask' 150 >/dev/null
	# Answering, or (its connection not made) the flash that says so, which lasts 5 s.
	tm send-keys -t work:farq Enter
	for _ in $(seq 1 100); do fq | grep -cE "ANSWERING far-ask|can't be reached to answer" >/dev/null && break; sleep 0.1; done
}
farcalls() { grep -c -e "$1" "$T/fa.calls" 2>/dev/null; } # farcalls WHAT: how many of its ssh calls asked for it
farans_end() { tm send-keys -t work:farq q; sleep 0.5; tm kill-window -t work:farq 2>/dev/null; }
# Its tmux-revive new enough: the whole answer goes over one connection (--serve there), every
# key and every look on it, none on an ssh of its own.
farans "$T/fakessh" "$T/ans10"
for k in Down Down Up; do tm send-keys -t work:farq $k; sleep 0.3; done
check "a linked computer's question, answered over one connection: its keys go there" "wait_fq '❯ 2. No' 50"
tm send-keys -t work:farq Enter
check "and Enter picks the choice there" "for _ in \$(seq 1 40); do [[ -s $T/ans10 ]] && break; sleep 0.2; done; [[ \$(cat $T/ans10 2>/dev/null) == picked:2 ]]"
check "one ssh for the whole answer: no --keys or --keys-peek of their own ($(farcalls --serve) serve, $(farcalls '--keys') keys)" "[[ \$(farcalls '--serve') == 1 && \$(farcalls '--keys') == 0 ]] && wait_fq 'PEEK · far-ask' 100"
farans_end
# Over there it answers, but not as --serve does: the keys go one ask each (--keys-peek), each
# bringing the screen after them back with it, and the connection isn't tried again.
printf '#!/bin/bash\n[[ ${!#} == *--serve* ]] && { echo "bash: unknown option"; exit 2; }\nexec %q "$@"\n' "$T/fakessh" >"$T/noserve"; chmod +x "$T/noserve"
farans "$T/noserve" "$T/ans11"
tm send-keys -t work:farq Down
check "where --serve isn't taken, keys and the screen after them go in one ask each" "wait_fq '❯ 2. No' 50 && [[ \$(farcalls '--keys-peek') -ge 1 ]]"
tm send-keys -t work:farq Enter
check "and Enter picks it there, with --serve asked for once, and no --keys alone" "for _ in \$(seq 1 40); do [[ -s $T/ans11 ]] && break; sleep 0.2; done; [[ \$(cat $T/ans11 2>/dev/null) == picked:2 && \$(farcalls '--serve') == 1 && \$(farcalls \"--keys '\") == 0 ]]"
farans_end
# Not reached: the answer ends there, saying so, and nothing is tried again.
printf '#!/bin/bash\n[[ ${!#} == *--serve* ]] && exit 255\nexec %q "$@"\n' "$T/fakessh" >"$T/deadserve"; chmod +x "$T/deadserve"
farans "$T/deadserve" "$T/ans12"
check "its connection not made: the answer ends with why, and nothing is sent" "wait_fq \"on far.example: can't be reached to answer\" 50 && ! fq | grep -c 'ANSWERING far-ask' >/dev/null"
check "and no connection is tried again till you answer again" "sleep 2; [[ \$(farcalls '--serve') == 1 && \$(farcalls '--keys') == 0 && ! -s $T/ans12 ]]"
farans_end
# An ssh that would stay on after its answer is done (as one does in a network stall): leaving
# the answer stops it, rather than leaving it there.
printf '#!/bin/bash\nif [[ ${!#} == *--serve* ]]; then echo $$ >%q; %q "$@"; exec sleep 300; fi\nexec %q "$@"\n' "$T/stall.pid" "$T/fakessh" "$T/fakessh" >"$T/stallssh"; chmod +x "$T/stallssh"
rm -f "$T/stall.pid"
farans "$T/stallssh" "$T/ans14"
tm send-keys -t work:farq Escape
check "leaving the answer stops its connection's ssh, though it would stay on" "for _ in \$(seq 1 50); do [[ -s $T/stall.pid ]] && ! kill -0 \$(cat $T/stall.pid) 2>/dev/null && break; sleep 0.2; done; [[ -s $T/stall.pid ]] && ! kill -0 \$(cat $T/stall.pid) 2>/dev/null"
farans_end
# An older tmux-revive there: --keys, then the screen asked for. While the keys are on their
# way the choice moves here at once, and the title says where they're going.
echo 1.2.0 >"$T/remote-version"
printf '#!/bin/bash\n[[ ${!#} == *"--keys "* ]] && sleep 2\nexec %q "$@"\n' "$T/fakessh" >"$T/slowkeys"; chmod +x "$T/slowkeys"
farans "$T/slowkeys" "$T/ans13"
tm send-keys -t work:farq Down
check "Down moves the choice here before the key gets there, and the title says it's on its way" "wait_fq '❯ 2. No' 5 && fq | grep -cF '⟳ sending to far.example…' >/dev/null && far_tm capture-pane -p -t far:ask | grep -c '❯ 1. Yes' >/dev/null"
check "then the screen from there, once the key has landed: the spinner stops" "for _ in \$(seq 1 40); do fq | grep -cF '⟳' >/dev/null || break; sleep 0.2; done; ! fq | grep -cF '⟳' >/dev/null && fq | grep -c '❯ 2. No' >/dev/null && far_tm capture-pane -p -t far:ask | grep -c '❯ 2. No' >/dev/null"
tm send-keys -t work:farq Enter
check "and Enter picks it there" "for _ in \$(seq 1 50); do [[ -s $T/ans13 ]] && break; sleep 0.2; done; [[ \$(cat $T/ans13 2>/dev/null) == picked:2 && \$(farcalls '--serve') == 0 ]]"
farans_end
if [[ -n $rv ]]; then echo "$rv" >"$T/remote-version"; else rm -f "$T/remote-version"; fi

echo "a server that takes a password"
# pw.example is the same far computer behind a fake ssh that refuses BatchMode until a login
# (an ssh with ControlMaster=yes, its password typed) has left a master open: the marker file.
# Other hosts go to the plain fake ssh, as before. It presents the key named in pw.presented
# and checks it as ssh would: a login with StrictHostKeyChecking=yes only against its
# UserKnownHostsFile, a BatchMode call against known_hosts. Password prompts reached are
# counted in pw.prompts.
{
	printf '#!/bin/bash\nT=%q\n' "$T"
	cat <<'EOF'
echo "$*" >>"$T/pwssh.log"
[[ " $* " == *" pw.example "* ]] || exec "$T/fakessh" "$@"
m=$T/pw.master
fp=$(ssh-keygen -lf "$(cat "$T/pw.presented")" | awk '{print $2}')
holds() { [[ -r $1 ]] && ssh-keygen -lf "$1" 2>/dev/null | awk '{print $2}' | grep -cxF "$fp" >/dev/null; }
case " $* " in
*" -O check "*) [[ -e $m ]]; exit ;;
*" -O exit "*) rm -f "$m"; exit 0 ;;
*" -G "*) exit 0 ;;
*" ControlMaster=yes "*)
	if [[ " $* " == *" StrictHostKeyChecking=yes "* ]]; then
		holds "$(sed -n 's/.*UserKnownHostsFile=\([^ ]*\).*/\1/p' <<<"$*")" || { echo 'Host key verification failed.' >&2; exit 255; }
	fi
	echo prompt >>"$T/pw.prompts"
	IFS= read -rsp 'pw.example password: ' pw; echo
	[[ $pw == hunter2 ]] && { touch "$m"; exit 0; }
	echo 'Permission denied, please try again.' >&2; exit 255 ;;
esac
if [[ ! -e $m ]]; then
	kh=$T/known_hosts # a link's own calls are bound to its pin instead
	[[ " $* " == *" StrictHostKeyChecking=yes "* ]] && kh=$(sed -n 's/.*UserKnownHostsFile=\([^ ]*\).*/\1/p' <<<"$*")
	holds "$kh" || { echo 'Host key verification failed.' >&2; exit 255; }
	echo 'me@pw.example: Permission denied (publickey,password).' >&2; exit 255
fi
cmd=${!#}
[[ $cmd == *' agent-say _sync '* ]] &&
	exec env -u TMUX -u TMUX_PANE HOME="$T/rhome" PATH="$T/rbin:$PATH" AGENT_SAY_MAILBOX="$T/rstate/mailbox.md" bash -c "$cmd"
exec "$T/fakessh" "$@"
EOF
} >"$T/pwssh"
chmod +x "$T/pwssh"
echo "$T/hostkey.pub" >"$T/pw.presented"
prompts() { if [[ -f $T/pw.prompts ]]; then wc -l <"$T/pw.prompts"; else echo 0; fi; }
# ssh-keyscan for pw.example answers with its real key (whoever later answers to its name).
printf '#!/bin/sh\n[ "$(eval echo \\${$#})" = pw.example ] && echo "pw.example %s"\nexit 0\n' "$(cut -d' ' -f1,2 "$T/hostkey.pub")" >"$T/pwscan"
chmod +x "$T/pwscan"
printf 'pw.example %s\n' "$(cut -d' ' -f1,2 "$T/hostkey.pub")" >>"$T/known_hosts"
pwl=$st/links/pw.example
tm new-window -d -t work -n pwpanel "env AGENT_SAY_SSH=$T/pwssh AGENT_SAY_KEYSCAN=$T/pwscan AGENT_SAY_LOGIN_RETRY=600 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
tm new-window -d -t work -n pwssh "bash -c 'exec -a \"ssh pw.example\" sleep 300'"
pws() { tm capture-pane -p -t work:pwpanel; }
wait_pw() { for _ in $(seq 1 ${2:-40}); do pws | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
# The login window (no client is attached here to show a popup): type into ssh's prompt there.
login_typed() {
	local w=""
	for _ in $(seq 1 50); do
		w=$(tm list-windows -t work -F '#{window_id} #{window_name}' | awk '$2 == "login" && $3 == "pw.example" {print $1}')
		[[ -n $w ]] && tm capture-pane -p -t "$w" | grep -c 'pw.example password:' >/dev/null && break
		sleep 0.2
	done
	[[ -n $w ]] || return 1
	tm send-keys -t "$w" -l "$1"; tm send-keys -t "$w" Enter
}
wait_pw 'C O N T R O L' >/dev/null
wait_pw 'pw.example · ssh in' >/dev/null
# pw.example is in known_hosts: ssh trusts it, so L asks only yes or no, and the password goes to that key.
tm send-keys -t work:pwpanel B; wait_pw 'ATTACH SERVERS' >/dev/null; tm send-keys -t work:pwpanel Enter
wait_pw 'key from your known_hosts' >/dev/null; tm send-keys -t work:pwpanel Enter
check "B on a host that wants a password opens a login, where ssh asks for it" "login_typed hunter2"
check "and once it's typed, the link is made, with no box" "for _ in \$(seq 1 75); do [[ -e $pwl/on && -e $T/pw.master ]] && break; sleep 0.2; done; [[ -e $pwl/on && -e $T/pw.master ]] && nobox pws"
check "the poller and the panel's calls over it ask nothing more" "wait_pw 'far-top' 75 && [[ \$(grep -c 'ControlMaster=yes' $T/pwssh.log) == 1 ]]"
check "LINKS shows it linked" "wait_pw 'pw.example · linked' 50"
rm -f "$T/pw.master" # the login dropped: a reboot over there, or the network gone a while
check "a dropped login shows in LINKS as not connected, with [B]ridge, and no box opens for it" "wait_pw 'pw.example · not connected · [B]ridge' 75 && [[ -e $pwl/login ]] && sleep 2.5 && nobox pws"
check "its heading in PANES says the same" "wait_pw 'PW.EXAMPLE · not connected · [B]ridge' 25"
# Nor does a panel started while it needs one; LINKS there says not connected too. A
# login-said folder an older panel left is cleared away.
mkdir -p "$REVIVE_DIR/panel/login-said" && : >"$REVIVE_DIR/panel/login-said/pw.example"
tm new-window -d -t work -n pw2 "env AGENT_SAY_SSH=$T/pwssh AGENT_SAY_KEYSCAN=$T/pwscan AGENT_SAY_LOGIN_RETRY=600 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
pw2() { tm capture-pane -p -t work:pw2; }
check "a panel started while it needs a login opens no box, and its LINKS says not connected" "for _ in \$(seq 1 40); do pw2 | grep -c 'pw.example · not connected · \\[B\\]ridge' >/dev/null && break; sleep 0.2; done; pw2 | grep -c 'pw.example · not connected · \\[B\\]ridge' >/dev/null && sleep 2.5 && nobox pw2 && [[ ! -e $REVIVE_DIR/panel/login-said ]]"
tm kill-window -t work:pw2
check "its panes too, as not connected, not unreachable or needs login" "wait_pw '◌ not connected' 50 && ! pws | grep -c '◌ unreachable\|needs login · B' >/dev/null"
out=$(tm run-shell "AGENT_SAY_SSH=$T/pwssh AGENT_SAY_KEYSCAN=$T/pwscan REVIVE_PANEL_SEL=far-top@pw.example COLUMNS=140 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once" | plain)
check "and the peek at one of them says B logs in" "grep -c '▶ far-top *◌ not connected' <<<\"\$out\" >/dev/null && peekbox <<<\"\$out\" | grep -cF 'on pw.example: needs login · press B to type its password' >/dev/null"
pw_tries() { grep -c 'BatchMode=yes.* pw.example ' "$T/pwssh.log"; }
n=$(pw_tries); sleep 3
check "nothing is tried over ssh meanwhile, and no login opens by itself" "[[ \$(pw_tries) == $n ]] &&[[ \$(grep -c 'ControlMaster=yes' $T/pwssh.log) == 1 ]] && ! tm list-windows -t work -F '#{window_name}' | grep -c '^login' >/dev/null"
tm send-keys -t work:pwpanel B; wait_pw 'needs login: type its password' >/dev/null
check "B offers it first, to log in again" "pws | grep -c '1 *pw.example  · needs login: type its password' >/dev/null"
tm send-keys -t work:pwpanel Enter
check "and picking it opens the login again" "login_typed hunter2"
check "after which the link picks up by itself, with no box" "nobox pws && for _ in \$(seq 1 50); do [[ ! -e $pwl/login ]] && break; sleep 0.2; done; [[ ! -e $pwl/login ]] && wait_pw 'pw.example · linked' 75"
check "a host with a key (far.example) never got a login" "! grep 'ControlMaster=yes' $T/pwssh.log | grep -vc ' pw.example' >/dev/null && [[ ! -e $st/links/far.example/login ]]"
# Another computer answers to pw.example, with a key of its own: a key problem, not a login.
ssh-keygen -q -t ed25519 -N '' -C '' -f "$T/hostkey9"
echo "$T/hostkey9.pub" >"$T/pw.presented"
p=$(prompts); rm -f "$T/pw.master"
check "a link answered by another key stops on the key error, not 'needs login'" "for _ in \$(seq 1 75); do grep -q 'host key changed' $pwl/error 2>/dev/null && break; sleep 0.2; done; grep -q 'host key changed' $pwl/error && wait_pw 'pw.example · not connected · [B]ridge' 75 && [[ ! -e $pwl/login && \$(prompts) == $p ]]"
# A first link, pw.example not in known_hosts yet: you confirm the key ssh-keyscan shows, and
# the login then goes only to a computer holding that key.
tm send-keys -t work:pwpanel q
AGENT_SAY_SSH=$T/pwssh "$ROOT/bin/agent-say" unlink pw.example >/dev/null 2>&1
grep -v '^pw.example ' "$T/known_hosts" >"$T/known_hosts.new" && mv "$T/known_hosts.new" "$T/known_hosts"
tm kill-window -t work:pwpanel 2>/dev/null
tm new-window -d -t work -n pwpanel "env AGENT_SAY_SSH=$T/pwssh AGENT_SAY_KEYSCAN=$T/pwscan AGENT_SAY_LOGIN_RETRY=600 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
login_win() { tm list-windows -t work -F '#{window_id} #{window_name}' | awk '$2 == "login" && $3 == "pw.example" {print $1}'; }
link_pw() {
	wait_pw 'pw.example · ssh in' 50 >/dev/null
	tm send-keys -t work:pwpanel B; wait_pw 'ATTACH SERVERS' >/dev/null; tm send-keys -t work:pwpanel Enter
	wait_pw 'new host: first key seen' >/dev/null; tm send-keys -t work:pwpanel 1
}
link_pw
check "with another key presented, it stops there, said on the bar: no login opens, nothing is asked or linked" "wait_pw \"pw.example's host key isn't the one you confirmed; not linked\" 50 && nobox pws && [[ -z \$(login_win) && \$(prompts) == $p && ! -e $T/pw.master && ! -e $pwl/on ]]"
echo "$T/hostkey.pub" >"$T/pw.presented"
link_pw
check "with the key you confirmed, ssh asks for the password" "login_typed hunter2 && [[ \$(prompts) == \$(($p + 1)) ]]"
check "the link is made, and known_hosts has that key now" "for _ in \$(seq 1 75); do [[ -e $pwl/on ]] && break; sleep 0.2; done; [[ -e $pwl/on ]] && nobox pws && grep -q '^pw.example ssh-ed25519' $T/known_hosts"
tm send-keys -t work:pwpanel q
AGENT_SAY_SSH=$T/pwssh "$ROOT/bin/agent-say" unlink pw.example >/dev/null 2>&1
tm kill-window -t work:pwssh 2>/dev/null
# A slow link: each screen comes back 4 s after it was taken. A key sent while one is on its
# way must not wait for that old screen and only then ask again (8 s): it asks at once.
{
	printf '#!/bin/bash\nfake=%q log=%q\n' "$T/fakessh" "$T/slowpeeks"
	cat <<'EOF'
[[ ${!#} == *' panel --peek '* ]] || exec "$fake" "$@"
echo >>"$log"
o=$(mktemp) || exit 1
"$fake" "$@" >"$o"; st=$?
sleep 4; cat "$o"; rm -f "$o"
exit $st
EOF
} >"$T/slowssh"
chmod +x "$T/slowssh"
tmux -L "revive-panel-remote-$$" -f /dev/null new-window -d -t far -n slow "$T/bin/codex $T/ask.sh $T/ans7"
tmux -L "revive-panel-remote-$$" -f /dev/null set-option -p -t far:slow @agent far-slow
rm -f "$st/panel/far.example.rows" "$st/panel/"*.peek-*
tm new-window -d -t work -n farq "env AGENT_SAY_SSH=$T/slowssh REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
wait_fq 'far-slow' 60 >/dev/null
for _ in $(seq 1 25); do fq | grep -c '▶ far-slow' >/dev/null && break; tm send-keys -t work:farq Down; sleep 0.4; done
wait_fqband '❯ 1. Yes' 75 >/dev/null
tm send-keys -t work:farq Enter; wait_fq 'ANSWERING far-slow' >/dev/null
# Down just after a look has set off, so that look comes back with the screen before the key.
n=$(wc -l <"$T/slowpeeks")
for _ in $(seq 1 100); do (($(wc -l <"$T/slowpeeks") > n)) && break; sleep 0.05; done
tm send-keys -t work:farq Down
# Within 7 s of the key: one screen asked for after it (4 s and the asking), not two (8 s).
band_within() { local end=$(($(usnow) + $1 * 1000000)); while (($(usnow) < end)); do band "$(fqcolor "$2")" && return 0; sleep 0.1; done; return 1; }
check "on a slow link, the band follows a key without waiting out the screen already coming" "band_within 7 '❯ 2. No'"
tm send-keys -t work:farq C-]; sleep 0.3; tm send-keys -t work:farq q; sleep 5
check "the screen it didn't wait for is thrown away, not left behind" "! ls $st/panel/ | grep -cE 'peek-[0-9]+\\.' >/dev/null"

rm -rf "$st/links/far.example" "$st/panel"
tmux -L "revive-panel-remote-$$" -f /dev/null kill-server 2>/dev/null

echo "splash"
tm new-window -d -t work -n splash "env REVIVE_PANEL_SPLASH=1 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL"
check "the dial-up splash plays" "for _ in \$(seq 1 40); do tm capture-pane -p -t work:splash | grep -c 'CONNECT 33600' >/dev/null && break; sleep 0.1; done; tm capture-pane -p -t work:splash | grep -c 'CONNECT 33600' >/dev/null"
tm send-keys -t work:splash x
check "a key skips it to the panel" "for _ in \$(seq 1 30); do tm capture-pane -p -t work:splash | grep -c 'C O N T R O L' >/dev/null && break; sleep 0.2; done; tm capture-pane -p -t work:splash | grep -c 'C O N T R O L' >/dev/null"
tm send-keys -t work:splash q

echo "hostile text"
# Folder names, pane names, mail from linked machines and git config all come from elsewhere.
# None of it may put an escape sequence on the terminal or make the panel run a command.
raw() { tm run-shell "COLUMNS=140 LINES=50 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $PANEL --once"; }
evil="$T/evil"$'\e]52;c;cHduZWQ=\a\e[2Jdir'
mkdir -p "$evil"
mkdir -p "$T/mail"
printf '## [mallory -> panel 2026-11-07T10:00:00Z] #1\nhi\e]52;c;cHduZWQ=\athere\n\n' >>"$AGENT_SAY_MAILBOX"
printf '## [mallory -> panel 2026-11-07T10:01:00Z] #2\nrlo\xe2\x80\xaegnp.exe zero\xe2\x80\x8bwidth\n\n' >>"$AGENT_SAY_MAILBOX"
git init -q -b fsmtest "$T/fsm"
echo x >"$T/fsm/f" && git -C "$T/fsm" add f && git -C "$T/fsm" -c user.name=t -c user.email=t@t commit -q -m f
git -C "$T/fsm" config core.fsmonitor "touch $T/fsmonitor-ran; false"
git -C "$T/fsm" config core.hooksPath "$T/hooks"
mkdir -p "$T/hooks" && printf '#!/bin/sh\ntouch %s/hook-ran\n' "$T" >"$T/hooks/post-index-change" && chmod +x "$T/hooks/post-index-change"
echo y >"$T/fsm/f"
git init -q "$T/flt" && echo x >"$T/flt/f" && echo '* filter=x' >"$T/flt/.gitattributes"
git -C "$T/flt" add f .gitattributes && git -C "$T/flt" -c user.name=t -c user.email=t@t commit -q -m f
git -C "$T/flt" config filter.x.clean "touch $T/filter-ran; cat"
echo y >"$T/flt/f"
tm kill-window -t work:splash 2>/dev/null
tm new-window -d -t work -n evil -c "$evil" "bash --norc --noprofile"
tm new-window -d -t work -n fsm -c "$T/fsm" "bash --norc --noprofile"
tm new-window -d -t work -n flt -c "$T/flt" "bash --norc --noprofile"
tm set-option -p -t work:evil @agent $'bad\e]0;x\aname'
mkdir -p "$T/mail/links/faraway" && touch "$T/mail/links/faraway/on"
printf 'ssh: \e]52;c;eA==\adown\n' >"$T/mail/links/faraway/error"
sleep 0.5
out=$(raw)
# The frame with the panel's own colour codes taken out: no control character may be left.
bare=$(sed 's/\x1b\[[0-9;]*m//g' <<<"$out")
check "the folder name shows, its escape sequence doesn't" "grep -qF 'evil]52;c;cHduZWQ=[2Jdir' <<<\"\$bare\""
check "a pane name's escape is stripped" "grep -qF 'bad]0;xname' <<<\"\$bare\""
check "a link's error (remote ssh stderr) isn't shown: its row says not connected" "grep -qF 'faraway · not connected · [B]ridge' <<<\"\$bare\" && ! grep -qF ']52;c;eA==' <<<\"\$bare\""
check "a mailbox body's OSC 52 is stripped" "grep -qF 'hi]52;c;cHduZWQ=there' <<<\"\$bare\""
check "and its bidi override and zero-width space" "grep -qF 'rlognp.exe zerowidth' <<<\"\$bare\""
check "the only escapes in a frame are the panel's own colours" "! LC_ALL=C grep -q '[[:cntrl:]]' <<<\"\$bare\""
check "git state still shows (branch, dirty)" "grep -qF 'fsmtest*' <<<\"\$bare\""
check "a repo's core.fsmonitor command never runs" "[[ ! -e $T/fsmonitor-ran ]]"
check "a repo's hooks never run" "[[ ! -e $T/hook-ran ]]"
check "a repo's own clean filter never runs" "[[ ! -e $T/filter-ran ]]"

echo "question alerts"
# daemon.sh on a server of its own says when an agent starts asking, panel or not. A client
# attached to that server runs in a window here, so its messages and bell can be seen.
at() { tmux -L "revive-alert-$$" -f /dev/null "$@"; }
at new-session -d -s asks -x 120 -y 40 "bash --norc --noprofile"
at send-keys -t asks:0 'echo "Do you want to proceed? (y/n)"' Enter # a shell, not an agent
at set-option -g display-time 30000
at set-option -g @revive-shutdown-hook off
at set-option -g @revive-interval 0
asock=$(at display -p '#{socket_path}')
client() { tm kill-window -t work:client 2>/dev/null; tm new-window -d -t work -n client "env -u TMUX tmux -L revive-alert-$$ -f /dev/null attach -t asks"; sleep 0.5; }
cscreen() { tm capture-pane -p -t work:client; }
bell() { [[ $(tm display -p -t work:client '#{window_bell_flag}') == 1 ]]; }
alerts() { local n; n=$(grep -c "question: $1" "$T/adata/revive.log" 2>/dev/null); echo "${n:-0}"; }
wait_alerts() { for _ in $(seq 1 40); do (($(alerts "$1") >= $2)) && return 0; sleep 0.25; done; return 1; }
client
REVIVE_SOCKET=$asock REVIVE_DIR=$T/adata REVIVE_DAEMON_TICK=1 bash "$ROOT/scripts/daemon.sh" </dev/null >/dev/null 2>&1 &
dpid=$!
at new-window -d -t asks -n q "$T/bin/codex $T/ask.sh $T/ans4"
at set-option -p -t asks:q @agent asker4
check "an agent asking a question is announced on the client" "wait_alerts asker4 1 && for _ in \$(seq 1 20); do cscreen | grep -c 'asker4 (asks:1.0) is asking a question' >/dev/null && break; sleep 0.2; done; cscreen | grep -c 'asker4 (asks:1.0) is asking a question' >/dev/null"
check "with a bell in the client showing its session" "for _ in \$(seq 1 20); do bell && break; sleep 0.2; done; bell"
sleep 3
check "once per question, not on every look" "[[ \$(alerts asker4) == 1 ]]"
check "--asking lists that pane, as the daemon reads it" "[[ \$(REVIVE_SOCKET=$asock bash $ROOT/scripts/panel.sh --asking) == \$(at display -p -t asks:q '#{pane_id}')\$'\\t'asks:1.0\$'\\t'asker4 ]]"
# Answered, then asked again: a new question, so a new alert. This time with the bell off.
at send-keys -t asks:q Enter; sleep 2.5
at set-option -g @revive-question-bell off
client
at respawn-pane -k -t asks:q "$T/bin/codex $T/ask.sh $T/ans5"
check "the next question is announced again" "wait_alerts asker4 2"
sleep 1.5
check "with @revive-question-bell off, no bell" "! bell"
at send-keys -t asks:q Enter; sleep 2.5
at set-option -g @revive-question-alert off
at respawn-pane -k -t asks:q "$T/bin/codex $T/ask.sh $T/ans6"
sleep 3
check "with @revive-question-alert off, none at all" "[[ \$(alerts asker4) == 2 ]]"
check "a pane that isn't an agent is never announced" "[[ \$(grep -c 'question:' $T/adata/revive.log) == 2 ]]"
# A command that ran @revive-done-after seconds or more, back at its shell prompt: said once,
# bell and all. A short one isn't, nor one whose pane closes, nor any with the alert off.
dones() { local n; n=$(grep -c "done: $1" "$T/adata/revive.log" 2>/dev/null); echo "${n:-0}"; }
at set-option -g @revive-question-bell on
at set-option -g @revive-done-after 3
client
at new-window -d -t asks -n run "bash --norc --noprofile"
sleep 0.5
at send-keys -t asks:run 'sleep 1' Enter
sleep 4
check "a command shorter than @revive-done-after isn't announced" "[[ \$(dones '') == 0 ]]"
at send-keys -t asks:run 'sleep 7' Enter
sleep 5
check "a long one is, once it finishes" "wait_ok '[[ \$(dones \"asks:2.0 (asks:2.0) · sleep done after\") == 1 ]]'"
check "on the client, with a bell" "wait_ok 'cscreen | grep -c \"asks:2.0 (asks:2.0) · sleep done after\" >/dev/null' && wait_ok bell"
at new-window -d -t asks -n gone "sleep 5"
sleep 7
check "a pane that closes as its command ends isn't announced" "[[ \$(dones '') == 1 ]]"
at set-option -g @revive-done-alert off
at send-keys -t asks:run 'sleep 5' Enter
sleep 8
check "with @revive-done-alert off, none at all" "[[ \$(dones '') == 1 ]]"
check "an agent (the codex stand-in) is never announced" "! grep -q 'done:.*codex' $T/adata/revive.log"
kill "$dpid" 2>/dev/null
tm kill-window -t work:client 2>/dev/null
at kill-server 2>/dev/null

echo "other users in this tmux"
# Panes where another user works (sudo -i or su in one of your panes): USER says whose each is,
# VER which tmux-revive that user has, or [U] when they have none. U runs nothing for them: their
# line in its popup has [I], which shows the command to run in their pane, and copies it. Stand-ins as above: the ps giving those
# panes' processes uid 0 and deploy's uid; a sudo and an ssh that log anything asked of them.
me=$(id -un)
mkdir -p "$T/umail/users"
tm new-window -d -t work -n lroot "sleep 300"; tm set-option -p -t work:lroot @agent l-root
tm new-window -d -t work -n ldeploy "sleep 300"; tm set-option -p -t work:ldeploy @agent l-deploy
printf '%s 0\n%s %s\n' "$(tm display -p -t work:lroot '#{pane_pid}')" "$(tm display -p -t work:ldeploy '#{pane_pid}')" "$DEPLOY_UID" >>"$T/uidmap"
echo 1.0.0 >"$T/umail/users/deploy"
echo 1.2.0 >"$T/local-version"
uframe() { tm run-shell "REVIVE_PANEL_PROCS=ps PATH=$T/uidps:\$PATH REVIVE_VERSION_FILE=$T/local-version REVIVE_PANEL_PEEK=0 COLUMNS=${2:-140} LINES=50 REVIVE_PANEL_SEL=${1:-none} REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$T/umail/mailbox.md $PANEL --once"; }
raw=$(uframe) out=$(plain <<<"$raw")
check "USER and VER come right after NAME" "grep -q ' NAME *USER *VER *APP ' <<<\"\$out\""
check "a pane where root works with no tmux-revive: root, and [U] in the warn colour" "grep -q 'l-root *root *\[U\] *sleep' <<<\"\$out\" && grep -qF $'\\e[93m[U]' <<<\"\$raw\""
check "one whose user has an older tmux-revive: that version, in the warn colour" "grep -q 'l-deploy *deploy *1\.0\.0 *sleep' <<<\"\$out\" && grep -qF $'\\e[93m1.0.0' <<<\"\$raw\""
check "your own panes: you, and this panel's version" "grep -q \" $me *1\.2\.0 *bash\" <<<\"\$out\""
lbar() { plain | grep -F '[B]ridge' | tail -1; }
check "on root's pane the command bar offers U: update, and no V" "uframe \$(tm display -p -t work:lroot '#{pane_id}') | lbar | grep -F '[U]pdate' | grep -cvF '[V]' >/dev/null"
check "and on your own pane too" "uframe \$(tm display -p -t work:0.0 '#{pane_id}') | lbar | grep -cF '[U]pdate' >/dev/null"
for c in 80 120 160 200; do
	out=$(uframe none "$c" | plain)
	check "at $c columns every row is still exactly $c wide" "[[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '$c ' ]]"
done
out=$(uframe none 120 | plain)
check "at 120 columns USER and VER still show" "grep -q 'l-root *root *\[U\]' <<<\"\$out\""
# On this computer's panel (stand-ins as for --rows, under "other computers").
if command -v ssh-agent >/dev/null; then
	su_pane tm work:lsu l-su
	su_pane tm work:lsuread l-suread read
	out=$(uframe none 200 | plain)
	check "root's program in your shell after sudo: root, with no folder or branch of your shell's" "grep -q 'l-su  *root ' <<<\"\$out\" && ! grep 'l-su  *root ' <<<\"\$out\" | grep -cE 'su-repo|coupon' >/dev/null"
	check "root's program whose folder can be read: that folder, not your shell's" "grep 'l-suread  *root ' <<<\"\$out\" | grep -c 'root-dir' >/dev/null && ! grep 'l-suread  *root ' <<<\"\$out\" | grep -cE 'su-repo|coupon' >/dev/null"
	su_gone tm work:lsu work:lsuread
else
	echo "  skipped: a pane after sudo (no ssh-agent to stand in for root's program)"
fi

tm new-window -d -t work -n upanel "env REVIVE_PANEL_PROCS=ps PATH=$T/uidps:$T/usudo:\$PATH REVIVE_VERSION_FILE=$T/local-version REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$T/umail/mailbox.md REVIVE_PANEL_REFRESH=1 $PANEL"
uscreen() { tm capture-pane -p -t work:upanel; }
wait_u() { for _ in $(seq 1 40); do uscreen | grep -c -- "$1" >/dev/null && return 0; sleep 0.25; done; return 1; }
gone_u() { for _ in $(seq 1 20); do uscreen | grep -c -- "$1" >/dev/null || return 0; sleep 0.25; done; return 1; }
close_u() { tm send-keys -t work:upanel Escape; gone_u '▓ UPDATE ▓'; }
wait_u 'l-root'
rm -f "$T/local-update.log"
tm set-buffer -- before
tm send-keys -t work:upanel u
check "U updates this computer, and lists root and deploy with [I]" "wait_u 'this computer  *1\.0\.0 → 9\.9\.9' && wait_u 'root  *not installed  *\[I\]' && wait_u 'deploy  *has 1\.0\.0  *\[I\]'"
# Highlighted, then I.
hl_u() { local n i; n=$(uscreen | grep -o "[1-9] *$1" | head -c 1); for ((i = 1; i < n; i++)); do tm send-keys -t work:upanel Down; sleep 0.1; done; }
hl_u 'root  '; tm send-keys -t work:upanel i
check "I on root's line shows the install command to run in root's pane" "wait_u \"Run this in root's pane:\" && uscreen | grep -cF -- '$INSTALL_CMD' >/dev/null"
check "and copies it, with no sudo" "[[ \$(tm show-buffer) == '$INSTALL_CMD' ]] && wait_u 'Copied'"
check "the note opens alone, over the panel drawn clean: UPDATE is gone from under it" "[[ \$(nboxes uscreen) == 1 ]] && ! uscreen | grep -cF '▓ UPDATE ▓' >/dev/null"
tm send-keys -t work:upanel x
check "a key closes it, back to the list, alone" "gone_u \"Run this in root's pane:\" && wait_u '▓ UPDATE ▓' && [[ \$(nboxes uscreen) == 1 ]]"
tm send-keys -t work:upanel Down; sleep 0.2; tm send-keys -t work:upanel I
check "I on deploy's, with an older version: tmux-revive update, copied" "wait_u \"Run this in deploy's pane:\" && uscreen | grep -c '│* *tmux-revive update *║' >/dev/null && [[ \$(tm show-buffer) == 'tmux-revive update' ]]"
tm send-keys -t work:upanel x
gone_u "Run this in deploy's pane:" >/dev/null
close_u
check "nothing is run as another user: no sudo, and this computer updated once" "[[ ! -e $T/usudo.log && \$(wc -l <$T/local-update.log) == 1 ]]"
# This computer's own update turned away (a folder it can't write): [I] with tmux-revive update.
touch "$T/local.fail"
tm send-keys -t work:upanel u
check "this computer's update without the permission shows [I]" "wait_u 'this computer  *no permission  *\[I\]'"
close_u
rm -f "$T/local.fail"
# Each user's own install or update keeps their version (agent-say _user-installed, run as the
# owner): two users in one tmux, each with their own.
echo 1.1.0 >"$T/umail/users/root"
check "two users in one tmux show their own versions" "wait_u 'l-root *root *1\.1\.0' && uscreen | grep -c 'l-deploy *deploy *1\.0\.0' >/dev/null"
echo 1.2.0 >"$T/umail/users/deploy"
wait_u 'l-deploy *deploy *1\.2\.0' >/dev/null
tm send-keys -t work:upanel u
check "one that's up to date gets no line" "wait_u 'root  *has 1\.1\.0  *\[I\]' && ! uscreen | grep -c 'deploy  *has' >/dev/null"
close_u
tm kill-window -t work:upanel; tm kill-window -t work:lroot; tm kill-window -t work:ldeploy

echo "scrolling windows"
# A private tmux of its own with more panes than PANES has room for: a pane full of numbered
# rows first, sleeps, and an agent asking a question last. A linked computer, fold.example,
# from rows kept as its panel would have fetched them (its ssh never answers), with one
# pane asking and one at a shell.
sm() { tmux -L "revive-panel-scroll-$$" -f /dev/null "$@"; }
sm new-session -d -s s -x 130 -y 30 "seq -f 'srow-%g' 1 200; sleep 300"
for i in $(seq 1 14); do sm new-window -d -t s: "sleep 300"; done
sm new-window -d -t s: -n asker "$T/bin/codex $T/ask.sh $T/ans9"
sm set-option -p -t s:asker @agent asker9
SMAIL=$T/smail/mailbox.md
mkdir -p "$T/smail/links/fold.example" "$T/smail/panel"
touch "$T/smail/links/fold.example/on"; poller "$T/smail" fold.example
printf 'fold-a\nfold-b\n' >"$T/smail/links/fold.example/names"
frows() { printf '#owner fx\n%s\n%s\n' "%1"$'\x1f'"main:7.0"$'\x1f'"fold-a"$'\x1f'"codex"$'\x1f'"asking"$'\x1f'"/tmp"$'\x1f\x1f'"0"$'\x1f'"1000"$'\x1f'"1" "%2"$'\x1f'"main:7.1"$'\x1f'"fold-b"$'\x1f'"bash"$'\x1f'"shell"$'\x1f'"/tmp"$'\x1f\x1f'"0"$'\x1f'"1000"$'\x1f'"0" >"$T/smail/panel/fold.example.rows"; }
frows
sleep 0.7
sframe() { sm run-shell "COLUMNS=130 LINES=${1:-30} REVIVE_PANEL_TICK=${2:-0} REVIVE_PANEL_PEEK=0 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$SMAIL AGENT_SAY_SSH=$T/deadssh $PANEL --once"; }
plist() { awk '/PANES/{on=1; getline; next} on && / cpu /{exit} on'; } # the list's rows, under its column header
raw=$(sframe 30 0) out=$(plain <<<"$raw")
check "PANES with more rows than room scrolls: ▲, a track with its thumb, ▼ on its right edge" "[[ \$(plist <<<\"\$out\" | head -1) == *▲║ && \$(plist <<<\"\$out\" | tail -1) == *▼║ ]] && plist <<<\"\$out\" | grep -c '▓║$' >/dev/null && plist <<<\"\$out\" | grep -c '░║$' >/dev/null"
check "it keeps to half the room, and every row is still exactly 130 wide" "(( \$(plist <<<\"\$out\" | wc -l) <= 7 )) && [[ \$(awk '{w[length]=1} END{for (k in w) printf \"%s \", k}' <<<\"\$out\") == '130 ' ]]"
check "a question out of view below makes the ▼ blink bold yellow" "plist <<<\"\$raw\" | tail -1 | grep -cF $'\\e[1m\\e[93m\\e[5m▼' >/dev/null && ! plist <<<\"\$raw\" | head -1 | grep -cF $'\\e[93m\\e[5m▲' >/dev/null"
# Dark is the border's colour: PANES has the focus, so bright cyan.
check "and on the next tick it goes dark, as the help page's beacons do" "sframe 30 1 | plist | tail -1 | grep -cF $'\\e[96m▼' >/dev/null && ! sframe 30 1 | plist | grep -cF $'\\e[93m\\e[5m▼' >/dev/null"
# The window with the focus (PANES, to start with) has its border in bright cyan: its title's
# rule, the edges of its rows and its scroll bar's track. The others keep the frame's blue.
check "the focused window's border is bright cyan: its rule, its edges, its scroll bar" "[[ \$(wcols PANES <<<\"\$raw\") == '96 96' ]] && grep -F '▸ PANES' <<<\"\$raw\" | grep -cF $'\\e[96m╠' >/dev/null &&plist <<<\"\$raw\" | grep -cF $'\\e[96m░' >/dev/null"
check "and the others' are the frame's blue, as is the bar under them" "[[ \$(wcols MESSAGES <<<\"\$raw\") == '34 34' ]] &&(( \$(grep -cF $'\\e[96m╠' <<<\"\$raw\") == 1 ))"
check "[⇧J] focus is said once, on the title of the window J goes to next (MESSAGES)" "(( \$(grep -oF '[⇧J] focus' <<<\"\$out\" | wc -l) == 1 )) && grep -q 'MESSAGES ▓▒░═* \[⇧J\] focus ══╤' <<<\"\$out\""
out=$(sframe 80 | plain)
check "with room for every row, no scroll bar" "plist <<<\"\$out\" | grep -c 'asker9' >/dev/null && ! plist <<<\"\$out\" | grep -c '[▲▼░▓]║$' >/dev/null"
# With PANES the only window drawn (a question selected, no room to show it), J has nowhere
# to go, and no title offers it.
aid=$(sm display -p -t s:asker '#{pane_id}')
out=$(sm run-shell "COLUMNS=130 LINES=16 REVIVE_PANEL_SEL=$aid REVIVE_PANEL_PEEK=0 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$SMAIL AGENT_SAY_SSH=$T/deadssh $PANEL --once" | plain)
check "with one window drawn, no [⇧J] focus anywhere" "grep -q '▸ PANES' <<<\"\$out\" && ! grep -q 'QUESTION\|MESSAGES' <<<\"\$out\" && ! grep -qF '[⇧J] focus' <<<\"\$out\""
out=$(sframe 80 | plain)
check "a linked computer's heading counts its panes and the ones that need you" "grep -q 'FOLD.EXAMPLE · linked · 2 panes · 1 needs you' <<<\"\$out\""
# MESSAGES: older messages above the newest; a message not delivered scrolled off the top
# lights the ▲.
{
	printf '## [mailer@elsewhere -> asker9@here 2026-11-09 09:00:00] #m0 (NOT DELIVERED: no such pane)\nlost one\n'
	for i in 1 2 3 4 5 6 7 8 9; do printf '## [mailer@elsewhere -> asker9@here 2026-11-09 10:0%s:00] #m%s\nhello %s\n' "$i" "$i" "$i"; done
} >"$SMAIL"
raw=$(sframe 30 0) out=$(plain <<<"$raw")
mrows() { awk '/MESSAGES/{on=1; next} on && /^╠/{exit} on'; }
check "MESSAGES shows the newest, with a scroll bar beside it" "mrows <<<\"\$out\" | grep -c 'hello 9' >/dev/null && ! mrows <<<\"\$out\" | grep -c 'hello 1 ' >/dev/null && mrows <<<\"\$out\" | head -1 | grep -c '▲│' >/dev/null"
check "a message not delivered, scrolled out of view, makes its ▲ blink" "mrows <<<\"\$raw\" | head -1 | grep -cF $'\\e[1m\\e[93m\\e[5m▲' >/dev/null"
# Folded: the computer is its heading alone, saying how many of its panes need you.
mkdir -p "$REVIVE_DIR/panel/fold" && touch "$REVIVE_DIR/panel/fold/fold.example"
out=$(sframe 80 | plain)
check "a folded computer shows its heading alone, with · 1 needs you" "grep -q 'FOLD.EXAMPLE · linked · 2 panes · 1 needs you' <<<\"\$out\" && ! grep -q 'fold-a' <<<\"\$out\""
rm -f "$REVIVE_DIR/panel/fold/fold.example"
# The keys, in a live panel.
frows
sm new-window -d -t s: -n sp "env REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$SMAIL AGENT_SAY_SSH=$T/deadssh REVIVE_PANEL_REFRESH=1 $PANEL"
sscr() { sm capture-pane -p -t s:sp; }
wait_sp() { for _ in $(seq 1 ${2:-30}); do sscr | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
gone_sp() { for _ in $(seq 1 ${2:-30}); do sscr | grep -cF -- "$1" >/dev/null || return 0; sleep 0.2; done; return 1; }
wait_sp 'C O N T R O L' >/dev/null
# [⇧J] focus, said once, on the title of the window J goes to next; the focused window's
# border in bright cyan (96), the others' the frame's blue (34).
stabs() { sscr | grep -oF '[⇧J] focus' | wc -l; }
scap() { sm capture-pane -e -p -t s:sp; }
check "PANES has the focus to start with: its title is highlighted" "wait_sp '▸ PANES'"
check "and [⇧J] focus is on the peek's title, before its own key" "wait_ok '(( \$(stabs) == 1 ))' && sscr | grep -c 'PEEK · .*\[⇧J\] focus  \[p\] hide' >/dev/null"
# [⇧K] focus the same way, on the window K goes to: from PANES, round to LINKS · SAVES.
ktabs() { sscr | grep -oF '[⇧K] focus' | wc -l; }
check "[⇧K] focus is on LINKS · SAVES's title, where K goes round to" "wait_ok '(( \$(ktabs) == 1 ))' && sscr | grep -c 'LINKS · SAVES ▓▒░═* \[⇧K\] focus ══╣' >/dev/null"
tm_s() { sm send-keys -t s:sp "$@"; }
tm_s J
check "J moves the focus to the peek" "wait_sp '▸ PEEK · ' && ! sscr | grep -cF '▸ PANES' >/dev/null"
check "its border goes bright cyan, PANES's back to the frame's blue" "wait_ok '[[ \$(scap | wcols \"▸ PEEK\") == \"96 96\" && \$(scap | wcols PANES) == \"34 34\" && \$(scap | wcols MESSAGES) == \"34 34\" ]]'"
check "[⇧J] focus moves on, to MESSAGES's title, still once" "wait_ok '(( \$(stabs) == 1 ))' && sscr | grep -c 'MESSAGES ▓▒░═* \[⇧J\] focus ══╤' >/dev/null && ! sscr | grep -c 'PEEK.*\[⇧J\] focus' >/dev/null"
check "and [⇧K] focus to PANES's title" "wait_ok '(( \$(ktabs) == 1 ))' && sscr | grep -c 'PANES ▓▒░═* \[⇧K\] focus ══╣' >/dev/null"
check "where the arrows scroll, and the bar says so (J is on the titles now)" "wait_sp '↑↓ PgUp PgDn scroll' && ! sscr | grep -cF 'Tab next window' >/dev/null"
check "the peek shows the bottom of its pane's screen" "wait_sp 'srow-200'"
tm_s PPage
check "PgUp scrolls the peek back up its screen" "gone_sp 'srow-200' && sscr | grep -c 'srow-1[0-9][0-9]' >/dev/null"
tm_s End
check "and End brings it back to the bottom" "wait_sp 'srow-200'"
tm_s J
check "J: then MESSAGES" "wait_sp '▸ MESSAGES'"
# MESSAGES and LINKS · SAVES share a rule and a │: the half of the rule over the focused one,
# its outer edge, and the │ between them take the focus colour.
check "MESSAGES's border bright cyan: its half of the rule and its left edge, not LINKS's right" "wait_ok '[[ \$(scap | wcols MESSAGES) == \"96 34\" ]]'"
check "[⇧J] focus on LINKS · SAVES's half of the rule" "wait_ok '(( \$(stabs) == 1 ))' && sscr | grep -c 'LINKS · SAVES ▓▒░═* \[⇧J\] focus ══╣' >/dev/null"
tm_s J
check "then LINKS · SAVES" "wait_sp '▸ LINKS · SAVES'"
check "its border bright cyan: its right edge, not MESSAGES's left" "wait_ok '[[ \$(scap | wcols MESSAGES) == \"34 96\" ]]'"
check "and [⇧J] focus on PANES's title, as J goes round" "wait_ok '(( \$(stabs) == 1 ))' && sscr | grep -c 'PANES ▓▒░═* \[⇧J\] focus ══╣' >/dev/null"
check "and [⇧K] focus on MESSAGES's, the one before" "wait_ok '(( \$(ktabs) == 1 ))' && sscr | grep -c 'MESSAGES ▓▒░═* \[⇧K\] focus ══╤' >/dev/null"
tm_s J
check "and round to PANES again" "wait_sp '▸ PANES' && ! sscr | grep -cF '▸ LINKS' >/dev/null"
# K goes back; Tab, Shift-Tab, Right, Left, l and h do nothing.
was=$(sscr | grep -F '▶' | cut -c1-40)
tm_s l h Tab BTab Right Left; sleep 0.7
check "Tab, Shift-Tab, Right, Left, l and h do nothing: the focus and the selection stay" "sscr | grep -cF '▸ PANES' >/dev/null && ! sscr | grep -cF '▸ PEEK' >/dev/null && ! sscr | grep -cF '▸ LINKS' >/dev/null && [[ \$(sscr | grep -F '▶' | cut -c1-40) == \"\$was\" ]]"
tm_s J
check "J moves the focus on" "wait_sp '▸ PEEK · ' && ! sscr | grep -cF '▸ PANES' >/dev/null"
tm_s K
check "and K back" "wait_sp '▸ PANES' && ! sscr | grep -cF '▸ PEEK' >/dev/null"
tm_s K
check "K from PANES goes round to LINKS · SAVES" "wait_sp '▸ LINKS · SAVES' && ! sscr | grep -cF '▸ PANES' >/dev/null"
tm_s J
check "and J round to PANES again" "wait_sp '▸ PANES' && ! sscr | grep -cF '▸ LINKS' >/dev/null"
check "where it's PANES's border in bright cyan again, [⇧J] focus back on the peek" "wait_ok '[[ \$(scap | wcols PANES) == \"96 96\" ]]' && (( \$(stabs) == 1 )) && sscr | grep -c 'PEEK · .*\[⇧J\] focus' >/dev/null"
tm_s End
check "in PANES, End selects the last row and the view follows it off the top" "wait_sp '▶ fold-b' && gone_sp '[0.0]'"
tm_s Home
check "Home goes back to the first" "for _ in \$(seq 1 30); do sscr | grep -c '\[0\.0\] *▶' >/dev/null && break; sleep 0.2; done; sscr | grep -c '\[0\.0\] *▶' >/dev/null"
sel_sp() { for _ in $(seq 1 30); do sscr | grep -c "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
# j and k move inside the focused window: in the peek they scroll it, in PANES they select.
tm_s J; wait_sp '▸ PEEK · ' >/dev/null
tm_s j; sleep 0.7
check "in the peek j scrolls it, and the selection stays" "sscr | grep -c '\[0\.0\] *▶' >/dev/null && sscr | grep -cF '▸ PEEK · ' >/dev/null"
tm_s K; wait_sp '▸ PANES' >/dev/null
tm_s j
check "back in PANES, j moves the selection down" "sel_sp '\[1\.0\] *▶' && sscr | grep -cF '▸ PANES' >/dev/null"
tm_s k
check "and k up" "sel_sp '\[0\.0\] *▶'"
frows # kept fresh: rows over a minute old would mean that computer stopped answering
tm_s End; wait_sp '▶ fold-b' >/dev/null
tm_s Up; wait_sp '▶ fold-a' >/dev/null
top_sp() { for _ in $(seq 1 30); do sscr | grep -c '\[0\.0\] *▶' >/dev/null && return 0; sleep 0.2; done; return 1; } # the first row selected
tm_s Up
check "Up skips an open computer's heading" "gone_sp '▶ fold-a' && ! sscr | grep -cF '▶▒░ FOLD.EXAMPLE' >/dev/null"
tm_s Down
check "and so does Down, back to its first pane, where the bar offers [F]old" "wait_sp '▶ fold-a' && ! sscr | grep -cF '▶▒░ FOLD.EXAMPLE' >/dev/null && wait_sp '[F]old' && sscr | grep -cF '[?] help' >/dev/null"
tm_s f
check "f folds it to its heading line, selected, saying what needs you" "wait_sp '▶▒░ FOLD.EXAMPLE' && wait_sp 'FOLD.EXAMPLE · linked · 2 panes · 1 needs you' && gone_sp 'fold-a' && wait_sp '[F] unfold'"
check "and the fold is kept for next time" "[[ -e $REVIVE_DIR/panel/fold/fold.example ]]"
tm_s Down; top_sp >/dev/null
tm_s Up
check "a folded heading is still a stop for the arrows" "wait_sp '▶▒░ FOLD.EXAMPLE' && wait_sp '[F] unfold'"
tm_s Enter
check "Enter on it unfolds it" "wait_sp 'fold-a' && [[ ! -e $REVIVE_DIR/panel/fold/fold.example ]]"
tm_s Home; top_sp >/dev/null
tm_s f
check "f on this computer's pane does nothing, and opens no box" "sleep 1 && nobox sscr && [[ ! -e $REVIVE_DIR/panel/fold/fold.example ]]"
# A second linked computer: f folds one, F every one, and F again opens them all. This
# computer's panes never fold. F is the help page's secret: the bar offers only [F]old, for one.
mkdir -p "$T/smail/links/later.example"; touch "$T/smail/links/later.example/on"; poller "$T/smail" later.example
printf 'later-a\nlater-b\n' >"$T/smail/links/later.example/names"
lrows() { printf '#owner fx\n%s\n%s\n' "%1"$'\x1f'"main:3.0"$'\x1f'"later-a"$'\x1f'"bash"$'\x1f'"shell"$'\x1f'"/tmp"$'\x1f\x1f'"0"$'\x1f'"1000"$'\x1f'"0" "%2"$'\x1f'"main:3.1"$'\x1f'"later-b"$'\x1f'"bash"$'\x1f'"shell"$'\x1f'"/tmp"$'\x1f\x1f'"0"$'\x1f'"1000"$'\x1f'"0" >"$T/smail/panel/later.example.rows"; }
frows; lrows
folds() { LC_ALL=C ls "$REVIVE_DIR/panel/fold" 2>/dev/null | tr '\n' ' '; }
sleep 2; tm_s End
check "a second linked computer shows its heading" "wait_sp '▶ later-b' 50 && wait_sp 'LATER.EXAMPLE · linked · 2 panes'"
tm_s f
check "f folds just the selected pane's computer" "wait_sp '▶▒░ LATER.EXAMPLE' && gone_sp 'later-a' && sscr | grep -c 'fold-a' >/dev/null && [[ \$(folds) == 'later.example ' ]]"
tm_s F
check "F folds every linked computer" "gone_sp 'fold-a' && gone_sp 'later-a' && wait_sp 'FOLD.EXAMPLE · linked · 2 panes' && [[ \$(folds) == 'fold.example later.example ' ]]"
check "but never this computer's panes" "sscr | grep -c '\[1[0-9]\.0\]' >/dev/null && [[ \$(folds) == 'fold.example later.example ' ]]"
tm_s F
check "F again, with every one folded, opens them all" "wait_sp 'fold-a' && wait_sp 'later-a' && [[ -z \$(folds) ]]"
tm_s Home; sel_sp '\[0\.0\] *▶' >/dev/null
tm_s F
check "F from this computer's pane folds them too, and the selection stays" "gone_sp 'later-a' && gone_sp 'fold-a' && sscr | grep -c '\[0\.0\] *▶' >/dev/null && [[ \$(folds) == 'fold.example later.example ' ]]"
check "on this computer's pane the bar offers no fold" "! sscr | grep -cF '[F]' >/dev/null && sscr | grep -cF '[?] help' >/dev/null"
tm_s F; wait_sp 'later-a' >/dev/null
tm_s q
sm kill-server

# D detaches tmux, the client looking at the panel, but asks first and says it all comes back.
td() { tmux -L "revive-panel-detach-$$" -f /dev/null "$@"; }
td new-session -d -s dt -x 120 -y 40 "env REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
tm new-window -d -t work -n dclient "env -u TMUX tmux -L revive-panel-detach-$$ -f /dev/null attach -t dt"
dscr() { td capture-pane -p -t dt:0; }
wait_d() { for _ in $(seq 1 30); do dscr | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
gone_d() { for _ in $(seq 1 30); do dscr | grep -cF -- "$1" >/dev/null || return 0; sleep 0.2; done; return 1; }
dclients() { td list-clients 2>/dev/null | wc -l; }
wait_d 'C O N T R O L' >/dev/null
check "the key bar offers [D]etach" "wait_d '[D]etach' && (( \$(dclients) == 1 ))"
td send-keys -t dt:0 d
check "D asks first, and says it all comes back" "wait_d 'DETACH TMUX?' && wait_d 'This session will restore even after reboot.' && wait_d 'No, stay' && wait_d 'Yes, detach'"
td send-keys -t dt:0 Escape
check "Esc keeps you here" "gone_d 'DETACH TMUX?' && wait_d 'detach cancelled' && (( \$(dclients) == 1 ))"
unbarred dscr 'detach cancelled' >/dev/null
sleep 0.3; td send-keys -t dt:0 D; wait_d 'DETACH TMUX?' >/dev/null; td send-keys -t dt:0 1
check "and so does No" "gone_d 'DETACH TMUX?' && barred dscr 'detach cancelled' && (( \$(dclients) == 1 ))"
sleep 0.3; td send-keys -t dt:0 D; wait_d 'DETACH TMUX?' >/dev/null; td send-keys -t dt:0 2
check "Yes detaches: the client is gone, the session and the panel still run" "for _ in \$(seq 1 30); do (( \$(dclients) == 0 )) && break; sleep 0.2; done; (( \$(dclients) == 0 )) && td has-session -t dt && wait_d 'C O N T R O L'"
td kill-server; tm kill-window -t work:dclient 2>/dev/null

# Windows numbered from 1 (base-index 1), as on the keyboard's row: 0 is window 10, since
# there's no window 0. (The suite's own tmux has a window 0, where 0 picks it.)
tn() { tmux -L "revive-panel-ten-$$" -f /dev/null "$@"; }
tn new-session -d -s ten -x 160 -y 40 "sleep 300" \; set -g base-index 1 \; move-window -s ten:0 -t ten:1
tn new-window -d -t ten:10 -n tenth "sleep 300"
tn new-window -d -t ten:2 -n tp "env REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
tscr() { tn capture-pane -p -t ten:tp; }
wait_t() { for _ in $(seq 1 30); do tscr | grep -cF -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
wait_t '[10.0]' >/dev/null
tn send-keys -t ten:tp 0
check "with no window 0, 0 selects window 10" "wait_t '[10.0] ▶'"
tn send-keys -t ten:tp 1
check "and 1 still window 1" "for _ in \$(seq 1 30); do tscr | grep -c '\[1\.0\] *▶' >/dev/null && break; sleep 0.2; done; tscr | grep -c '\[1\.0\] *▶' >/dev/null"
# Left to itself, a panel starts with the peek hidden: its title only, offering [P]eek.
tn send-keys -t ten:tp q; sleep 0.5
tn new-window -d -t ten:3 -n tq "env -u REVIVE_PANEL_PEEK REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
check "by default the peek starts hidden, its title offering [P]eek" "for _ in \$(seq 1 30); do tn capture-pane -p -t ten:tq | grep -c 'PEEK · .*\[P\]eek' >/dev/null && break; sleep 0.2; done; tn capture-pane -p -t ten:tq | grep -c 'PEEK · .*\[P\]eek' >/dev/null && ! tn capture-pane -p -t ten:tq | grep -cF '[p] hide' >/dev/null"
# P shows the peek for the selected pane only: another selected, it hides again.
tq() { tn capture-pane -p -t ten:tq; }
wait_tq() { for _ in $(seq 1 30); do tq | grep -c -- "$1" >/dev/null && return 0; sleep 0.2; done; return 1; }
tn send-keys -t ten:tq 1; wait_tq '\[1\.0\] *▶' >/dev/null; tn send-keys -t ten:tq p
check "P shows the peek for the selected pane" "wait_tq 'PEEK · .*\[p\] hide'"
tn send-keys -t ten:tq 0
check "another pane selected, it hides again by itself" "wait_tq '\[10\.0\] *▶' && wait_tq 'PEEK · .*\[P\]eek' && ! tq | grep -cF '[p] hide' >/dev/null"
tn send-keys -t ten:tq p
check "and P shows it for that one" "wait_tq 'PEEK · .*\[p\] hide'"
# The tip under it changes every TIP_SECS (30; 1 here), to the next one, its key coloured as
# the key bar's.
tn new-window -d -t ten:4 -n tr "env -u REVIVE_PANEL_PEEK REVIVE_PANEL_TIP_SECS=1 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $PANEL"
# Each look takes one capture, coloured: the [U]pdate tip's line, plain and coloured, from it.
tip_u() { for _ in $(seq 1 150); do tn capture-pane -e -p -t ten:tr >"$T/tip.cap"; grep -qF 'Revive on all open sessions. Some user sessions require a manual update.' "$T/tip.cap" && return 0; sleep 0.2; done; return 1; }
tip_u
check "the tip moves on to the next one: [U]pdate" "sed 's/\x1b\[[0-9;]*m//g' $T/tip.cap | grep -c '^║  *\[U\]pdate Revive on all open sessions\. Some user sessions require a manual update\.  *║\$' >/dev/null"
check "its key in the key bar's colours" "grep -F 'Revive on all open sessions' $T/tip.cap | grep -cF \$'\\e[93mU' >/dev/null"
tn kill-server


echo "older bash"
# A server's bash can be as old as 4.2 (CentOS 7; tmux-revive needs 4). 4.2 has no namerefs
# (local -n), and before 4.4 set -u calls an empty array unset, so "${a[@]}" or "${a[*]}" of
# one stops the panel. panel.sh and help.sh (the ? page, sourced by it) pass names by ${!name},
# printf -v and eval, and guard every array expansion: ${a[@]+"${a[@]}"}, ${a[*]-}. unguarded:
# the lines (not comments) that don't.
unguarded() {
	grep -HnE '\$\{[A-Za-z_][A-Za-z0-9_]*\[[@*]\]' "$ROOT/scripts/panel.sh" "$ROOT/scripts/help.sh" | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#' |
		sed -E 's/\$\{([A-Za-z_][A-Za-z0-9_]*)\[@\]\+"\$\{\1\[@\]/OK/g; s/\$\{[A-Za-z_][A-Za-z0-9_]*\[\*\]-\}?/OK/g' |
		grep -E '\$\{[A-Za-z_][A-Za-z0-9_]*\[[@*]\]'
}
namerefs() { grep -nE '^[^#]*\b(local|declare|typeset)( +-[a-zA-Z]+)* +-[a-zA-Z]*n' "$ROOT/scripts/panel.sh" "$ROOT/scripts/help.sh"; }
check "panel.sh and help.sh have no local -n (bash 4.2 has none)" '[[ -z $(namerefs) ]]'
check "they guard every array expansion (an empty one is unset under set -u before bash 4.4)" '[[ -z $(unguarded) ]]'
# Nor a negative subscript (a[-1]): bash 4.2 can't unset or set one.
negsub() { grep -nE '^[^#]*\[-[0-9]+\]' "$ROOT/scripts/panel.sh" "$ROOT/scripts/help.sh"; }
check "nor a negative subscript (bash 4.2 has none to unset or set)" '[[ -z $(negsub) ]]'
# Nor an array declared with no value (local -a L): bash 4.3 calls even ${#L[@]} of it unset.
bare_arrays() {
	grep -HnE '^[[:space:]]*(local|declare)( +-[a-zA-Z]+)* +-[a-zA-Z]*[aA]' "$ROOT/scripts/panel.sh" "$ROOT/scripts/help.sh" |
		sed -E 's/"[^"]*"//g; s/=\([^)]*\)/=/g; s/#.*//' |
		awk '{ for (i = 3; i <= NF; i++) if ($i ~ /^[A-Za-z_][A-Za-z0-9_]*$/) { print; next } }'
}
check "nor an array declared with no value (bash 4.3 calls it unset)" '[[ -z $(bare_arrays) ]]'
# Nor bash 5's clock read bare: EPOCHREALTIME and EPOCHSECONDS are unset before it (${X:-...}).
bare_epoch() { grep -HnE '^[^#]*EPOCH(REALTIME|SECONDS)' "$ROOT/scripts/panel.sh" "$ROOT/scripts/help.sh" | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#' | sed -E 's/\$\{EPOCH(REALTIME|SECONDS):-//g; s/\[\[ -n \$\{EPOCHREALTIME:-\} \]\]//g' | grep -E 'EPOCH(REALTIME|SECONDS)'; }
check "nor bash 5's clock read bare (EPOCHREALTIME is unset before 5)" '[[ -z $(bare_epoch) ]]'
# REVIVE_TEST_OLD_BASH="BASH...": each of these bashes (a 4.2, a 4.3) draws a frame and gives a
# linked computer its rows, with nothing on stderr. Without it this is skipped (said, not passed).
if [[ -z ${REVIVE_TEST_OLD_BASH:-} ]]; then
	echo "  SKIPPED a frame under bash 4.2 and 4.3: set REVIVE_TEST_OLD_BASH to their paths"
else
	tob() { tmux -L "revive-panel-old-$$" -f /dev/null "$@"; }
	tob new-session -d -s old -x 130 -y 40 "sleep 300"
	tob split-window -d -t old "sleep 300"
	for ob in $REVIVE_TEST_OLD_BASH; do
		ov=$("$ob" -c 'echo "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"')
		for om in --once --rows; do
			tob run-shell "COLUMNS=130 LINES=40 REVIVE_PANEL_PEEK=0 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX $ob $ROOT/scripts/panel.sh $om >$T/old.out 2>$T/old.err; echo \$? >$T/old.rc"
			check "bash $ov: panel.sh $om runs, nothing on stderr" "[[ \$(cat $T/old.rc) == 0 && -s $T/old.out && ! -s $T/old.err ]]"
			[[ $om == --once ]] && check "bash $ov: the frame shows both panes, edge to edge" "[[ \$(plain <$T/old.out | grep -c 'sleep *▸ running') == 2 ]] && plain <$T/old.out | tail -1 | grep -c '^╚═.*╝\$' >/dev/null && [[ \$(plain <$T/old.out | wc -l) == 40 ]]"
		done
	done
	# Right and Left end their sequence, so J after them moves the focus to a question. Before
	# bash 5 [@-~] went by the locale's collation, missed the C and D, and the J was read into
	# the sequence and lost (panel.sh sets globasciiranges, or LC_COLLATE=C on 4.2).
	for ob in $REVIVE_TEST_OLD_BASH; do
		ov=$("$ob" -c 'echo "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"')
		tob new-window -d -t old -n ask "$T/bin/codex $T/ask.sh $T/oldans"
		tob set-option -p -t old:ask @agent asker
		tob new-window -d -t old -n op "env -u LC_ALL -u LC_COLLATE LANG=en_US.UTF-8 REVIVE_DIR=$REVIVE_DIR AGENT_SAY_MAILBOX=$AGENT_SAY_MAILBOX REVIVE_PANEL_REFRESH=1 $ob $ROOT/scripts/panel.sh"
		for _ in $(seq 1 20); do tob capture-pane -p -t old:op | grep -c '▶ asker' >/dev/null && break; tob send-keys -t old:op Down; sleep 0.4; done
		tob send-keys -t old:op Tab Right Left; sleep 0.7; tob send-keys -t old:op J
		check "bash $ov: J after Right and Left moves the focus to the question" "wait_ok 'tob capture-pane -p -t old:op | grep -c \"▸ QUESTION · asker\" >/dev/null'"
		tob kill-window -t old:op; tob kill-window -t old:ask
	done
	tob kill-server
fi

echo "$pass passed, $fail failed"
((fail == 0))

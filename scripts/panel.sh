#!/usr/bin/env bash
# tmux-revive panel: a live, BBS-style control panel for every pane. It shows what each pane
# runs, whether an agent is working, waiting on you or asking a question, its CPU, memory and
# git state, with agent-say messages, links and saves underneath. Keys act on the selected pane.
#
#   panel.sh            run it (redraws every couple of seconds)
#   panel.sh --once     draw one frame to stdout and exit (tests, a quick look)
#   panel.sh --rows     this computer's panes as rows for another computer's panel (over a link)
#   panel.sh --peek %ID N   the last N lines of that pane's screen, for another computer's peek
#   panel.sh --keys %ID KEY...   keys for a question on that pane, sent from another computer's panel
#   panel.sh --paste %ID HEX     a written answer for that question, pasted unsent (the same)
#   panel.sh --keys-peek %ID N KEY...   --keys, then that pane's last N lines once they've landed
#   panel.sh --serve %ID N       keys, written answers and looks for that pane, a line each on its
#                                input, for the whole of an answer (one connection, not one a key)
#   panel.sh --show %ID  retired: changes nothing, and fails (an older computer's J asked for it)
#   panel.sh --asking   the panes whose agent is asking a question now: id, place, name (daemon.sh)
#   panel.sh --running  each pane's shell or program, agents left out: id, place, state, command, name (daemon.sh)
#
# REVIVE_PANEL_POPUP=1 (set by @revive-panel-key) closes the panel after O opens a pane, since a
# popup would otherwise sit on top of the pane it opened.
set -uo pipefail
# Pattern ranges ([a-z], [@-~]) go by character code, as bash 5 has them, never by the locale's
# collation: before 5 they followed it, and under en_US.UTF-8 [@-~] missed the C of a Right
# key, so the key after it was read into the sequence and lost. 4.3 has globasciiranges; 4.2
# needs LC_COLLATE=C, kept to this shell (LC_ALL, which would override it, becomes LC_CTYPE, so
# widths and drawing stay as they are).
if ! shopt -s globasciiranges 2>/dev/null; then
	[[ -n ${LC_ALL:-} ]] && { export LC_CTYPE=$LC_ALL LANG=${LANG:-$LC_ALL}; unset LC_ALL; }
	LC_COLLATE=C
	export -n LC_COLLATE
fi
# shellcheck source=common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

# Everything it keeps (other computers' rows and screens) is for this user only. common.sh sets
# this too; it's said again here because the cache holds what's on other computers' screens.
umask 077

ONCE=0 ROWS=0 PEEKMODE=0 KEYSMODE=0 PASTEMODE=0 SHOWMODE=0 ASKMODE=0 RUNMODE=0
[[ ${1:-} == --once ]] && ONCE=1
[[ ${1:-} == --rows ]] && ROWS=1
[[ ${1:-} == --asking ]] && ASKMODE=1
[[ ${1:-} == --running ]] && RUNMODE=1
if [[ ${1:-} == --peek ]]; then
	# Asked for by another computer: nothing but a pane id and a line count gets through.
	[[ ${2:-} =~ ^%[0-9]+$ && ${3:-} =~ ^[1-9][0-9]?$ ]] && (($3 <= 60)) ||
		{ echo "usage: panel.sh --peek %PANE LINES (1-60)" >&2; exit 2; }
	PEEKMODE=1 PEEK_ID=$2 PEEK_N=$3
fi
# --keys is checked key by key once key_ok is defined, before anything is sent.
[[ ${1:-} == --keys ]] && KEYSMODE=1
[[ ${1:-} == --keys-peek ]] && KEYSMODE=2
[[ ${1:-} == --paste ]] && PASTEMODE=1
[[ ${1:-} == --serve ]] && PEEKMODE=2
[[ ${1:-} == --show ]] && SHOWMODE=1

# Widths below are counted in characters, which needs a UTF-8 locale.
if [[ $(locale charmap 2>/dev/null) != UTF-8 ]]; then
	for l in C.UTF-8 en_US.UTF-8; do
		[[ $(LC_ALL=$l locale charmap 2>/dev/null) == UTF-8 ]] && { export LC_ALL=$l; break; }
	done
fi

# ------------------------------------------------------------------ asked for by another computer
# A linked computer's panel asks for a pane's screen (--peek) and, while it answers a question
# there, sends it keys and written answers (--keys, --keys-peek, --paste, --serve). Each is
# answered here, before the rest of the panel is read, so an ask costs no more than it must:
# bash reads a script only as far as it runs it. Everything that goes to a pane is checked here
# (key_ok, paste_ok), whatever the computer that sent it checked first.
# Folder and pane names, process names, mail from linked machines and ssh errors can carry
# escape sequences (an OSC 52 clipboard write, a faked screen). clean drops C0, DEL and C1
# controls from the named variables, so only the panel's own colour codes reach the terminal.
# Bidi overrides and zero-width characters go too (U+200B-200F, U+202A-202E, U+2066-2069):
# they would make a name read differently from what it is, or hide text in plain sight.
C1="" ZW=""
for i in {128..159}; do printf -v c '\\xc2\\x%x' "$i"; printf -v c "$c"; C1+=$c; done # UTF-8 bytes
for c in 80{8b,8c,8d,8e,8f,aa,ab,ac,ad,ae} 81{a6,a7,a8,a9}; do printf -v c '\\xe2\\x%s\\x%s' "${c:0:2}" "${c:2}"; printf -v c "$c"; ZW+=$c; done
# Arrays and variables passed by name go by ${!name}, printf -v and eval (the name only, never
# a value, in eval's text), not local -n: bash 4.2 has no namerefs. Every "${a[@]}" that can be
# empty is ${a[@]+"${a[@]}"}, and "${a[*]}" is ${a[*]-}: bash before 4.4 calls an empty array
# unset under set -u (CentOS 7 has 4.2). test/panel.sh checks both.
clean() { # clean VAR...
	local _cl_n _cl_s
	for _cl_n; do
		_cl_s=${!_cl_n-} _cl_s=${_cl_s//[[:cntrl:]]/} _cl_s=${_cl_s//[$C1]/} _cl_s=${_cl_s//[$ZW]/}
		printf -v "$_cl_n" %s "$_cl_s"
	done
}
blank_tail() { # blank_tail ARRAY: more than 3 blank rows at its end cut to 1
	local _bt_n _bt_k _bt_l
	eval "_bt_n=\${#$1[@]}"
	_bt_k=$_bt_n
	while ((_bt_k)) && eval "_bt_l=\${$1[_bt_k - 1]}" && [[ -z ${_bt_l//[[:space:]]/} ]]; do ((_bt_k--)); done
	((_bt_n - _bt_k > 3)) && eval "$1=(\"\${$1[@]:0:_bt_k+1}\")"
	return 0
}
# Keys for a question, as they travel: tmux key names from a short list, or literal text as
# lit:HEX. Hex, so no shell on the way, here or on a linked computer, can read anything into
# it. Checked before a command line is built from them, and again where they're sent.
# No Escape: in Claude Code's question it cancels, and the agent is told you declined.
KEY_RE='^(Up|Down|Left|Right|Home|End|PPage|NPage|IC|DC|Enter|Tab|BTab|BSpace|Space|C-[a-z])$'
key_ok() { # key_ok TOKEN: may it be sent? A lit: token's text -> LIT (64 characters at most)
	local h=${1#lit:} i esc="" t
	LIT=""
	[[ $1 =~ $KEY_RE ]] && return 0
	[[ $1 == lit:* && $h =~ ^([0-9a-f]{2}){1,192}$ ]] || return 1
	for ((i = 0; i < ${#h}; i += 2)); do
		[[ ${h:i:2} =~ ^([01].|7f)$ ]] && return 1 # no C0 controls (NUL least of all), no DEL
		esc+="\\x${h:i:2}"
	done
	printf -v LIT '%b' "$esc"
	t=$LIT
	clean t # and no C1 controls, bidi overrides or zero-width characters
	[[ -n $LIT && $t == "$LIT" && ${#LIT} -le 64 ]]
}
keys_send() { # keys_send %ID TOKEN...: to a pane on this computer, every token checked first
	local id=$1 k
	shift
	for k; do key_ok "$k" || return 2; done
	for k; do
		key_ok "$k"
		if [[ $k == lit:* ]]; then tm send-keys -t "$id" -l -- "$LIT" || return 1
		else tm send-keys -t "$id" "$k" || return 1; fi
	done
}
# A written answer (free_answer) goes as one paste, hex like a lit: token, and is checked the
# same way here and where it's pasted: text with line breaks and tabs, no other control
# characters, PASTE_MAX bytes at most.
PASTE_MAX=40000
paste_ok() { # paste_ok HEX: may it be pasted? Its text -> PASTE
	local h=$1 esc t
	PASTE=""
	((${#h} >= 2 && ${#h} % 2 == 0 && ${#h} <= 2 * PASTE_MAX)) && [[ $h =~ ^[0-9a-f]+$ ]] || return 1
	paste_hex "$h" || return 1
	printf -v PASTE '%b' "$ESC"
	# No C1 controls, bidi overrides or zero-width characters (clean), and something to paste.
	t=${PASTE//[$'\t\n']/} esc=$t
	clean t
	[[ $t == "$esc" && -n ${PASTE//[[:space:]]/} ]]
}
paste_hex() { # paste_hex HEX -> ESC: as \xHH escapes; fails on a control character but LF and tab, or DEL
	ESC=""
	[[ $1 =~ ^(..)*(0[0-8]|0[b-f]|1.|7f) ]] && return 1
	ESC=$(sed 's/../\\x&/g' <<<"$1")
}
paste_send() { # paste_send %ID HEX: to a pane on this computer, as a bracketed paste, not submitted
	local b="revive-answer-$$"
	paste_ok "$2" || return 2
	printf '%s' "$PASTE" | tm load-buffer -b "$b" - || return 1
	# -p: marked as a paste (the agent asked for that), so a line break isn't Enter; -r: as
	# LF, which tmux would otherwise turn into CR; -d: the buffer goes with it.
	tm paste-buffer -p -r -d -b "$b" -t "$1"
}
pane_here() { grep -qxF -- "$1" <<<"$(tm list-panes -a -F '#{pane_id}' 2>/dev/null)"; }
# peek_lines %ID N -> PL: the pane's bottom N rows exactly, blank ones included (a $( ) would
# drop those), cleaned; many blank rows under its last text cut to one (see peek_rows).
peek_lines() {
	local -a L=()
	local i start l
	PL=()
	mapfile -t L < <(tm capture-pane -p -t "$1" 2>/dev/null)
	blank_tail L
	start=$((${#L[@]} - $2))
	((start < 0)) && start=0
	for ((i = start; i < ${#L[@]}; i++)); do
		l=${L[i]}
		clean l
		PL+=("$l")
	done
}
# peek_settled %ID N -> PL: the same once the keys just sent have landed: looked at every 30 ms
# until a look is the one before it again, 0.3 s at most.
peek_settled() {
	local i last="" now
	for ((i = 0; i < 10; i++)); do
		sleep 0.03
		peek_lines "$1" "$2"
		printf -v now '%s\n' ${PL[@]+"${PL[@]}"}
		[[ $now == "$last" ]] && break
		last=$now
	done
}
# serve %ID N: one ssh connection for a whole answer (CHAN_SINCE). Requests come one a line:
#   keys KEY...   keys for the question, 1 to 16, each one key_ok takes
#   paste HEX     a written answer, as --paste takes it
#   peek          the screen alone
# Each is answered with a line, sent, screen, gone (no such pane), bad (not a request it takes)
# or fail (tmux didn't take it), and the number of the pane's bottom rows that follow it (its
# screen, once the keys have landed). The screen goes first, unasked. It ends when its input
# does, or after half an hour with no request. A request is read 90001 characters at most, and
# a row sent 1000 at most (the panel there takes 4096, and shows 500).
serve_reply() { # serve_reply %ID N WORD [now|settled]
	local i
	PL=()
	[[ ${4:-} == now ]] && peek_lines "$1" "$2"
	[[ ${4:-} == settled ]] && peek_settled "$1" "$2"
	for i in "${!PL[@]}"; do PL[i]=${PL[i]:0:1000}; done
	printf '%s %d\n' "$3" "${#PL[@]}"
	((${#PL[@]})) && printf '%s\n' ${PL[@]+"${PL[@]}"}
	return 0
}
serve() {
	local id=$1 n=$2 req k
	local -a a=()
	if pane_here "$id"; then serve_reply "$id" "$n" screen now; else serve_reply "$id" "$n" gone; fi
	while IFS= read -r -n 90001 -t 1800 req; do
		((${#req} <= 90000)) || { serve_reply "$id" "$n" bad; break; }
		read -ra a <<<"$req"
		case ${a[0]:-} in
		peek)
			((${#a[@]} == 1)) || { serve_reply "$id" "$n" bad; continue; }
			if pane_here "$id"; then serve_reply "$id" "$n" screen now; else serve_reply "$id" "$n" gone; fi ;;
		keys)
			((${#a[@]} >= 2 && ${#a[@]} <= 17)) || { serve_reply "$id" "$n" bad; continue; }
			for k in ${a[@]+"${a[@]:1}"}; do key_ok "$k" || { serve_reply "$id" "$n" bad; continue 2; }; done
			pane_here "$id" || { serve_reply "$id" "$n" gone; continue; }
			if keys_send "$id" ${a[@]+"${a[@]:1}"}; then serve_reply "$id" "$n" sent settled; else serve_reply "$id" "$n" fail; fi ;;
		paste)
			((${#a[@]} == 2)) && paste_ok "${a[1]}" || { serve_reply "$id" "$n" bad; continue; }
			pane_here "$id" || { serve_reply "$id" "$n" gone; continue; }
			if paste_send "$id" "${a[1]}"; then serve_reply "$id" "$n" sent settled; else serve_reply "$id" "$n" fail; fi ;;
		*) serve_reply "$id" "$n" bad ;;
		esac
	done
	exit 0
}
if ((PEEKMODE == 1)); then
	pane_here "$PEEK_ID" || exit 1 # no such pane
	peek_lines "$PEEK_ID" "$PEEK_N"
	((${#PL[@]})) && printf '%s\n' ${PL[@]+"${PL[@]}"}
	exit 0
fi
if ((PEEKMODE == 2)); then
	shift
	[[ ${1:-} =~ ^%[0-9]+$ && ${2:-} =~ ^[1-9][0-9]?$ ]] && (($# == 2 && $2 <= 60)) ||
		{ echo "usage: panel.sh --serve %PANE LINES (1-60)" >&2; exit 2; }
	serve "$1" "$2"
fi
if ((KEYSMODE == 1)); then
	# Asked for by another computer's panel: a pane id, then keys from the short list only.
	shift
	[[ ${1:-} =~ ^%[0-9]+$ ]] && (($# >= 2 && $# <= 17)) ||
		{ echo "usage: panel.sh --keys %PANE KEY... (1-16 keys)" >&2; exit 2; }
	for k in "${@:2}"; do key_ok "$k" || { echo "panel.sh --keys: not a key it sends" >&2; exit 2; }; done
	pane_here "$1" || exit 1
	keys_send "$@" && echo sent
	exit
fi
if ((KEYSMODE == 2)); then
	# The same, then the pane's bottom N rows once the keys have landed (as --peek gives them),
	# after a line that says they were sent: one ask where it took two (KPEEK_SINCE).
	shift
	[[ ${1:-} =~ ^%[0-9]+$ && ${2:-} =~ ^[1-9][0-9]?$ ]] && (($# >= 3 && $# <= 18 && $2 <= 60)) ||
		{ echo "usage: panel.sh --keys-peek %PANE LINES (1-60) KEY... (1-16 keys)" >&2; exit 2; }
	for k in "${@:3}"; do key_ok "$k" || { echo "panel.sh --keys-peek: not a key it sends" >&2; exit 2; }; done
	pane_here "$1" || exit 1
	keys_send "$1" "${@:3}" || exit 1
	echo sent
	peek_settled "$1" "$2"
	((${#PL[@]})) && printf '%s\n' ${PL[@]+"${PL[@]}"}
	exit 0
fi
if ((PASTEMODE)); then
	# The same, for a written answer: a pane id, then its text as hex, checked by paste_ok.
	shift
	[[ ${1:-} =~ ^%[0-9]+$ ]] && (($# == 2)) || { echo "usage: panel.sh --paste %PANE HEX" >&2; exit 2; }
	paste_ok "$2" || { echo "panel.sh --paste: not text it pastes" >&2; exit 2; }
	pane_here "$1" || exit 1
	paste_send "$1" "$2" && echo sent
	exit
fi

# shellcheck source=help.sh
source "$(dirname "${BASH_SOURCE[0]}")/help.sh" # the ? page

ASAY="$REVIVE_ROOT/bin/agent-say"
AMAIL="${AGENT_SAY_MAILBOX:-${XDG_STATE_HOME:-$HOME/.local/state}/agent-say/mailbox.md}"
ASTATE=$(dirname "$AMAIL")
DIR=$(revive_dir)
REFRESH=${REVIVE_PANEL_REFRESH:-2}
# REVIVE_PANEL_NOW=EPOCH: the clock stands still there, for this panel (and --once) only, so a
# test's frames are the same every time: the banner's time, how long a pane has waited, when a
# limit lifts. Never for what other computers and the daemon ask of this one.
NOW_PIN=${REVIVE_PANEL_NOW:-}
[[ $NOW_PIN =~ ^[0-9]{1,12}$ ]] || NOW_PIN=""
((ROWS || PEEKMODE || KEYSMODE || PASTEMODE || SHOWMODE || ASKMODE || RUNMODE)) && NOW_PIN=""
now_s() { NOW=${NOW_PIN:-${EPOCHSECONDS:-$(date +%s)}}; } # now_s -> NOW: the time, in seconds
young() { # young FILE: changed under a minute ago, as find -mmin -1 says (by NOW_PIN's clock when set)
	[[ -n $NOW_PIN ]] || { [[ -n $(find "$1" -mmin -1 2>/dev/null) ]]; return; }
	local m
	m=$(stat -c %Y -- "$1" 2>/dev/null || stat -f %m -- "$1" 2>/dev/null) || return 1
	now_s
	((NOW - m < 60))
}
CLK=$(getconf CLK_TCK 2>/dev/null || echo 100)
HOST=$(hostname -s 2>/dev/null || uname -n)
# This tmux-revive's version (the installer puts VERSION next to it), or nothing if unknown.
# Linked computers report theirs in --rows, and one older than this is shown out of date.
VER_RE='^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}$'
VERSION=$(head -n 1 "${REVIVE_VERSION_FILE:-$REVIVE_ROOT/VERSION}" 2>/dev/null | head -c 32)
[[ $VERSION =~ $VER_RE ]] || VERSION=""
ver_lt() { # ver_lt A B: is version A older than B?
	local -a a=() b=()
	local i
	IFS=. read -ra a <<<"$1"
	IFS=. read -ra b <<<"$2"
	for i in 0 1 2; do
		((10#${a[i]} < 10#${b[i]})) && return 0
		((10#${a[i]} > 10#${b[i]})) && return 1
	done
	return 1
}

# ------------------------------------------------------------------ colours
e=$'\e'
R="$e[0m" B="$e[1m" DIM="$e[2m" BLINK="$e[5m" REV="$e[7m"
SELBG="$e[48;5;236m" # the selected row's faint background, with the focus in PANES
# A question's highlighted choice, and the tab it highlights (Submit, Next): bold bright text
# on a teal band. A fixed colour, not the palette's, so it shows on any (a palette blue was
# hard to see on some); reverse video made the text the dark background, the band darker.
QBAND="$e[48;5;31m"
BLU="$e[34m" BBLU="$e[94m" CYN="$e[36m" BCYN="$e[96m" MAG="$e[35m" BMAG="$e[95m"
YEL="$e[33m" BYEL="$e[93m" GRN="$e[32m" BGRN="$e[92m" BRED="$e[91m" BWHT="$e[97m" GRY="$e[90m"
BGBLU="$e[44m"
FRAME="$BLU"

# ------------------------------------------------------------------ drawing
# The helpers a frame is built from leave their result in a variable named after them (REP,
# FLD, PADV...) rather than printing it: a $( ) costs a fork, and a frame took hundreds.
rep() { printf -v REP '%*s' "$2" ''; REP=${REP// /$1}; } # rep CHAR N -> REP
fld() { # fld TEXT WIDTH -> FLD: plain text cut or padded to exactly WIDTH characters
	local s=${1:0:$2}
	printf -v FLD '%s%*s' "$s" $(($2 - ${#s})) ''
}
vlen() { # visible length of a string holding colour codes -> VLEN
	local s=$1
	while [[ $s =~ $e\[[0-9\;]*m ]]; do s=${s//"${BASH_REMATCH[0]}"/}; done
	VLEN=${#s}
}
padv() { # padv TEXT WIDTH -> PADV: a coloured string padded (or cut) to WIDTH visible characters
	vlen "$1"
	if ((VLEN > $2)); then trim_colored "$1" "$2"; PADV=$TRIM; else printf -v PADV '%s%*s' "$1" $(($2 - VLEN)) ''; fi
}
OUT=()
line() { OUT+=("$1"); }
row() { # row CONTENT [WIDTH]: one line inside the frame, cut or padded to the inner width.
	# A row whose visible width is known already (the artwork, a peek line) says so, and isn't
	# measured again: measuring a row of many colours is most of what drawing it costs.
	# RBAR set (a scroll bar's cell, from sbar): the row is one narrower and the cell sits
	# against the frame's right edge. ROWL and ROWR: the colours of its left and right edges,
	# the focus colour on the rows of the window that has the focus.
	local c=$1 pad w=$IW
	[[ -n $RBAR ]] && w=$((IW - 1))
	if [[ -n ${2:-} ]]; then VLEN=$2; else vlen "$c"; fi
	((VLEN > w)) && { trim_colored "$c" "$w"; c=$TRIM VLEN=$w; }
	printf -v pad '%*s' $((w - VLEN)) ''
	line "$ROWL║$R $c$pad ${RBAR:+$RBAR$R}$ROWR║$R"
}
RBAR="" ROWL=$FRAME ROWR=$FRAME
# sbar HEIGHT TOTAL OFFSET UP DOWN [COLOUR] -> SB[0..HEIGHT-1]: a BBS scroll bar for a window
# HEIGHT rows tall showing TOTAL rows from OFFSET down: ▲, a ░ track with a ▓ thumb sized and
# placed by the view, ▼. Nothing when it all fits. UP or DOWN 1: something waiting on you is
# out of view that way, and that arrow blinks bold yellow: lit one tick, dark the next (as the
# help page's beacons), so it blinks even where the terminal ignores the blink code.
sbar() {
	local h=$1 n=$2 o=$3 c=${6:-$FRAME} hot up dn t s p i
	SB=()
	((n > h && h > 0)) || return 0
	if ((TICK % 2)); then hot=$c; else hot=$B$BYEL$BLINK; fi
	up="$c▲" dn="$c▼"
	(($4)) && up="$hot▲"
	(($5)) && dn="$hot▼"
	if ((h == 1)); then
		if (($4 && !$5)) || ((o >= n - h)); then SB=("$up$R"); else SB=("$dn$R"); fi
		return 0
	fi
	SB[0]="$up$R" SB[h - 1]="$dn$R"
	t=$((h - 2))
	s=$((t * h / n))
	((s < 1)) && s=1
	p=$((((t - s) * o * 2 / (n - h) + 1) / 2))
	for ((i = 0; i < t; i++)); do
		if ((i >= p && i < p + s)); then SB[i + 1]="$c▓$R"; else SB[i + 1]="$c░$R"; fi
	done
}
# A section title on a solid blue band that fades into the black on both sides: shading as
# a short transition between two colours, the way the artpack groups used it.
# A question waiting on you gets the band in magenta, the colour of the asking state.
tab() { local c=${2:-4}; TAB="$e[3${c}m░▒▓$e[4${c}m$B$BWHT $1 $R$e[3${c}m▓▒░$R"; } # tab TITLE [COLOUR 0-7] -> TAB
# seg TAB HINT KEYS WIDTH BORDER -> SEG: a divider's run, WIDTH wide, in BORDER: ═, the title
# band, ═ up to the keys at its right end, ══. HINT goes before the keys; short of room it's
# all that's kept, and shorter still it's cut.
seg() {
	local k=$3 a r
	[[ -n $2 ]] && k="$2${k:+  $k}"
	vlen "$1"; a=$VLEN
	r=$(($4 - a - 6))
	vlen "$k"
	((VLEN > r)) && [[ -n $2 ]] && { k=$2; vlen "$k"; }
	((VLEN > r)) && { if ((r > 1)); then trim_colored "$k" "$r"; k=$TRIM VLEN=$r; else k="" VLEN=0; fi; }
	if [[ -n $k ]]; then rep ═ $(($4 - a - VLEN - 5)); SEG="$5═$1$5$REP$R $k $5══"
	else rep ═ $(($4 - a - 1)); SEG="$5═$1$5$REP"; fi
}
# sectk TITLE KEYS [COLOUR [BORDER [HINT]]]: a divider with a title, and the keys for that
# section at its right end, HINT ("[⇧J] focus") first. BORDER: its rule's colour (FRAME).
sectk() {
	local b=${4:-$FRAME}
	tab "$1" "${3:-4}"
	seg "$TAB" "${5:-}" "$2" $((W - 2)) "$b"
	line "$b╠$SEG$b╣$R"
}
sect() { sectk "$1" "" "${2:-4}" "${3:-}" "${4:-}"; } # sect TITLE [COLOUR [BORDER [HINT]]]
# sect2 SPLIT-AT JOIN TITLE COLOUR BORDER HINT TITLE COLOUR BORDER HINT: a divider over two
# windows side by side, each half as sect's, joined at SPLIT-AT by a ╤ in JOIN's colour.
sect2() {
	local l
	tab "$3" "$4"
	seg "$TAB" "$6" "" $(($1 + 1)) "$5"
	l="$5╠$SEG$2╤"
	tab "$7" "$8"
	seg "$TAB" "${10}" "" $((W - $1 - 4)) "$9"
	line "$l$SEG$9╣$R"
}

# Block letters for the banner, three rows each.
declare -A GLYPH=(
	[R]="█▀▄|█▀▄|▀ ▀" [E]="█▀▀|█▀▀|▀▀▀" [V]="█ █|▀▄▀| ▀ " [I]="▀█▀| █ |▀▀▀"
)
banner_rows() { # banner_rows WORD -> BANNER[0..2]
	local w=$1 i r g parts
	BANNER=("" "" "")
	for ((i = 0; i < ${#w}; i++)); do
		g=${GLYPH[${w:i:1}]}
		IFS='|' read -ra parts <<<"$g"
		for r in 0 1 2; do BANNER[r]+="${parts[r]} "; done
	done
}
banner_rows REVIVE

# The big banner: five rows of block letters, white fading through cyan to blue, with a
# blue ░ drop shadow one cell down and right, the way the old ANSI groups drew them.
declare -A BIG=(
	[R]="█████▄|██   █|█████▀|██  ▀▄|██   █" [E]="██████|██    |█████ |██    |██████"
	[V]="██  ██|██  ██|▐█  █▌| ▀██▀ |  ▀▀  " [I]="██|██|██|██|██"
	[H]="██  ██|██  ██|██████|██  ██|██  ██" [L]="██    |██    |██    |██    |██████"
	[P]="█████▄|██   █|█████▀|██    |██    "
)
big_banner() { # big_banner WORD [COLOUR x5] -> BIG_ROWS[0..5]: a colour for each row, top down
	local w=$1 i r c ch up cur out parts
	shift
	local -a G=("" "" "" "" "") shade=("$B$BWHT" "$B$BCYN" "$B$BCYN" "$CYN" "$BBLU")
	(($#)) && shade=("$@")
	for ((i = 0; i < ${#w}; i++)); do
		IFS='|' read -ra parts <<<"${BIG[${w:i:1}]}"
		for r in 0 1 2 3 4; do G[r]+="${parts[r]} "; done
	done
	G[5]=""
	BIG_ROWS=()
	for r in 0 1 2 3 4 5; do
		out="" cur=""
		for ((c = 0; c <= ${#G[0]}; c++)); do
			ch=${G[r]:c:1} up=" "
			((r > 0 && c > 0)) && up=${G[r - 1]:c-1:1}
			if [[ -n $ch && $ch != " " ]]; then
				[[ $cur == L ]] || { out+="$R${shade[r]}"; cur=L; }
				out+=$ch
			elif [[ -n $up && $up != " " ]]; then
				[[ $cur == S ]] || { out+="$R$BLU"; cur=S; }
				out+="░"
			else
				out+=" "
			fi
		done
		BIG_ROWS+=("$out$R")
	done
}
big_banner REVIVE

# The CRT's prompt shows the system it's running on.
case $OS in
Darwin) OSP="macos% " ;;
*BSD) OSP="bsd$ " ;;
Linux) if grep -qi microsoft /proc/version 2>/dev/null; then OSP="wsl$ "; else OSP="linux$ "; fi ;;
*) OSP="$ " ;;
esac

monitor() { # monitor WORKING ASKING AGENTS -> MON[0..5]: a little CRT, its screen live
	local cur=" " msg col g=$GRY
	((TICK % 2)) || cur="█"
	if (($2)); then msg="$2 NEED YOU" col="$B$BMAG$BLINK"
	elif (($1)); then msg="$1 working" col=$BYEL
	else msg="$3 AI idle" col=$BGRN; fi
	fld " $OSP$cur" 11
	cur=$FLD
	fld " $msg" 11
	MON=(
		"$g▄▄▄▄▄▄▄▄▄▄▄▄▄$R"
		"$g█$R$BGRN$cur$R$g█$R"
		"$g█$R$col$FLD$R$g█$R"
		"$g▀▀▀▀▀▀▀▀▀▀▀▀▀$R"
		"$g     ▄█▄     $R"
		"$g  ▀▀▀▀▀▀▀▀▀  $R"
	)
}

spark() { # spark WIDTH -> SPARK: CPU history as a ▁▂▃▅▇ graph, newest on the right
	local w=$1 i v max=10 lvl out="" bars=(▁ ▂ ▃ ▄ ▅ ▆ ▇ █)
	# All of it while it's no wider than the graph: ${A[@]: -w} gives nothing at all until the
	# history holds w, so the graph sat flat for minutes after the panel opened.
	local -a h=(${CPU_HIST[@]+"${CPU_HIST[@]}"})
	((${#h[@]} > w)) && h=(${CPU_HIST[@]+"${CPU_HIST[@]: -$w}"})
	for v in ${h[@]+"${h[@]}"}; do ((v > max)) && max=$v; done
	for ((i = ${#h[@]}; i < w; i++)); do out+="$GRY▁"; done
	for v in ${h[@]+"${h[@]}"}; do
		lvl=$((v * 7 / max))
		if ((lvl <= 1)); then out+="$BLU"; elif ((lvl <= 3)); then out+="$BBLU"; elif ((lvl <= 5)); then out+="$BCYN"; else out+="$BYEL"; fi
		out+=${bars[lvl]}
	done
	SPARK=$out$R
}
CPU_HIST=()

# ------------------------------------------------------------------ artwork
# Scenes drawn to whatever space is free, so the panel fills its pane at any size. One is
# picked at random when the panel opens (REVIVE_PANEL_ART=<name> picks one), A cycles them.
# Each scene moves in two or three places at most, so the panel stays calm to look at.
SCENES=(city mountains space circuit grid)
TITLES=("night city" "mountains" "deep space" "circuit board" "neon grid")
SCENE=$((RANDOM % ${#SCENES[@]}))
for i in "${!SCENES[@]}"; do [[ ${SCENES[i]} == "${REVIVE_PANEL_ART:-}" ]] && SCENE=$i; done
BGBLK="$e[40m" BGGRY="$e[100m"

# A canvas of characters and colours, filled by a scene and turned into rows by emit.
canvas() { ART_W=$1 ART_H=$2 CH=() CO=(); }
put() { # put ROW COL CHAR COLOUR (off the canvas: ignored)
	(($1 >= 0 && $1 < ART_H && $2 >= 0 && $2 < ART_W)) || return 0
	CH[$1 * ART_W + $2]=$3 CO[$1 * ART_W + $2]=$4
}
rnd() { SEED=$(((SEED * 1103515245 + 12345) & 2147483647)) RV=$((SEED >> 8)); } # same seed, same picture
emit() { # -> ART rows, switching colour only where it changes
	# Only the cells drawn on are visited (put sets CH and CO together); the empty sky between
	# them goes in as one run of spaces. Visiting every cell made the art most of a frame.
	local r=0 c=0 i x out="" cur="" pad
	ART=()
	for i in "${!CO[@]}"; do
		while ((i / ART_W > r)); do
			if ((c < ART_W)); then
				[[ -z $cur ]] || out+=$R
				printf -v pad '%*s' $((ART_W - c)) ''
				out+=$pad
			fi
			ART+=("$out$R") out="" cur="" c=0 r=$((r + 1))
		done
		x=$((i % ART_W))
		if ((x > c)); then
			[[ -z $cur ]] || out+=$R cur=""
			printf -v pad '%*s' $((x - c)) ''
			out+=$pad
		fi
		[[ ${CO[i]} == "$cur" ]] || { cur=${CO[i]}; out+="$R$cur"; }
		out+=${CH[i]:- } c=$((x + 1))
	done
	for (( ; r < ART_H; r++)); do
		if ((c < ART_W)); then
			[[ -z $cur ]] || out+=$R
			printf -v pad '%*s' $((ART_W - c)) ''
			out+=$pad
		fi
		ART+=("$out$R") out="" cur="" c=0
	done
}
stars() { # stars ROWS ONE-IN-N: sky dust in the top ROWS rows, holding still
	local r c
	for ((r = 0; r < $1; r++)); do
		for ((c = 0; c < ART_W; c++)); do
			rnd
			((RV % $2)) && continue
			if ((RV / 7 % 9 == 0)); then put $r $c "*" "$BWHT"
			elif ((RV % 3 == 0)); then put $r $c "·" "$GRY"
			else put $r $c "." "$BLU"; fi
		done
	done
}
twinkle() { # twinkle N ROWS: N stars in the top ROWS rows that take turns shining
	local k r c
	for ((k = 0; k < $1; k++)); do
		rnd; r=$((RV % ($2 > 0 ? $2 : 1))); rnd; c=$((RV % ART_W))
		if (((AT + k) % 2)); then put $r $c "*" "$BWHT"; else put $r $c "·" "$GRY"; fi
	done
}
# Every how many frames each scene (as SCENES) looks the same again: city, mountains and circuit
# only blink, on odd and even frames (AT % 2). Space's comet and the grid's clouds travel, so
# theirs (0) is too long to keep. A scene whose animation changes must change its number here.
ART_LOOP=(2 2 0 2 0)
declare -A ART_MEMO=() ART_ROWS=()
art() { # art WIDTH HEIGHT [still] -> ART rows of the current scene; "still" stops its animation
	local k i n
	if [[ ${3:-} == still ]]; then AT=0; else AT=$TICK; fi
	# The same frame again (a redraw that only moved the selection, or a scene come round to a
	# frame it drew already) is kept, not redrawn: drawing one is most of what a frame costs.
	i=$AT
	((ART_LOOP[SCENE])) && i=$((AT % ART_LOOP[SCENE]))
	k="$SCENE $1 $2 $i"
	if [[ -n ${ART_MEMO[$k]+set} ]]; then
		ART=() n=${ART_MEMO[$k]}
		for ((i = 0; i < n; i++)); do ART+=("${ART_ROWS[$k:$i]}"); done
		return
	fi
	canvas "$1" "$2"
	SEED=$((7919 * (SCENE + 1)))
	((ART_W > 0 && ART_H > 0)) && "scene_${SCENES[SCENE]}"
	emit
	((${#ART_MEMO[@]} > 6)) && ART_MEMO=() ART_ROWS=()
	ART_MEMO[$k]=${#ART[@]}
	for i in "${!ART[@]}"; do ART_ROWS[$k:$i]=${ART[i]}; done
}

scene_city() { # towers with lit windows under the stars; one star and two windows change
	local W=$ART_W H=$ART_H
	local x=0 bw bh top body r c lit k i
	local -a wr=() wc=() wb=()
	stars "$H" 23
	twinkle 1 $((H / 2))
	put $((H > 4)) $((W * 4 / 5)) "●" "$BYEL"
	while ((x < W)); do
		rnd; bw=$((3 + RV % 6))
		rnd; bh=$((H / 3 + RV % (H - H / 3 + 1)))
		((bh < 1)) && bh=1
		rnd; if ((RV % 2)); then top=$BLU body="$e[44m"; else top=$GRY body=$BGGRY; fi
		for ((c = x; c < x + bw && c < W; c++)); do
			put $((H - bh)) $c "▄" "$top"
			for ((r = H - bh + 1; r < H; r++)); do
				rnd; lit=0
				if (((c - x) % 2)); then
					((RV % 3 == 0)) && lit=1
					wr+=("$r") wc+=("$c") wb+=("$body")
				fi
				if ((lit)); then put $r $c "▪" "$body$BYEL"; else put $r $c " " "$body"; fi
			done
		done
		rnd; x=$((x + bw + RV % 2))
	done
	# Two windows somewhere in town, one light on while the other is off.
	for ((k = 0; k < 2 && ${#wr[@]}; k++)); do
		rnd; i=$((RV % ${#wr[@]}))
		if (((AT + k) % 2)); then put "${wr[i]}" "${wc[i]}" "▪" "${wb[i]}$BYEL"; else put "${wr[i]}" "${wc[i]}" " " "${wb[i]}"; fi
	done
}

tri() { # tri X PERIOD AMPLITUDE -> TRI: a triangle wave from 0 up to AMPLITUDE and back
	local per=$2 x h
	((per < 2)) && per=2
	x=$((($1 % per + per) % per)) h=$((per / 2))
	TRI=$(((x < h ? x : per - x) * $3 / h))
}

# Pixel art at twice the height: each cell is two pixels, a ▀ in the top one's colour over the
# bottom one's. Colours are the 16 ANSI ones (0-15); -1 is empty sky, left for the stars.
pixel_cell() { # pixel_cell ROW COL TOP BOTTOM
	local t=$3 b=$4 tf bb
	((t < 0 && b < 0)) && return
	tf=$((t < 8 ? 30 + t : 82 + t)) bb=$((b < 8 ? 40 + b : 92 + b))
	if ((t == b)); then put "$1" "$2" " " "$e[${bb}m"
	elif ((t < 0)); then put "$1" "$2" "▄" "$e[$((b < 8 ? 30 + b : 82 + b))m"
	elif ((b < 0)); then put "$1" "$2" "▀" "$e[${tf}m"
	else put "$1" "$2" "▀" "$e[${tf};${bb}m"; fi
}

scene_mountains() { # a snow-capped range under the moon, dark wooded hills in front
	local W=$ART_W H=$ART_H
	local PH=$((H * 2)) c r k k2 n v jag=0 win=-1 top bot P
	local -a pk=() ph=() ps=() far=() near=() tree=() snow=() back=() lit=()
	stars "$H" 19
	twinkle 2 $((H / 3))
	rnd; put 0 $((W / 8 + RV % (W * 3 / 4 + 1))) "●" "$BWHT"
	# The range: two to four big peaks, each a rough cone, roughened a little column by column.
	rnd; n=$((2 + RV % 3))
	for ((k = 0; k < n; k++)); do
		rnd; pk+=($((k * W / n + RV % (W / n + 1))))
		rnd; ph+=($((PH * 55 / 100 + RV % (PH * 35 / 100 + 1))))
		rnd; ps+=($((6 + RV % 6))) # tenths of a pixel down per column: steep, not cliffs
	done
	rnd; P=$((RV % 97))
	for ((c = 0; c < W; c++)); do
		# The peak standing tallest here decides the light: the side toward the moon (left of
		# its summit) is lit, the other side in shadow.
		v=0 k=0
		for ((k2 = 0; k2 < n; k2++)); do
			r=$((ph[k2] - (c > pk[k2] ? c - pk[k2] : pk[k2] - c) * ps[k2] / 10))
			((r > v)) && v=$r k=$k2
		done
		lit+=($((c <= pk[k])))
		# A dim range further back, for distance.
		tri $((c + P * 3)) $((W / 4 + 9)) $((PH / 7)); back+=($((PH * 3 / 10 + TRI)))
		rnd; jag=$((jag + RV % 3 - 1)); ((jag > 2)) && jag=2; ((jag < -2)) && jag=-2
		v=$((v + jag)); ((v > PH - 1)) && v=$((PH - 1)); ((v < 2)) && v=2
		far+=("$v")
		rnd; snow+=($((2 + RV % 3)))
		# Wooded hills in front, and the ragged tops of their trees.
		tri $((c + P)) $((W / 3 + 5)) $((PH / 8)); v=$((PH / 7 + TRI))
		near+=("$v")
		rnd; tree+=($((v + RV % 3)))
	done
	rnd; ((W > 20)) && win=$((W / 5 + RV % (W * 3 / 5)))
	for ((r = 0; r < H; r++)); do
		for ((c = 0; c < W; c++)); do
			mpix $((PH - 1 - 2 * r)) $c; top=$MP
			mpix $((PH - 2 - 2 * r)) $c; bot=$MP
			pixel_cell $r $c $top $bot
		done
	done
}
mpix() { # mpix HEIGHT COL -> MP: the colour of that pixel of the mountain scene
	local y=$1 c=$2
	if ((y < near[c])); then
		if ((c == win && y == near[c] - 3)); then MP=11; else MP=2; fi # one lit window
	elif ((y < tree[c])); then MP=2
	elif ((y < far[c])); then
		# Snow on the high peaks; moonlit side bright, shadow side dim.
		if ((far[c] - y <= snow[c] && far[c] > PH * 6 / 10)); then
			((lit[c])) && MP=15 || MP=7
		else
			((lit[c])) && MP=12 || MP=4
		fi
	elif ((y < back[c])); then MP=8
	else MP=-1; fi
}

scene_space() { # a ringed planet, starfields and a comet crossing over time
	local W=$ART_W H=$ART_H
	local pr=$((H / 2)) pc=$((W / 4)) rad r c dx dy cx cr k tail=("=" "-" "-" "·" "·")
	rad=$((H * 2 / 5)); ((rad < 1)) && rad=1
	stars "$H" 11
	twinkle 2 "$H"
	for ((r = pr - rad; r <= pr + rad; r++)); do
		for ((c = pc - 2 * rad; c <= pc + 2 * rad; c++)); do
			dx=$((c - pc)) dy=$(((r - pr) * 2))
			((dx * dx + dy * dy <= 4 * rad * rad)) || continue
			if ((dx < -rad / 2)); then put $r $c "█" "$BCYN"; elif ((dx < rad / 2)); then put $r $c "▓" "$CYN"; else put $r $c "▒" "$BLU"; fi
		done
	done
	for ((c = pc - 4 * rad; c <= pc + 4 * rad; c++)); do
		dx=$((c - pc)); ((dx < 0)) && dx=$((-dx))
		((dx > 2 * rad - 1)) && put $pr $c "─" "$BYEL"
	done
	cr=$((H / 4)) cx=$((AT * 3 % (W + 12) - 6))
	put $cr $cx "*" "$BWHT"
	for ((k = 1; k <= 5; k++)); do
		if ((k <= 2)); then put $cr $((cx - k)) "${tail[k - 1]}" "$BCYN"; else put $cr $((cx - k)) "${tail[k - 1]}" "$BLU"; fi
	done
}

scene_circuit() { # traces turning corners, chips and three blinking LEDs
	local W=$ART_W H=$ART_H
	local n k r c len vl i blink=0
	local -a lr=() lc=()
	n=$((W * H / 28 + 1))
	for ((k = 0; k < n; k++)); do
		rnd; r=$((RV % H)); rnd; c=$((RV % W)); rnd; len=$((3 + RV % 12)); rnd; vl=$((RV % (H / 2 + 1)))
		put $r $c "●" "$GRN"
		for ((i = 1; i < len; i++)); do put $r $((c + i)) "─" "$GRN"; done
		if ((vl)); then
			put $r $((c + len)) "┐" "$GRN"
			for ((i = 1; i < vl; i++)); do put $((r + i)) $((c + len)) "│" "$GRN"; done
		fi
		put $((r + (vl ? vl : 0))) $((c + len)) "●" "$BGRN"
		lr+=($((r + (vl ? vl : 0)))) lc+=($((c + len)))
	done
	for ((k = 0; k < 2 && H >= 3; k++)); do
		rnd; r=$((1 + RV % (H - 2))); rnd; c=$((RV % W))
		for ((i = 0; i < 8; i++)); do
			put $((r - 1)) $((c + i)) "┬" "$GRY"
			put $r $((c + i)) "▓" "$GRY"
			put $((r + 1)) $((c + i)) "┴" "$GRY"
		done
	done
	# Three LEDs that ended up on the board blink; the rest stay lit.
	for ((k = 0; k < ${#lr[@]} && blink < 3; k++)); do
		r=${lr[k]} c=${lc[k]}
		((r >= 0 && r < H && c >= 0 && c < W)) || continue
		if (((blink + AT) % 2)); then put $r $c "●" "$BGRN"; else put $r $c "●" "$BRED"; fi
		((blink++))
	done
}


cloud() { # cloud ROW COL WIDTH COLOUR: a thin streak, puffs along its top, flat underneath
	local i
	for ((i = 0; i < $3; i++)); do
		rnd
		((i > 1 && i < $3 - 2 && RV % 3)) && put "$1" $(($2 + i)) "▄" "$4"
		put $(($1 + 1)) $(($2 + i)) "▀" "$4"
	done
}

scene_grid() { # a striped sun setting behind a neon floor, streaks of cloud in a dusk sky
	local W=$ART_W H=$ART_H
	local hz=$((H / 2)) cx=$((W / 2)) sr r c d dx dy k x col
	((hz < 1)) && hz=1
	sr=$hz; ((sr > W / 5)) && sr=$((W / 5)); ((sr < 1)) && sr=1
	# Clouds first, so the sun sits in front of them and its stripes stay whole. The first
	# two drift slowly, as a whole; the rest hold still. Near the sun they catch its light.
	local n k cr cc cw ccol
	n=$((W / 25 + 2))
	for ((k = 0; k < n && hz >= 3; k++)); do
		rnd; cr=$((RV % (hz - 2))); rnd; cw=$((8 + RV % 14)); rnd; cc=$((RV % (W + cw) - cw))
		((k < 2)) && cc=$(((cc + AT / 2 + cw) % (W + cw) - cw)) # a column every other frame
		dx=$((cc + cw / 2 - cx)); ((dx < 0)) && dx=$((-dx))
		if ((dx < 3 * sr)); then ccol=$BMAG; elif ((dx < 6 * sr)); then ccol=$MAG; else ccol=$GRY; fi
		cloud "$cr" "$cc" "$cw" "$ccol"
	done
	for ((r = hz - sr; r < hz; r++)); do
		dy=$(((hz - r) * 2))
		if ((r < hz - sr * 2 / 3)); then col=$BYEL; elif ((r < hz - sr / 3)); then col=$BRED; else col=$BMAG; fi
		# The stripes are gaps in the sun, cleared so nothing behind shows through them.
		# The row on the horizon is never a gap, so the sun sits on it; a sun too small for
		# stripes (the banner's) has none.
		((sr >= 4 && hz - r >= 2 && (hz - r) <= sr / 2 + 1 && (hz - r) % 2 == 0)) && col=""
		for ((c = cx - 2 * sr; c <= cx + 2 * sr; c++)); do
			dx=$((c - cx))
			((dx * dx + dy * dy <= 4 * sr * sr)) || continue
			if [[ -n $col ]]; then put $r $c "█" "$col"; else put $r $c " " ""; fi
		done
	done
	for ((c = 0; c < W; c++)); do put $hz $c "─" "$BMAG"; done
	for ((r = hz + 1; r < H; r++)); do
		d=$((r - hz))
		if ((d == 1 || d == 3 || d == 6 || d == 10 || d == 15 || d == 21)); then
			for ((c = 0; c < W; c++)); do put $r $c "─" "$MAG"; done
		fi
		for ((k = -20; k <= 20; k++)); do
			x=$((cx + k * (d * 3 + 2)))
			if ((k < 0)); then put $r $x "/" "$BMAG"; elif ((k > 0)); then put $r $x "\\" "$BMAG"; else put $r $x "│" "$BMAG"; fi
		done
	done
}

meter() { # meter PERCENT -> METER: five shaded cells, retro style
	local p=${1%.*} out="" i lvl
	p=${p:-0}
	for ((i = 0; i < 5; i++)); do
		lvl=$((p - i * 20))
		if ((lvl >= 20)); then out+="█"; elif ((lvl >= 13)); then out+="▓"; elif ((lvl >= 7)); then out+="▒"; elif ((lvl > 0)); then out+="░"; else out+="·"; fi
	done
	METER=$out
}
human() { # KB -> HUMAN: 412M / 1.2G
	local k=$1
	if ((k >= 1048576)); then printf -v HUMAN '%d.%dG' $((k / 1048576)) $((k % 1048576 * 10 / 1048576))
	elif ((k >= 1024)); then printf -v HUMAN '%dM' $((k / 1024))
	else printf -v HUMAN '%dK' "$k"; fi
}

# ------------------------------------------------------------------ gathering
declare -A PCHILD=() PARGS=() PRSS=() PCPU=() PPAR=() PUID=() INPANE=() TICKS_PREV=() GIT=() GIT_T=()
X_SSH=() X_WHERE=()
T_PREV=""
SHELLS=" sh bash zsh fish dash ksh tcsh csh nu "
# shell_job PANE_PID -> SJOB: what a pane tmux calls a shell is running in front, or nothing.
# tmux names a pane after its foreground process, so "bash backup.sh" (and the zip under it)
# looked like a shell at its prompt. The terminal's foreground job tells: a shell running a
# script or a -c command is a program, named after the script; a bare shell (bash, su -) isn't.
shell_job() {
	local fg w a
	SJOB=""
	if [[ -r /proc/$1/stat ]]; then
		read -r a </proc/"$1"/stat || return 0
		a=${a##*) } # past the command name, which may hold spaces
		read -r _ _ _ _ _ fg _ <<<"$a"
	else
		fg=$(ps -o tpgid= -p "$1" 2>/dev/null)
		fg=${fg// /}
	fi
	[[ $fg =~ ^[0-9]+$ && $fg != "$1" && -n ${PARGS[$fg]:-} ]] || return 0
	read -ra a <<<"${PARGS[$fg]}"
	w=${a[0]##*/}
	[[ $SHELLS == *" ${w#-} "* ]] || return 0
	for w in ${a[@]+"${a[@]:1}"}; do
		[[ $w == -c ]] && { SJOB=${a[0]##*/}; SJOB="${SJOB#-} -c"; return 0; }
		[[ $w == -* ]] && continue
		SJOB=${w##*/}
		return 0
	done
}
# An agent asking you something: a permission prompt or a multiple-choice question. Claude
# Code's last step of a question, "Review your answers", has no footer: named here, or Enter
# on a multi-select's Submit seemed to answer it, and the panel stopped there. Its "Ready to
# submit your answers?" line is gone in newer ones: its "1. Submit answers" choice is still there.
# Codex's dialogs end in key hints instead: "enter select · esc back", "Enter select, Esc cancel".
# OpenCode's permission ask: "△ Permission required" over "Allow once   Always allow   Reject".
# OpenCode's question ends in key hints too: "↑↓ select  enter submit  esc dismiss" (enter
# confirm with more than one; toggle, edit or done in a multi-select; esc close while typing).
# Working, OpenCode says "esc interrupt".
# Pi's dialog footer (trust, model, session pickers) says "escape/ctrl+c cancel"; its work
# border says "── ⠸ Working ──".
Q_RE='do you want to|would you like to|allow (once|always)|\(y/n\)|\[y/n\]|enter to select|esc to cancel|trust (this|the) folder|yes, proceed|press enter to continue|ready to submit your answers|[0-9]\. submit answers|enter (select|confirm|submit|choose|toggle|edit|done)[^[:alnum:]]{1,8}esc (back|cancel|close|dismiss)|△ permission required|escape/ctrl\+c cancel'
W_RE='esc to interrupt|ctrl\+c to interrupt|esc interrupt|─+.*[[:space:]]Working[[:space:]].*─+'
# The line a question's dialog starts under: a horizontal rule, or the top of a box.

agent_kind() { # agent_kind ARGS -> AKIND: claude/codex/cursor/crush/gemini/opencode/pi or nothing (as agent-say does)
	local -a w=()
	AKIND=""
	case " $1 " in
	*app-server*) ;;
	*/claude\ * | " claude "* | *" claude --"*) AKIND=claude ;;
	*/codex\ * | " codex "*) AKIND=codex ;;
	*cursor-agent*) AKIND=cursor ;;
	*/crush\ * | " crush "*) AKIND=crush ;;
	*/gemini\ * | *" gemini "*) AKIND=gemini ;;
	*/opencode\ * | " opencode "*)
		# OpenCode's TUI alone: opencode, then nothing, a flag or a folder. Not its subcommands
		# (serve, run, session...), nor opencode-pty.
		read -ra w <<<"$1"
		[[ ${w[0]##*/} == opencode && (${#w[@]} == 1 || ${w[1]} == [-/.~]*) ]] && AKIND=opencode ;;
	*/pi\ * | " pi "*)
		# Pi's TUI alone: no subcommand (install, list, auth, mcp...), no one-shot or non-TUI
		# mode (-p/--print, --mode, --export, --list-models, --help, --version).
		read -ra w <<<"$1"
		if [[ ${w[0]##*/} == pi ]]; then
			case " install remove uninstall update list config auth mcp help " in
			*" ${w[1]:-} "*) ;;
			*)
				local i a ok=1
				for ((i = 1; i < ${#w[@]}; i++)); do
					a=${w[i]}
					case $a in
					--) break ;;
					-p | --print | --print=* | --mode | --mode=* | --export | --export=* | --list-models | --list-models=* | --help | -h | --version | -v) ok=0; break ;;
					esac
				done
				((ok)) && AKIND=pi ;;
			esac
		fi ;;
	esac
}

# One running as another user (in root's tmux, a pane where root ran su - USER) keeps it in its
# own config, which its environment names, readable here only as root: looked for there again
# every 30 s until found.
declare -A CL_EREC=() CL_EREC_T=() CL_TROK=()
claude_record() { # claude_record PID -> RECORD: Claude Code's session record for it, or nothing
	local f e
	local -a d=()
	RECORD=""
	for f in "$HOME"/.claude*/sessions/"$1".json ${CLAUDE_CONFIG_DIR:+"$CLAUDE_CONFIG_DIR/sessions/$1.json"}; do
		[[ -f $f ]] && { RECORD=$f; return; }
	done
	[[ $1 =~ ^[0-9]+$ && -r /proc/$1/environ ]] || return 0
	if [[ -z ${CL_EREC[$1]:-} ]] && { [[ -z ${CL_EREC_T[$1]:-} ]] || ((SECONDS - CL_EREC_T[$1] >= 30)); }; then
		CL_EREC_T[$1]=$SECONDS
		while IFS= read -r -d '' e; do
			case $e in
			CLAUDE_CONFIG_DIR=/*) d=("${e#*=}" ${d[@]+"${d[@]}"}) ;;
			HOME=/*) d+=("${e#*=}/.claude") ;;
			esac
		# 2> before <: the other way round, a file gone or unreadable (the process ended since)
		# is reported to the screen before stderr is put away.
		done 2>/dev/null <"/proc/$1/environ"
		for f in ${d[@]+"${d[@]}"}; do
			own_plain "$f/sessions/$1.json" "$(stat -c %u "/proc/$1" 2>/dev/null)" && { CL_EREC[$1]=$f/sessions/$1.json; break; }
		done
	fi
	[[ -n ${CL_EREC[$1]:-} && -f ${CL_EREC[$1]} ]] && RECORD=${CL_EREC[$1]}
	return 0
}
# own_plain FILE UID: FILE is UID's, reached by no symbolic link. Its user says where those
# files are (its environment), so nothing of anyone else's is read for it.
own_plain() {
	[[ -f $1 && $2 =~ ^[0-9]+$ && "$(realpath -e -- "$1" 2>/dev/null)" == "$1" && "$(stat -c %u -- "$1" 2>/dev/null)" == "$2" ]]
}
# The account an agent is signed in to, for ACCOUNT: the part of its address before the @, cut
# to 12. A Claude Code's config folder holds it (.claude.json, oauthAccount), and the folder is
# the one its environment names (CLAUDE_CONFIG_DIR), else .claude in its home, read once for
# each process. The default folder's may be in the home itself, as ~/.claude.json. A Codex's is
# in its sign-in (auth.json, the address its id_token names) in its CODEX_HOME, else .codex in
# its home; signed in with an API key it has none. Claude Code writes its file often, so a file
# is looked at no more than every 30 s, and read again only when its size or time has changed
# since. Another user's is read only when it is that user's own and reached by no symbolic
# link, as their records are.
# Its plan comes from the same file, read with it (PLAN): what it was when a usage limit was
# hit, against what it is now, says an upgrade has lifted it (see limit_look).
declare -A CL_CDIR=() CX_CDIR=() CL_ACCT=() CL_ASTAMP=() CL_AT=() CL_PLAN=() CL_PFILE=()
acct_read() { # acct_read PID FILE JQ-FILTER PLAN-FILTER -> ACCT: the account FILE names, PLAN: its plan, or nothing
	local f=$2 e p st
	if [[ -z ${CL_AT[$f]:-} ]] || ((SECONDS - CL_AT[$f] >= 30)); then
		CL_AT[$f]=$SECONDS
		st=$(fstamp "$f")
		if [[ $st != "${CL_ASTAMP[$f]:-}" ]]; then
			CL_ASTAMP[$f]=$st CL_ACCT[$f]="" CL_PLAN[$f]=""
			if [[ -n $st ]] && { [[ ${PUID[$1]:-$UID} == "$UID" ]] || own_plain "$f" "${PUID[$1]}"; }; then
				IFS=$'\x1f' read -r e p < <(jq -r "[(first($3) // \"\"), (first($4) // \"\")] | map(tostring | gsub(\"[\\u0000-\\u001f]\"; \"\")) | join(\"\\u001f\")" -- "$f" 2>/dev/null)
				e=${e%%@*} e=${e:0:12}
				[[ $e =~ ^[A-Za-z0-9._+-]+$ ]] && CL_ACCT[$f]=$e
				p=${p//[^A-Za-z0-9._\/:+-]/_} CL_PLAN[$f]=${p:0:80}
			fi
		fi
	fi
	ACCT=${CL_ACCT[$f]:-} PLAN=${CL_PLAN[$f]:-}
	return 0
}
# A Claude Code's plan: the name its account's plan goes by and its limits' tiers, and whether
# it may go on past a limit on extra usage. A Codex's: the plan its id_token names.
CL_PLAN_JQ='.oauthAccount // empty | [.planDisplayName, .organizationRateLimitTier, .userRateLimitTier, .seatTier, .hasExtraUsageEnabled] | map(. // "-" | tostring) | join("/")'
CX_TOKEN_JQ='.tokens.id_token // empty | strings | split(".")[1] // empty
		| gsub("-"; "+") | gsub("_"; "/") | . + ("=" * ((4 - length % 4) % 4)) | @base64d | fromjson?'
CX_PLAN_JQ="$CX_TOKEN_JQ"' | ."https://api.openai.com/auth".chatgpt_plan_type // empty | strings'
CL_ACCT_JQ='.oauthAccount.emailAddress // empty | strings'
claude_acct() { # claude_acct PID -> ACCT: its account's name, PLAN: its plan, or nothing
	local d="" h="" e f
	ACCT="" PLAN=""
	if [[ -z ${CL_CDIR[$1]:-} ]]; then
		if [[ $1 =~ ^[0-9]+$ && -r /proc/$1/environ ]]; then
			while IFS= read -r -d '' e; do
				case $e in
				CLAUDE_CONFIG_DIR=/*) d=${e#*=} ;;
				HOME=/*) h=${e#*=} ;;
				esac
			done 2>/dev/null <"/proc/$1/environ"
			# Its plan as Claude Code itself keeps it: with no CLAUDE_CONFIG_DIR, in the home's
			# .claude.json (one in .claude may be an old copy).
			[[ -z $d && -n $h ]] && CL_PFILE[$1]=$h/.claude.json
			[[ -n $d || -z $h ]] || d=$h/.claude
		else
			# No environment to read (macOS): the folder its record is in, if one is found.
			claude_record "$1"
			[[ -n $RECORD ]] && d=${RECORD%/sessions/*}
		fi
		d=${d%/}
		[[ -n $d ]] || return 0
		CL_CDIR[$1]=$d
	fi
	d=${CL_CDIR[$1]}
	f=$d/.claude.json
	[[ ! -f $f && $d == */.claude ]] && f=${d%/.claude}/.claude.json
	if [[ -n ${CL_PFILE[$1]:-} && ${CL_PFILE[$1]} != "$f" && -f ${CL_PFILE[$1]} ]]; then
		acct_read "$1" "${CL_PFILE[$1]}" "$CL_ACCT_JQ" "$CL_PLAN_JQ"
		e=$PLAN
		acct_read "$1" "$f" "$CL_ACCT_JQ" "$CL_PLAN_JQ"
		PLAN=$e
	else
		acct_read "$1" "$f" "$CL_ACCT_JQ" "$CL_PLAN_JQ"
	fi
}
codex_acct() { # codex_acct PID -> ACCT: its account's name, PLAN: its plan, or nothing
	local d="" h="" e
	ACCT="" PLAN=""
	if [[ -z ${CX_CDIR[$1]:-} ]]; then
		if [[ $1 =~ ^[0-9]+$ && -r /proc/$1/environ ]]; then
			while IFS= read -r -d '' e; do
				case $e in
				CODEX_HOME=/*) d=${e#*=} ;;
				HOME=/*) h=${e#*=} ;;
				esac
			done 2>/dev/null <"/proc/$1/environ"
			[[ -n $d || -z $h ]] || d=$h/.codex
		elif [[ ${PUID[$1]:-$UID} == "$UID" ]]; then
			d=${CODEX_HOME:-$HOME/.codex} # no environment to read (macOS): this user's own
		fi
		d=${d%/}
		[[ -n $d ]] || return 0
		CX_CDIR[$1]=$d
	fi
	# The id_token's middle part, base64url without its padding, is JSON naming the address.
	acct_read "$1" "${CX_CDIR[$1]}/auth.json" "$CX_TOKEN_JQ"' | .email // empty | strings' "$CX_PLAN_JQ"
}
# OpenCode keeps its sessions in its server, asked through its own command: its TUI names the
# session in the pane's title ("OC | <title>"), and the one session of that title in its folder
# (opencode session list) is it; the server says how full its context is (of the whole window,
# as Codex's), its plan's usage limits and the workspace signed in (opencode api). Only this
# user's: another user's would be answered by this user's server. Each asked for again no
# sooner than every 30 s. OC_LIM: "RESET PLAN" while a limit holds it, when the last of its
# limits held lifts. OC_UPD: when its session was last updated (epoch), from the same list.
declare -A OC_AT=() OC_CTX=() OC_ACCT=() OC_LIM=() OC_UPD=()
oc_run() { # oc_run PID ARGS...: opencode ARGS in PID's folder, with its home and XDG folders
	local e d
	local -a v=()
	d=$(readlink "/proc/$1/cwd" 2>/dev/null) && [[ $d == /* ]] || return 0
	while IFS= read -r -d '' e; do
		case $e in HOME=/* | XDG_DATA_HOME=/* | XDG_CONFIG_HOME=/* | XDG_STATE_HOME=/* | XDG_CACHE_HOME=/*) v+=("$e") ;; esac
	done 2>/dev/null <"/proc/$1/environ"
	shift
	env -C "$d" ${v[@]+"${v[@]}"} timeout 5 opencode "$@" 2>/dev/null </dev/null
}
# Its command starts the background service when none runs (and waits on it): asked only while
# one does, so a panel never starts one.
oc_served() { # oc_served UID: an OpenCode background service (opencode serve --service) runs as UID
	local p
	local -a a=()
	for p in "${!PARGS[@]}"; do
		[[ ${PUID[$p]:-} == "$1" && ${PARGS[$p]} == *opencode\ serve\ * ]] || continue
		read -ra a <<<"${PARGS[$p]}"
		[[ ${a[0]##*/} == opencode && ${a[1]:-} == serve && " ${PARGS[$p]} " == *" --service "* ]] && return 0
	done
	return 1
}
# One krull-opencode started (a launcher for local models: KRULL_SESSION_OWNER_PID is its own pid)
# has its model and that model's window in its environment (OPENCODE_CONFIG_CONTENT, with
# --standalone), which the shared service never sees, or in the global config it writes them to
# (opencode.json, never opencode.jsonc), whose limit the service doesn't give for it either. So
# its last answer's tokens come from OpenCode's database, read only, and the window from that
# config, the one in its environment first (they hold keys: never on a command line), as for any
# OpenCode whose own config gives its model's window. A compaction completed since that answer:
# not known until the next. krull's has no account and no plan's limit: the service is never asked.
# The pane's title names the session whole, or, past 40 characters, its first 37 and an ellipsis.
OC_LOCAL_JQ='def n: numbers | select(. >= 1 and . < 1e15) | floor;
	input as $s
	| (($s.updated | numbers | select(. > 0 and . < 1e16) | . / 1000 | floor)? // "-") as $u
	| (($s | select(.compacted == 0) | .tokens | [.input, .cache.read, .cache.write] | map(numbers) | add | n)? // "-") as $t
	| def win: .providers[$s.model.providerID].models[$s.model.id].limit.context | n;
	((input | win)? // ($g | fromjson | win)? // "-") as $w
	| "\($u) \($t) \($w)"'
oc_local() { # oc_local PID TITLE FOLDER: OC_CTX and OC_UPD for PID from its own config and the database; 1: the service is to be asked
	local e c="" h="" x="" y="" k="" g up u w q="'"
	while IFS= read -r -d '' e; do
		case $e in
		OPENCODE_CONFIG_CONTENT=*) c=${e#*=} ;;
		KRULL_SESSION_OWNER_PID="$1") k=1 ;;
		HOME=/*) h=${e#*=} ;;
		XDG_DATA_HOME=/*) x=${e#*=} ;;
		XDG_CONFIG_HOME=/*) y=${e#*=} ;;
		esac
	done 2>/dev/null <"/proc/$1/environ"
	[[ -n $c || -n $k ]] || return 1
	if [[ $2 == "OC | "?* && -n $3 ]]; then
		e=${2#OC | } y=${y:-$h/.config}/opencode
		# Its global config: a file of this user's own, and none beside it with comments.
		g=(--arg g "")
		[[ ! -e $y/opencode.jsonc && -f $y/opencode.json && -O $y/opencode.json ]] && g=(--rawfile g "$y/opencode.json")
		read -r up u w < <({
			timeout 3 sqlite3 -readonly "file:${x:-$h/.local/share}/opencode/opencode.db?mode=ro" "with t as (select '${e//$q/$q$q}' as t),
			c as (select id, time_updated, title = t as same from session_v2, t where directory = '${3//$q/$q$q}' and parent_id is null and time_archived is null
				and (title = t or (length(title) > 40 and substr(title, 1, 37) || char(8230) = t))),
			s as (select id, time_updated from c where same = (select max(same) from c)),
			a as (select seq, data from session_message where session_id = (select id from s) and type = 'assistant'
				and json_type(data, '\$.tokens') = 'object' order by seq desc limit 1)
			select json_object('updated', s.time_updated, 'tokens', json(json_extract(a.data, '\$.tokens')), 'model', json(json_extract(a.data, '\$.model')),
				'compacted', exists (select 1 from session_message c where c.session_id = s.id and c.type = 'compaction' and c.seq > a.seq
				and json_extract(c.data, '\$.status') = 'completed')) from s left join a where (select count(*) from s) = 1" 2>/dev/null
			printf '%s' "$c"
		} | jq -nr ${g[@]+"${g[@]}"} "$OC_LOCAL_JQ" 2>/dev/null)
	fi
	[[ ${w:-} =~ ^[0-9]+$ || -n $k ]] || return 1
	[[ ${up:-} =~ ^[0-9]{1,12}$ ]] && OC_UPD[$1]=$up
	OC_CTX[$1]=$(ctx_pct "${u:-}" "${w:-}")
	return 0
}
opencode_look() { # opencode_look PID PANE -> OC_CTX, OC_ACCT, OC_LIM, OC_UPD for PID
	local t d sid up u w prov r e pl
	[[ $1 =~ ^[0-9]+$ && ${PUID[$1]:-} == "$UID" ]] || return 0
	[[ -z ${OC_AT[$1]:-} ]] || ((SECONDS - OC_AT[$1] >= 30)) || return 0
	OC_AT[$1]=$SECONDS OC_CTX[$1]="" OC_ACCT[$1]="" OC_LIM[$1]="" OC_UPD[$1]=""
	t=$(tm display-message -p -t "$2" '#{pane_title}' 2>/dev/null)
	d=$(readlink "/proc/$1/cwd" 2>/dev/null)
	oc_local "$1" "$t" "$d" && return 0
	oc_served "$UID" || return 0
	if [[ $t == "OC | "?* && -n $d ]]; then
		read -r up sid < <(oc_run "$1" session list --format json | jq -r --arg t "${t#OC | }" --arg d "$d" \
			'[.[]? | objects | select(.title == $t and .directory == $d)] | if length == 1 then .[0]
				| "\([.updated | numbers | select(. > 0 and . < 1e16) | . / 1000 | floor] | first // "-") \(.id | strings)" else empty end' 2>/dev/null)
		if [[ $sid =~ ^ses_[A-Za-z0-9]{1,64}$ ]]; then
			[[ $up =~ ^[0-9]{1,12}$ ]] && OC_UPD[$1]=$up
			read -r u w prov < <(oc_run "$1" api experimental.session.contextUsage --param "sessionID=$sid" | jq -r '.data.window | objects
				| select((.measured | type) == "number" and (.limit | type) == "number" and .measured >= 0 and .measured < 1e15 and .limit < 1e15)
				| "\(.measured | floor) \(.limit | floor) \(.model.providerID // "" | strings)"' 2>/dev/null)
			OC_CTX[$1]=$(ctx_pct "${u:-}" "${w:-}")
		fi
	fi
	IFS=$'\x1f' read -r e r pl < <(oc_run "$1" api experimental.usage.limits | jq -r --arg ar "${prov:-}" '.data | objects | . as $d
		| ([keys[] as $k | select($k != "workspace" and (($d[$k] | type) == "object" or ($d[$k] | type) == "array")
			and ([$d[$k][] | objects | select(.limited == true) | .resetsAt | numbers | select(. > 0 and . < 1e16)] | length) > 0) | $k]) as $ks
		| ([$ks[] | select($ar == "" or . == $ar or ("opencode-" + .) == $ar)]) as $m
		| ($m | first // "") as $p
		| ([$m[] as $k | $d[$k][] | objects | select(.limited == true) | .resetsAt | numbers | select(. > 0 and . < 1e16) | . / 1000 | floor] | max // "") as $r
		| [($d.workspace | objects | .name | strings) // "", ($r | tostring), $p] | map(gsub("[\u0000-\u001f]"; "")) | join("\u001f")' 2>/dev/null)
	e=${e:-} e=${e%%@*} e=${e:0:12}
	[[ $e =~ ^[A-Za-z0-9._+-]+$ ]] && OC_ACCT[$1]=$e
	pl=${pl:-} pl=${pl//[^A-Za-z0-9._\/:+-]/_} pl=${pl:0:80}
	[[ ${r:-} =~ ^[0-9]{1,12}$ ]] && OC_LIM[$1]="$r ${pl:--}"
	return 0
}
# Pi's context and session: the footer it draws shows the percent of its window used (for
# example "155K (15.5%)" or "0.3%/1.0M", "?/1.0M" not known yet), in its last three lines: an
# extension's status line can sit under it, and its own cache-hit rate (CH85.3%) or a status
# line's bare percent is not it. Its JSONL session (pi_session_locate in common.sh)
# gives the time its last turn was written. Asked at most every 30 s per Pi process. PI_CTX:
# percent left; PI_UPD: when its session file was last written (epoch). Only this user's
# session file is read.
declare -A PI_AT=() PI_CTX=() PI_UPD=()
pi_look() { # pi_look PID PANE -> PI_CTX, PI_UPD for PID
	local line pct="" l title cwd
	local ctx='(^|[[:space:]])([0-9]{1,3}([.][0-9]+)?)%/|\(([0-9]{1,3}([.][0-9]+)?)%\)'
	local -a FL=()
	[[ $1 =~ ^[0-9]+$ ]] || return 0
	[[ -z ${PI_AT[$1]:-} ]] || ((SECONDS - PI_AT[$1] >= 30)) || return 0
	PI_AT[$1]=$SECONDS PI_CTX[$1]="" PI_UPD[$1]=""
	mapfile -t FL < <(tm capture-pane -p -t "$2" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -n 3)
	for ((l = ${#FL[@]} - 1; l >= 0; l--)); do
		[[ ${FL[l]} =~ $ctx ]] && { pct=${BASH_REMATCH[2]:-${BASH_REMATCH[4]}}; break; }
	done
	if [[ -n $pct ]]; then
		l=$(awk -v p="$pct" 'BEGIN { n = 100 - int(p + 0.5); if (n < 0) n = 0; if (n > 100) n = 100; printf "%d", n }')
		[[ $l =~ ^[0-9]+$ ]] && PI_CTX[$1]=$l
	fi
	[[ ${PUID[$1]:-$UID} == "$UID" ]] || return 0
	title=$(tm display-message -p -t "$2" '#{pane_title}' 2>/dev/null)
	cwd=$(proc_cwd "$1")
	pi_session_locate "$1" "$cwd" "$title"
	if [[ -n $PI_FILE && -f $PI_FILE ]]; then
		pi_stat_mtime "$PI_FILE"
		PI_UPD[$1]=$REPLY
	fi
	return 0
}

# Claude Code's record says idle between turns even while agents it started in the background
# (the Agent tool's run_in_background, background shells) go on working, and it has no field
# that says so. Their output files do: each is under its temp folder, as
# claude-UID/<its folder>/<sessionId>/tasks/*.output, and grows while it runs (an agent's is a
# link to its transcript). Written to within REVIVE_BG_SECS (20) means work in the background.
# An agent inside one long command writes nothing for as long as it runs, though. Every command
# Claude Code runs (its own, its agents', a background shell's) is started under it as
# `zsh -c source ~/.claude/shell-snapshots/snapshot-…` (or bash): one still running under it is
# work in the background too, however long it takes. Its other children (MCP servers, the
# status line, hooks) aren't started that way and don't count.
BG_SECS=${REVIVE_BG_SECS:-20}
GATHER_N=0
declare -a P_SRV=() # by row: an agent waiting on you while a server it started runs
snapshot_cmd() { # snapshot_cmd PID: a command Claude Code started still runs under PID (from gather's ps)
	local p
	local -a q=()
	# shellcheck disable=SC2206
	q=(${PCHILD[$1]:-})
	while ((${#q[@]})); do
		p=${q[0]} q=(${q[@]+"${q[@]:1}"})
		[[ ${PARGS[$p]:-} == *" source "*/shell-snapshots/snapshot-* ]] && return 0
		# shellcheck disable=SC2206
		[[ -n ${PCHILD[$p]:-} ]] && q+=(${PCHILD[$p]})
	done
	return 1
}
# A server it left running (npm run dev, a web server) isn't work going on: it waits for
# requests, the agent for you. A background command is a server when a process under it listens
# on a TCP port. Which processes listen, read once a look (ss, else lsof), only when asked.
declare -A LISTENS=()
LISTEN_AT=""
listen_load() {
	local l
	[[ $LISTEN_AT == "$GATHER_N" ]] && return 0
	LISTEN_AT=$GATHER_N LISTENS=()
	if command -v ss >/dev/null 2>&1; then
		while read -r l; do
			while [[ $l =~ pid=([0-9]+)(.*)$ ]]; do LISTENS[${BASH_REMATCH[1]}]=1; l=${BASH_REMATCH[2]}; done
		done < <(ss -Hltnp 2>/dev/null)
	elif command -v lsof >/dev/null 2>&1; then
		while read -r l; do [[ $l =~ ^p([0-9]+)$ ]] && LISTENS[${BASH_REMATCH[1]}]=1; done < <(lsof -nP -iTCP -sTCP:LISTEN -Fp 2>/dev/null)
	fi
}
# bg_serving PID: the commands Claude Code started that still run under PID are all servers
# (and there is one). -> 0 when so.
bg_serving() {
	local p r n=0
	local -a q=() roots=() t=()
	# shellcheck disable=SC2206
	q=(${PCHILD[$1]:-})
	while ((${#q[@]})); do
		p=${q[0]} q=(${q[@]+"${q[@]:1}"})
		if [[ ${PARGS[$p]:-} == *" source "*/shell-snapshots/snapshot-* ]]; then roots+=("$p"); continue; fi
		# shellcheck disable=SC2206
		[[ -n ${PCHILD[$p]:-} ]] && q+=(${PCHILD[$p]})
	done
	((${#roots[@]})) || return 1
	listen_load
	for r in ${roots[@]+"${roots[@]}"}; do
		t=("$r") n=0
		while ((${#t[@]})); do
			p=${t[0]} t=(${t[@]+"${t[@]:1}"})
			[[ -n ${LISTENS[$p]:-} ]] && { n=1; break; }
			# shellcheck disable=SC2206
			[[ -n ${PCHILD[$p]:-} ]] && t+=(${PCHILD[$p]})
		done
		((n)) || return 1
	done
	return 0
}
# CSU: when its status last changed, in seconds (statusUpdatedAt), or nothing.
claude_look() { # claude_look PID -> CST: its record's status (busy/idle/waiting) or nothing; CBG=1: background work; CSRV=1: only servers run in the background; CSU, CSA: when that status began, when it started
	local sid t m=0 d
	local -a f=() roots=()
	CST="" CBG=0 CSRV=0 CSU="" CSA=""
	claude_record "$1"
	[[ -n $RECORD ]] || return 0
	if [[ -n ${JQ_ST[$RECORD]+set} ]]; then
		CST=${JQ_ST[$RECORD]} sid=${JQ_SID[$RECORD]} CSU=${JQ_SU[$RECORD]} CSA=${JQ_SA[$RECORD]} # read already, with the other agents' (agents_look)
	else
		IFS=$'\t' read -r CST sid CSU CSA < <(jq -r '[.status // "", .sessionId // "", (.statusUpdatedAt // "" | tostring), (.startedAt // "" | tostring)] | @tsv' "$RECORD" 2>/dev/null)
	fi
	[[ $CSU =~ ^[0-9]{10,13}$ ]] && CSU=${CSU:0:10} || CSU=""
	[[ $CSA =~ ^[0-9]{10,13}$ ]] && CSA=${CSA:0:10} || CSA=""
	CL_REC=$RECORD CL_SID=$sid # ctx_left, next, needs the session too: one jq for both
	# "shell": its turn is over but a background shell it started still runs. That's work in
	# the background, the same as idle with a command still running under it.
	# Unless all it runs is servers: then it waits on you, serving.
	[[ $CST == shell ]] && CST=idle
	# Only idle: "waiting" is a dialog of its own open, which needs you whatever else runs.
	[[ $CST == idle ]] || return 0
	if bg_serving "$1"; then CSRV=1
	elif snapshot_cmd "$1"; then CBG=1; return 0; fi
	[[ $sid =~ ^[A-Za-z0-9-]+$ ]] || return 0
	# Where its temp folder is: CLAUDE_CODE_TMPDIR, else the system's (TMPDIR, else /tmp).
	for d in ${CLAUDE_CODE_TMPDIR:+"${CLAUDE_CODE_TMPDIR%/}"} ${TMPDIR:+"${TMPDIR%/}"} /tmp; do
		[[ " ${roots[*]-} " == *" $d "* ]] || roots+=("$d")
	done
	for d in ${roots[@]+"${roots[@]}"}; do
		# Serving, a server's output (a file, not an agent's link) grows with its requests.
		for t in "$d"/claude-"$UID"/*/"$sid"/tasks/*.output; do [[ -e $t ]] && { ((!CSRV)) || [[ -L $t ]]; } && f+=("$t"); done
	done
	((${#f[@]})) || return 0
	# One stat for them all, through the links.
	while read -r t; do
		[[ $t =~ ^[0-9]+$ ]] && ((t > m)) && m=$t
	done < <(stat -L -c %Y ${f[@]+"${f[@]}"} 2>/dev/null || stat -L -f %m ${f[@]+"${f[@]}"} 2>/dev/null)
	now_s
	((m && NOW - m <= BG_SECS)) && CBG=1 CSRV=0
	return 0
}
# A Pi at its prompt works on all the same while a subagent it started runs (pi with --mode or
# -p/--print: one exists only while it runs), or a script: a shell (bash, sh, zsh) run with -c
# and no input, as Pi's bash tool starts them. Its MCP servers don't count, though one starts
# through sh -c: Pi talks to them through their input. Only its own children (what runs under
# them is theirs), and a script that left it (setsid, nohup) isn't under it any more. Where
# its input can't be read (no /proc, another user's), a script doesn't count.
# pi_work PID -> PBG=1: such work runs; PSRV=1: what runs is only scripts serving (bg_serving's).
pi_work() {
	local p a s=0 n
	local -a w=() t=()
	PBG=0 PSRV=0
	# shellcheck disable=SC2086
	for p in ${PCHILD[$1]:-}; do
		read -ra w <<<"${PARGS[$p]:-}"
		case ${w[0]##*/} in
		pi)
			for a in ${w[@]+"${w[@]:1}"}; do
				case $a in --) break ;; -p | --print | --print=* | --mode | --mode=*) PBG=1; return 0 ;; esac
			done ;;
		bash | sh | zsh)
			[[ ${w[1]:-} == -c && /proc/$p/fd/0 -ef /dev/null ]] || continue
			listen_load
			t=("$p") n=0
			while ((${#t[@]})); do
				a=${t[0]} t=(${t[@]+"${t[@]:1}"})
				[[ -n ${LISTENS[$a]:-} ]] && { n=1; break; }
				# shellcheck disable=SC2206
				[[ -n ${PCHILD[$a]:-} ]] && t+=(${PCHILD[$a]})
			done
			((n)) || { PBG=1; return 0; }
			s=1 ;;
		esac
	done
	((s)) && PSRV=1
	return 0
}

# ------------------------------------------------------------------ waiting on you
# How long each pane has waited on you, and who started the turn that ended there: you (u), or
# a message from another session (a). W_SINCE[row], the time it began to wait, in seconds, and
# W_FROM[row]: set by agents_look from a Claude Code record (W_SINCE also from a Codex's rollout
# or OpenCode's server), by remote_panes from a linked computer's #wait line, and otherwise by
# wait_watch from what the panel saw. Neither known, it shows --- (see wait_colour).
# W_REPLY[row]: 1 when it waits on another session's answer to a message it sent (wait_watch; a
# linked computer's #reply line).
declare -a W_SINCE=() W_FROM=() W_REPLY=()
declare -A TF_K=() TF_V=() TF_A=() WW_ST=() WW_T0=() WW_W0=() WW_B0=() MAIL_T=() MAIL_S=() MAIL_A=()
MAIL_STAMP=""
# claude_turn_from PID SINCE -> TFROM: a when the last prompt in its transcript was an
# agent-say message ([agent-msg from=...]), u when it was typed, nothing when that can't be
# read; TAT: the last time its transcript gives (epoch), or nothing. Looked at once each time
# its status changes (SINCE).
claude_turn_from() {
	local f sid=${CL_SID:-} t
	TFROM="" TAT=""
	if [[ ${TF_K[$1]:-} == "$2" ]]; then TFROM=${TF_V[$1]} TAT=${TF_A[$1]}; return 0; fi
	TF_K[$1]=$2 TF_V[$1]="" TF_A[$1]=""
	claude_record "$1"
	[[ -n $RECORD && $sid =~ ^[A-Za-z0-9-]+$ ]] || return 0
	for f in "${RECORD%/sessions/*}"/projects/*/"$sid".jsonl; do
		[[ -f $f ]] || continue
		# What a resume adds to it carries no time: the last one there is its last turn's.
		t=$(tail -c 1000000 "$f" 2>/dev/null | grep -o '"timestamp":"[0-9T:-]*' | tail -n 1)
		iso_epoch "${t#*:\"}Z"
		TAT=$ISO_S TF_A[$1]=$ISO_S
		# The last prompt: a user line that isn't a tool's result or one Claude Code added.
		t=$(tail -c 4000000 "$f" 2>/dev/null | grep -F '"type":"user"' | grep -vF -e '"tool_result"' -e '"isMeta":true' | tail -n 1 |
			jq -r '.message.content | if type == "string" then . else ([.[]? | select(.type == "text") | .text] | first // "") end | .[0:16]' 2>/dev/null)
		[[ -n $t ]] || return 0
		if [[ $t == "[agent-msg from=" ]]; then TFROM=a; else TFROM=u; fi
		TF_V[$1]=$TFROM
		return 0
	done
}
iso_epoch() { # iso_epoch 2026-11-15T03:01:54Z -> ISO_S: seconds since 1970, or nothing
	ISO_S=""
	[[ $1 =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})Z$ ]] || return 0
	local y=$((10#${BASH_REMATCH[1]})) m=$((10#${BASH_REMATCH[2]})) d=$((10#${BASH_REMATCH[3]})) era yoe doy doe
	((m <= 2)) && y=$((y - 1))
	era=$((y / 400)) yoe=$((y - era * 400))
	doy=$(((153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1))
	doe=$((yoe * 365 + yoe / 4 - yoe / 100 + doy))
	ISO_S=$(((era * 146097 + doe - 719468) * 86400 + 10#${BASH_REMATCH[4]} * 3600 + 10#${BASH_REMATCH[5]} * 60 + 10#${BASH_REMATCH[6]}))
}
# mail_times -> MAIL_T[NAME]: when a message was last delivered to each name (name@host for
# another computer's), MAIL_A["FROM TO"]: when one from FROM to TO last was, and MAIL_S["FROM
# TO"]: the same less the (no reply) notices agent-say sends for a turn that ended unanswered (a
# notice answers, and asks nothing). Read again only when the mailbox changes.
mail_times() {
	local st me=${AGENT_SAY_HOST:-$HOST} from to when rest
	st=$(stat -c '%Y %s' "$AMAIL" 2>/dev/null || stat -f '%m %z' "$AMAIL" 2>/dev/null)
	[[ $st == "$MAIL_STAMP" ]] && return 0
	MAIL_STAMP=$st MAIL_T=() MAIL_S=() MAIL_A=()
	[[ -n $st ]] || return 0
	while read -r _ from _ to when rest; do
		[[ $rest == *"(held"* || $rest == *"NOT DELIVERED"* ]] && continue
		to=${to%"@$me"}
		[[ $to =~ ^[A-Za-z0-9][A-Za-z0-9_.:+=@-]*$ ]] || continue
		iso_epoch "${when%]}"
		[[ -n $ISO_S ]] || continue
		((ISO_S > ${MAIL_T[$to]:-0})) && MAIL_T[$to]=$ISO_S
		from=${from#\[} from=${from%"@$me"}
		[[ $from =~ ^[A-Za-z0-9][A-Za-z0-9_.:+=@-]*$ ]] || continue
		((ISO_S > ${MAIL_A["$from $to"]:-0})) && MAIL_A["$from $to"]=$ISO_S
		[[ $rest == *"(no reply)"* ]] && continue
		((ISO_S > ${MAIL_S["$from $to"]:-0})) && MAIL_S["$from $to"]=$ISO_S
	done < <(tail -n 600 "$AMAIL" 2>/dev/null | grep '^## \[')
}
# in_turn TIME W0 SINCE: TIME is in the pane's last working stretch: after it last began to
# work (W0, a few seconds' grace: a message starts it), or, that not seen, in the ten minutes
# before it began to wait (SINCE).
in_turn() {
	if [[ -n $2 ]]; then (($1 >= $2 - 15)); else (($1 > $3 - 600 && $1 <= $3 + 5)); fi
}
# wait_watch: for the panes nothing above said it of, when they began to wait as the panel saw
# it (not known for one already waiting when it first looked), and from the mailbox whether a
# message reached it since it last began to work. WW_W0: when it last began to work, as the
# panel saw it (when it first looked, for one already working then); WW_B0: when the panel saw
# it leave its prompt for work. And then, every pane's state known, for this computer's waiting
# at their prompt, whether one waits on another session's answer to a message it sent
# (W_REPLY): see reply_open.
wait_watch() {
	local i k st now t w m
	now_s
	now=$NOW
	local -A ost=() ot0=() ow0=() ob0=() at=()
	for k in "${!WW_ST[@]}"; do ost[$k]=${WW_ST[$k]} ot0[$k]=${WW_T0[$k]:-} ow0[$k]=${WW_W0[$k]:-} ob0[$k]=${WW_B0[$k]:-}; done
	WW_ST=() WW_T0=() WW_W0=() WW_B0=()
	mail_times
	for i in "${!P_ID[@]}"; do
		k=${P_ID[i]:-${P_HOST[i]}:${P_RID[i]}}
		[[ $k == : ]] && continue
		st=${P_STATE[i]}
		WW_ST[$k]=$st WW_W0[$k]=${ow0[$k]:-} WW_B0[$k]=${ob0[$k]:-}
		case $st in
		working | agents)
			[[ ${ost[$k]:-} == working || ${ost[$k]:-} == agents ]] || WW_W0[$k]=$now
			[[ ${ost[$k]:-} == waiting ]] && WW_B0[$k]=$now ;;
		waiting)
			if [[ -n ${W_SINCE[i]:-} ]]; then WW_T0[$k]=${W_SINCE[i]}
			elif [[ -n ${ost[$k]+set} ]]; then
				if [[ ${ost[$k]} == waiting ]]; then WW_T0[$k]=${ot0[$k]}; else WW_T0[$k]=$now; fi
				[[ -n ${WW_T0[$k]} ]] && W_SINCE[i]=${WW_T0[$k]}
			fi
			if [[ -n ${W_SINCE[i]:-} && -z ${W_FROM[i]:-} ]]; then
				t=${P_NAME[i]:-.}
				[[ -n ${P_HOST[i]} ]] && t+=@${P_HOST[i]}
				t=${MAIL_T[$t]:-}
				if [[ -n $t ]] && in_turn "$t" "${WW_W0[$k]:-}" "${W_SINCE[i]}"; then W_FROM[i]=a
				else W_FROM[i]=u; fi
			fi ;;
		esac
		# Its name as the mailbox says it (name@host for a linked computer's), the first pane
		# with that name.
		if [[ -n ${P_NAME[i]} ]]; then
			t=${P_NAME[i]}
			[[ -n ${P_HOST[i]} ]] && t+=@${P_HOST[i]}
			[[ -n ${at[$t]+set} ]] || at[$t]=$i
		fi
	done
	# This computer's, at their prompt: whether one waits on an answer to a message sent in the
	# last 90 minutes or in its last turn (one older, from a turn before, waits no more). A
	# linked computer's panes bring their own (#reply), from the mailbox there.
	for i in "${!P_ID[@]}"; do
		[[ ${P_STATE[i]} == waiting && -n ${W_SINCE[i]:-} && -z ${P_HOST[i]} && -n ${P_NAME[i]} ]] || continue
		for m in "${!MAIL_S[@]}"; do
			[[ $m == "${P_NAME[i]} "* ]] || continue
			((MAIL_S[$m] > now - 5400)) || in_turn "${MAIL_S[$m]}" "${WW_W0[${P_ID[i]}]:-}" "${W_SINCE[i]}" || continue
			reply_open "$i" "${m#* }" "${MAIL_S[$m]}" && { W_REPLY[i]=1; break; }
		done
	done
}
# reply_open ROW NAME TIME: the message ROW's pane sent NAME at TIME waits on an answer yet:
# NAME's pane hasn't been at its prompt since, however many turns ROW's has had since. Waiting
# there now, since before the message reached it (five seconds' grace): not yet. Working, or
# idle while its agents work: not yet, unless the panel saw it leave its prompt for work since
# (fifteen seconds' grace: the message starts it); that not seen (the panel started since), it
# may be on the message yet. Asking, or stopped at its usage limit, the same as working. An answer from it
# while it works doesn't close the wait; its prompt closes it, answered or not. A name with no
# agent in a pane the panel sees (gone, or not known here), as before: sent in ROW's last turn,
# and no message back from NAME since. at: wait_watch's, the row of each name.
reply_open() {
	local j=${at[$2]:-} w
	case ${j:+${P_STATE[j]}} in
	waiting) [[ -n ${W_SINCE[j]:-} ]] && ((W_SINCE[j] <= $3 + 5)) ;;
	"" | shell | program | self) in_turn "$3" "${WW_W0[${P_ID[$1]}]:-}" "${W_SINCE[$1]}" && ((${MAIL_A["$2 ${P_NAME[$1]}"]:-0} < $3)) ;;
	*)
		w=${P_ID[j]:-${P_HOST[j]}:${P_RID[j]}}
		w=${WW_B0[$w]:-}
		[[ -z $w ]] || ((w <= $3 + 15)) ;;
	esac
}
# wait_colour ROW -> WCOL: WAITING ON YOU's colour. A turn you started yourself lights it for
# 90 minutes, cooling as it ages: under 10 minutes bold vivid lime, under 45 vivid lime, then a
# paler lime. WIDLE=1: waiting over 90 minutes, whoever started it, shown as IDLE, in gray.
# WREPLY=1: under 90 minutes, waiting on another session's answer to a message it sent (W_REPLY):
# shown as WAITING ON AGENT in the usual green. WAGENT=1: under 90 minutes, a turn a message
# from another session started, done: shown as AGENT'S TURN DONE in the usual green, since
# nothing in it waits on you (or on anyone). WUNK=1: when it began isn't known (yet), shown as ---
wait_colour() {
	local s="" a
	WCOL=$BGRN WIDLE=0 WREPLY=0 WAGENT=0 WUNK=0
	[[ ${1:-} =~ ^[0-9]+$ ]] && s=${W_SINCE[$1]:-}
	[[ -n $s ]] || { WUNK=1; return 0; }
	now_s
	a=$((NOW - s))
	((a >= 5400)) && { WIDLE=1; return 0; }
	[[ -n ${W_REPLY[$1]:-} ]] && { WREPLY=1; return 0; }
	[[ ${W_FROM[$1]:-} == a ]] && { WAGENT=1; return 0; }
	[[ ${W_FROM[$1]:-} == u ]] || return 0
	if ((a < 600)); then WCOL="$B$e[38;5;118m"; elif ((a < 2700)); then WCOL="$e[38;5;118m"
	else WCOL="$e[38;5;156m"; fi
}

# ------------------------------------------------------------------ context left
# How much of an agent's context window is still free, as a percentage, read from the
# record the agent itself keeps of its session: Claude Code's transcript (the session record
# under sessions/PID.json names it), Codex's rollout file (the file its process holds open).
# Each holds the tokens the last turn sent; Codex also says its window (Claude Code's is
# worked out in common.sh). A Claude Code session also reports its own, from a hook
# (scripts/claude-hook.sh ctx, through agent-say _ctx): that comes first, since the panel may
# be another user than the agent, as over a link to a server where agents run as root.
declare -A CTX_STAMP=() CTX_VAL=()
CTX=""
fstamp() { stat -c '%s.%Y' "$1" 2>/dev/null || stat -f '%z.%m' "$1" 2>/dev/null; }
ctx_cached() { # ctx_cached FILE FUNC: CTX=FUNC FILE's answer, worked out again only when FILE changes
	local st
	st=$(fstamp "$1")
	[[ -n $st ]] || return 0
	if [[ ${CTX_STAMP[$1]:-} != "$st" ]]; then CTX_VAL[$1]=$("$2" "$1") CTX_STAMP[$1]=$st; fi
	CTX=${CTX_VAL[$1]}
}
codex_ctx_file() { # a rollout file -> percent left
	local u w
	read -r u w < <(tail -c 2000000 "$1" 2>/dev/null | grep '"token_count"' |
		jq -Rr 'fromjson? | .payload | select(.type == "token_count" and .info)
			| "\(.info.last_token_usage.total_tokens) \(.info.model_context_window)"' 2>/dev/null | tail -n 1)
	ctx_pct "${u:-}" "${w:-}"
}
# A Codex waiting on agents it started (its wait_agent tool, "wait" before 0.115) shows only
# "• Waiting for ..." over an empty prompt, no "esc to interrupt", for as long as the wait
# lasts: its turn goes on all the same. Its rollout says so: the call, with no output for it
# yet and no end of the turn (task_complete, turn_aborted) after it. A call left so from
# before the process started (one killed while waiting, then resumed) isn't this one's.
declare -A CXW_STAMP=() CXW_VAL=()
codex_wait_at() { # a rollout file -> when its unanswered wait call was made (epoch), or nothing
	tail -c 1000000 "$1" 2>/dev/null | grep -E '"(function_call|function_call_output|task_complete|turn_aborted)"' |
		jq -Rnr 'reduce (inputs | fromjson? | select(.payload | type == "object")) as $e ({};
			$e.payload as $p
			| if $p.type == "function_call" and ($p.name == "wait_agent" or $p.name == "wait") then .[$p.call_id // ""] = ($e.timestamp // "")
			elif $p.type == "function_call_output" then del(.[$p.call_id // ""])
			elif $p.type == "task_complete" or $p.type == "turn_aborted" then {}
			else . end)
			| [.[]] | last // empty | sub("\\.[0-9]+"; "") | fromdateiso8601? // empty' 2>/dev/null
}
codex_waits() { # codex_waits FILE PID: whether the codex PID is waiting on its agents
	local st t
	st=$(fstamp "$1")
	[[ -n $st ]] || return 1
	if [[ ${CXW_STAMP[$1]:-} != "$st" ]]; then CXW_VAL[$1]=$(codex_wait_at "$1") CXW_STAMP[$1]=$st; fi
	t=${CXW_VAL[$1]}
	[[ $t =~ ^[0-9]+$ ]] || return 1
	proc_start "$2"
	[[ -z $PSTART ]] || ((t >= PSTART - 2))
}
# Claude Code with no session record to be found (an older Claude Code, or one whose config
# is somewhere this panel's environment doesn't say, as over a link's ssh): its transcript is
# looked for from the process itself. Its config folder from its own environment; the session
# from the folder it keeps open under the temporary claude-UID/ (named for the session), or
# failing that, the newest transcript for its working folder written since it started, if no
# other Claude Code works there. Looked for again every 30 s (a /clear starts a new session).
declare -A CL_TR=() CL_TR_T=()
UUID_RE='/claude-[0-9]+/[^/]+/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(/|$)'
claude_transcript() { # claude_transcript PID -> TRANSCRIPT, or nothing
	local pid=$1 e d f sid="" cwd slug p c n=0
	local -a dirs=()
	TRANSCRIPT=""
	if [[ -n ${CL_TR_T[$pid]:-} ]] && ((SECONDS - CL_TR_T[$pid] < 30)); then
		[[ -f ${CL_TR[$pid]} ]] && TRANSCRIPT=${CL_TR[$pid]}
		return 0
	fi
	CL_TR[$pid]="" CL_TR_T[$pid]=$SECONDS
	[[ -d /proc/$pid ]] || return 0 # Linux: macOS keeps no such files to read
	while IFS= read -r -d '' e; do
		case $e in
		CLAUDE_CONFIG_DIR=/*) dirs=("${e#*=}" ${dirs[@]+"${dirs[@]}"}) ;;
		HOME=/*) dirs+=("${e#*=}/.claude") ;;
		esac
	done 2>/dev/null <"/proc/$pid/environ"
	dirs+=("$HOME"/.claude ${CLAUDE_CONFIG_DIR:+"$CLAUDE_CONFIG_DIR"})
	while IFS= read -r f; do
		[[ $f =~ $UUID_RE ]] && { sid=${BASH_REMATCH[1]}; break; }
	done < <(find "/proc/$pid/fd" -maxdepth 1 -lname '*/claude-*' -printf '%l\n' 2>/dev/null)
	if [[ -n $sid ]]; then
		for d in ${dirs[@]+"${dirs[@]}"}; do
			for f in "$d"/projects/*/"$sid".jsonl; do
				[[ -f $f ]] && { CL_TR[$pid]=$f TRANSCRIPT=$f; return 0; }
			done
		done
		return 0
	fi
	cwd=$(readlink "/proc/$pid/cwd" 2>/dev/null)
	[[ -n $cwd ]] || return 0
	# Another Claude Code in the same folder could own the newest transcript there.
	for p in "${!PARGS[@]}"; do
		[[ $p == "$pid" ]] && continue
		case " ${PARGS[$p]} " in *app-server*) continue ;; */claude\ * | " claude "* | *" claude --"*) ;; *) continue ;; esac
		c=$(readlink "/proc/$p/cwd" 2>/dev/null)
		[[ $c == "$cwd" ]] && return 0
	done
	slug=${cwd//[^A-Za-z0-9]/-}
	f=""
	for d in ${dirs[@]+"${dirs[@]}"}; do
		for p in "$d/projects/$slug"/*.jsonl; do
			[[ -f $p && $p -nt /proc/$pid ]] || continue
			[[ -z $f || $p -nt $f ]] && f=$p
			((n++))
		done
		[[ -n $f ]] && break
	done
	# Only one written since it started; with more, which is its own can't be told.
	((n == 1)) && CL_TR[$pid]=$f TRANSCRIPT=$f
	return 0
}
# Codex 0.167 on keeps no rollout open in its own process: a shared app-server daemon, not in
# the pane, writes it. Its rollout is then looked for in its sessions folder (CODEX_HOME from
# its own environment, else its HOME's .codex): one whose first line (session_meta) names its
# working folder and a start no more than 2 s before its own, the newest written since it
# started (a /new starts another). One started before it only for a `codex resume`, then the
# newest written since. With another codex in the same folder, a rollout is the one's started
# last before it, within 120 s (a /new there isn't followed), and one claimed for another pane
# is never taken. None of those for a `codex resume ID` (as a restore after a reboot starts
# one, its rollout not yet written since): the rollout named for ID. Nothing sure: nothing
# shown. Looked for again every 30 s.
declare -A CX_RO=() CX_RO_T=() CX_START=() CX_META=() CX_CLAIM=()
proc_cwd() { # proc_cwd PID: its working folder
	if [[ -e /proc/$1/cwd ]]; then readlink "/proc/$1/cwd" 2>/dev/null
	else lsof -a -d cwd -p "$1" -Fn 2>/dev/null | sed -n 's/^n//p'; fi
}
proc_start() { # proc_start PID -> PSTART: when it started, in seconds since the epoch (worked out once)
	local e
	PSTART=${CX_START[$1]:-}
	[[ -n $PSTART ]] && return 0
	e=$(ps -o etime= -p "$1" 2>/dev/null)
	e=${e//[[:space:]]/}
	[[ $e =~ ^(([0-9]+)-)?(([0-9]+):)?([0-9]+):([0-9]+)$ ]] || return 0
	now_s
	PSTART=$((NOW - 10#${BASH_REMATCH[2]:-0} * 86400 - 10#${BASH_REMATCH[4]:-0} * 3600 - 10#${BASH_REMATCH[5]} * 60 - 10#${BASH_REMATCH[6]}))
	CX_START[$1]=$PSTART
}
# An agent a codex started (a subagent) has a rollout of its own, for the same folder and
# written to while its codex waits on it: never a pane's. Its folder is kept as "-".
codex_meta() { # codex_meta FILE...: CX_META[FILE]=its session's folder TAB its start (epoch), from line 1
	local f
	local -a l=() m=()
	for f in "$@"; do [[ -n ${CX_META[$f]+set} ]] || l+=("$f"); done
	((${#l[@]})) || return 0
	# One line in and one out per file, a bad or empty first line too, so they stay paired.
	mapfile -t m < <(for f in ${l[@]+"${l[@]}"}; do printf '%s\n' "$(head -n 1 -- "$f" 2>/dev/null)"; done |
		jq -Rr '(fromjson? // {}) | (.payload // {}) | [(if .thread_source == "subagent" or (.source | type == "object" and has("subagent")) then "-" else .cwd // "" | tostring end),
			((.timestamp // "") | tostring | sub("\\.[0-9]+"; "") | (fromdateiso8601? // ""))] | @tsv' 2>/dev/null)
	# Kept only once read whole: a first line still being written is read again next time.
	for f in "${!l[@]}"; do [[ ${m[f]:-} =~ ^(/.*|-)$'\t'[0-9]+$ ]] && CX_META[${l[f]}]=${m[f]}; done
}
codex_rollout() { # codex_rollout PID -> ROLLOUT, or nothing
	local pid=$1 e d="" cwd p c t f mt now best="" bt=0 st resume=0 owner os rid=""
	local -a peers=() files=()
	local -A pst=()
	ROLLOUT=""
	if [[ -n ${CX_RO_T[$pid]:-} ]] && ((SECONDS - CX_RO_T[$pid] < 30)); then
		[[ -f ${CX_RO[$pid]} ]] && ROLLOUT=${CX_RO[$pid]}
		return 0
	fi
	CX_RO[$pid]="" CX_RO_T[$pid]=$SECONDS
	proc_start "$pid"
	st=$PSTART
	cwd=$(proc_cwd "$pid")
	[[ -n $st && -n $cwd ]] || return 0
	[[ -r /proc/$pid/environ ]] && while IFS= read -r -d '' e; do
		case $e in
		CODEX_HOME=/*) d=${e#*=} ;;
		HOME=/*) [[ -n $d ]] || d=${e#*=}/.codex ;;
		esac
	done 2>/dev/null <"/proc/$pid/environ"
	[[ -n $d ]] || d=${CODEX_HOME:-$HOME/.codex}
	[[ -d $d/sessions ]] || return 0
	[[ " ${PARGS[$pid]:-} " == *" resume "* ]] && resume=1
	[[ " ${PARGS[$pid]:-} " =~ \ resume\ ([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\  ]] && rid=${BASH_REMATCH[1]}
	# The other codex processes in the same folder (a wrapper's codex under it is the same one).
	for p in "${!PARGS[@]}"; do
		[[ $p == "$pid" ]] && continue
		agent_kind "${PARGS[$p]}"
		[[ $AKIND == codex ]] || continue
		agent_kind "${PARGS[${PPAR[$p]:-0}]:-}"
		[[ $AKIND == codex ]] && continue
		c=$(proc_cwd "$p")
		[[ $c == "$cwd" ]] || continue
		proc_start "$p"
		[[ -n $PSTART ]] && peers+=("$p") pst[$p]=$PSTART
	done
	now_s
	now=$NOW
	mapfile -t files < <(find "$d/sessions" -type f -name 'rollout-*.jsonl' -mmin -$(((now - st) / 60 + 2)) 2>/dev/null)
	((${#files[@]})) && codex_meta ${files[@]+"${files[@]}"}
	for f in ${files[@]+"${files[@]}"}; do
		IFS=$'\t' read -r c t <<<"${CX_META[$f]}"
		[[ $c == "$cwd" && $t =~ ^[0-9]+$ ]] || continue
		mt=$(stat -c %Y -- "$f" 2>/dev/null || stat -f %m -- "$f" 2>/dev/null)
		[[ $mt =~ ^[0-9]+$ ]] && ((mt >= st)) || continue
		# Another user's (found by its environment): the file must be its own too.
		[[ ${PUID[$pid]:-$UID} == "$UID" ]] || own_plain "$f" "${PUID[$pid]}" || continue
		owner=${CX_CLAIM[$f]:-}
		[[ -n $owner && $owner != "$pid" && -n ${PARGS[$owner]:-} ]] && continue
		if ((t >= st - 2)); then
			# Started after it: its own, unless another here started later, still before it.
			os=$st
			for p in ${peers[@]+"${peers[@]}"}; do
				((pst[$p] > os && pst[$p] <= t + 2)) && os=${pst[$p]}
			done
			((os == st)) || continue
			((${#peers[@]} == 0 || t - st <= 120)) || continue
		else
			((resume && ${#peers[@]} == 0)) || continue
		fi
		((mt > bt)) && best=$f bt=$mt
	done
	if [[ -z $best && -n $rid ]]; then
		best=$(find "$d/sessions" -type f -name "rollout-*-$rid.jsonl" 2>/dev/null | head -n 1)
		[[ -n $best && ${PUID[$pid]:-$UID} != "$UID" ]] && ! own_plain "$best" "${PUID[$pid]}" && best=""
	fi
	[[ -n $best ]] || return 0
	CX_CLAIM[$best]=$pid CX_RO[$pid]=$best ROLLOUT=$best
}
# ctx_reported PANE AGENT_PID [SESSION] -> CTX: what the Claude Code in PANE last reported,
# if it was that process (and that session, when known) and within REVIVE_CTX_TTL (600 s).
ctx_reported() {
	local f=$ASTATE/ctx/${1#%} id sid pct at pid
	[[ -f $f ]] || return 0
	read -r id sid pct at pid _ 2>/dev/null <"$f" || return 0
	[[ $id == "$1" && $pid == "$2" && $pct =~ ^[0-9]{1,3}$ && $at =~ ^[0-9]+$ ]] && ((pct <= 100)) || return 0
	[[ -z ${3:-} || $sid == "$3" ]] || return 0
	now_s
	((NOW - at <= ${REVIVE_CTX_TTL:-600})) && CTX=$pct
	return 0
}
# claude_tfile PID SID -> TFILE: its session's transcript (SID from its record), or nothing.
claude_tfile() {
	local f
	TFILE=""
	claude_record "$1"
	if [[ -z $RECORD ]]; then
		claude_transcript "$1"
		TFILE=$TRANSCRIPT
		return 0
	fi
	[[ $2 =~ ^[A-Za-z0-9-]+$ ]] || return 0
	for f in "${RECORD%/sessions/*}"/projects/*/"$2".jsonl; do
		[[ -f $f ]] || continue
		# A record found by its environment (another user's): its transcript must be its own too.
		if [[ $RECORD == "${CL_EREC[$1]:-}" ]]; then
			[[ -n ${CL_TROK[$f]:-} ]] || { own_plain "$f" "$(stat -c %u -- "$RECORD")" && CL_TROK[$f]=1; } || continue
		fi
		TFILE=$f
		return 0
	done
}
ctx_left() { # ctx_left KIND AGENT_PID PANE PID... -> CTX: percent of its context window left, or nothing; CX_FILE: a Codex's rollout
	local kind=$1 apid=$2 pane=$3 f sid p
	shift 3
	CTX="" CX_FILE="" # set here, not printed: the files' answers are kept between frames
	case $kind in
	claude)
		claude_record "$apid"
		sid=""
		if [[ -n $RECORD && $RECORD == "${CL_REC:-}" ]]; then sid=$CL_SID
		elif [[ -n $RECORD ]]; then sid=$(jq -r '.sessionId // empty' "$RECORD" 2>/dev/null); fi
		ctx_reported "$pane" "$apid" "$sid"
		[[ -n $CTX ]] && return 0
		claude_tfile "$apid" "$sid"
		[[ -n $TFILE ]] && ctx_cached "$TFILE" claude_ctx_file ;;
	codex)
		for p in "$@"; do
			while IFS= read -r f; do
				[[ $f == */sessions/*/rollout-*.jsonl && -f $f ]] || continue
				codex_meta "$f"
				[[ ${CX_META[$f]:-} == -$'\t'* ]] && continue
				CX_FILE=$f
				ctx_cached "$f" codex_ctx_file
				return 0
			done < <(open_files "$p")
		done
		codex_rollout "$apid"
		CX_FILE=$ROLLOUT
		[[ -n $ROLLOUT ]] && ctx_cached "$ROLLOUT" codex_ctx_file ;;
	opencode)
		opencode_look "$apid" "$pane"
		CTX=${OC_CTX[$apid]:-} ;;
	pi)
		pi_look "$apid" "$pane"
		CTX=${PI_CTX[$apid]:-} ;;
	esac
}

# ------------------------------------------------------------------ usage limits
# An agent stopped at its plan's usage limit waits for the limit to lift, not for you: LIMIT,
# and when it lifts. Its own record says so, never its screen (the words stay there after it
# goes on): the turn that ended there is the last thing in it, so it holds only until it does
# anything else (a slash command such as /usage or /login isn't). Claude Code's transcript ends
# in the error it writes itself (isApiErrorMessage:
# "You've hit your session limit · resets 10pm (Europe/Paris)", more than a day out "Nov 25,
# 3pm", once "Claude AI usage limit reached|EPOCH"). Codex's rollout ends in a turn complete with
# the error usage_limit_exceeded ("... or try again at 10:10 PM.", another day "Nov 25th, 2026
# 3:04 PM"), its token counts before it giving when each of its limits resets (resets_at) and
# its plan. The time has no date: it's the next one after the error was written, in the zone it
# names, else this computer's, worked out once. Once past it, or its account's plan has changed
# since (an upgrade), it's READY TO RESUME, and waits on you after all.
declare -A LIM_STAMP=() LIM_VAL=() LIM_BASE=()
declare -a P_LIM=() P_LWHY=() # by row: when its limit lifts (epoch), "plan" when its plan changed since,
# "login" on a names-only row whose link waits for its login
LIM_MON=" jan feb mar apr may jun jul aug sep oct nov dec"
LIM_RE='(resets|try again at|automatically at)( at)? ((jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]* ([0-9]{1,2})(st|nd|rd|th)?,( ([0-9]{4}),?)? )?([0-9]{1,2})(:([0-9]{2}))? ?([ap]m)?( \(([A-Za-z][A-Za-z0-9_+/-]*)\))?'
tz_off() { # tz_off EPOCH -> TZO: the offset from UTC then, in seconds, in the zone TZ names
	local z
	printf -v z '%(%z)T' "$1"
	TZO=$(((10#${z:1:2} * 3600 + 10#${z:3:2} * 60) * ${z:0:1}1))
}
local_epoch() { # local_epoch Y M D H MIN -> LEPOCH: that wall-clock time in the zone TZ names
	local o
	printf -v o '%04d-%02d-%02dT%02d:%02d:00Z' "$1" "$2" "$3" "$4" "$5"
	iso_epoch "$o"
	tz_off "$ISO_S"
	LEPOCH=$((ISO_S - TZO))
	o=$TZO
	tz_off "$LEPOCH"
	((TZO == o)) || LEPOCH=$((ISO_S - TZO))
}
lim_reset() { # lim_reset AT TEXT -> LRESET: when the limit TEXT (written at AT) lifts, or nothing
	local at=$1 h mi y mo d z w o
	local -a m=()
	LRESET=""
	if [[ $2 =~ \|([0-9]{10})([^0-9]|$) ]]; then LRESET=${BASH_REMATCH[1]}; return 0; fi
	shopt -s nocasematch
	[[ $2 =~ $LIM_RE ]] && m=(${BASH_REMATCH[@]+"${BASH_REMATCH[@]}"})
	shopt -u nocasematch
	((${#m[@]})) || return 0
	h=$((10#${m[9]})) mi=$((10#${m[11]:-0}))
	case ${m[12],,} in pm) ((h < 12)) && h=$((h + 12)) ;; am) ((h == 12)) && h=0 ;; esac
	((h < 24 && mi < 60)) || return 0
	# In the zone it names, if this computer knows it (else this computer's own).
	z=${m[14]:-}
	if [[ -n $z && $z != *..* ]]; then
		for d in /usr/share/zoneinfo /var/db/timezone/zoneinfo /usr/share/lib/zoneinfo; do
			[[ -f $d/$z ]] && { local -x TZ=$z; break; }
		done
	fi
	if [[ -n ${m[4]} ]]; then
		mo=${LIM_MON%%" ${m[4],,}"*} mo=$((${#mo} / 4 + 1)) d=$((10#${m[5]})) y=${m[8]}
		[[ -n $y ]] || printf -v y '%(%Y)T' "$at"
		local_epoch "$y" "$mo" "$d" "$h" "$mi"
		# No year: the next such day, which may be next year's.
		[[ -z ${m[8]} ]] && ((LEPOCH < at - 86400)) && local_epoch $((y + 1)) "$mo" "$d" "$h" "$mi"
		LRESET=$LEPOCH
		return 0
	fi
	printf -v w '%(%H %M %S)T' "$at"
	read -r y mo d <<<"$w"
	w=$((h * 3600 + mi * 60 - (10#$y * 3600 + 10#$mo * 60 + 10#$d)))
	((w <= -60)) && w=$((w + 86400))
	# A change of the clocks in between moves it by as much.
	tz_off "$at"
	o=$TZO
	tz_off $((at + w))
	LRESET=$((at + w - (TZO - o)))
}
lim_at() { # lim_at ISO-TIME -> ISO_S, as iso_epoch, its fraction of a second dropped
	local t=${1%Z}
	iso_epoch "${t%.*}Z"
}
# Each of these prints "AT RESET PLAN" (the error's time, when the limit lifts or -, the plan
# when it was hit or -) when the last turn ended at the limit, or nothing.
claude_limit_file() { # a transcript ->
	local at t
	IFS=$'\x1f' read -r at t < <(tail -c 2000000 "$1" 2>/dev/null | grep -E '"type":"(user|assistant)"|"content":"Usage limit reached' |
		jq -Rnr '[inputs | fromjson? | select(type == "object" and (
				((.type == "user" or .type == "assistant") and .isSidechain != true and .isMeta != true
					and ((.message.content | type) != "string" or (.message.content | test("^\\s*<(command-|local-command-|task-notification)") | not)))
				or (.type == "system" and .subtype == "informational" and (.content | type) == "string" and (.content | test("^Usage limit reached")))
			))] as $l
			| (if ($l | length) > 1 and ($l | last | .type == "system") and ($l[($l | length) - 2] | (.type == "assistant" and .isApiErrorMessage == true))
				then $l[($l | length) - 2] else ($l | last) end) // empty
			| if .type == "system" then
				[(.timestamp // ""), (.content | gsub("[\u0000-\u001f]"; " "))] | join("\u001f")
			else
				select(.type == "assistant" and .isApiErrorMessage == true)
				| ([.message.content[]? | select(.type == "text") | .text] | join(" ")) as $t
				| select($t | test("^(You.ve hit your|You.ve reached your|You.re out of (usage|extra usage)|Your org is out of usage|Claude AI usage limit reached|Usage limit reached)"; "i"))
				| [(.timestamp // ""), ($t | gsub("[\u0000-\u001f]"; " "))] | join("\u001f")
			end' 2>/dev/null)
	lim_at "${at:-}"
	[[ -n $ISO_S ]] || return 0
	lim_reset "$ISO_S" "$t"
	echo "$ISO_S ${LRESET:--} -"
}
codex_limit_file() { # a rollout ->
	local at rs pl t r
	IFS=$'\x1f' read -r at rs pl t < <(tail -c 2000000 "$1" 2>/dev/null | grep -E '"(task_started|task_complete|turn_aborted|token_count|error)"' |
		jq -Rnr 'reduce (inputs | fromjson? | select(type == "object" and (.payload | type == "object"))) as $e ({rl: null, pl: null, lim: null};
			$e.payload as $p
			| if $p.type == "token_count" and ($p.rate_limits | type == "object") then
				(if ($p.rate_limits.plan_type | type == "string") then .pl = $p.rate_limits.plan_type else . end)
				| (if ([$p.rate_limits.primary, $p.rate_limits.secondary] | map(objects) | length) > 0 then .rl = $p.rate_limits else . end)
			elif $p.type == "task_started" or $p.type == "turn_aborted" then .lim = null
			elif $p.type == "task_complete" and ($p.error | type == "object") then
				.lim = (if ($p.error.codex_error_info | tostring | test("usage_limit")) then {at: $e.timestamp, t: ($p.error.message // ""), rl: .rl, pl: .pl} else null end)
			elif $p.type == "error" and ($p.message // "" | tostring | test("usage limit"; "i")) then .lim = {at: $e.timestamp, t: $p.message, rl: .rl, pl: .pl}
			else . end)
			| .lim // empty
			| [(.at // ""), ([.rl.primary.resets_at?, .rl.secondary.resets_at?] | map(numbers | floor | tostring) | join(" ")), (.pl // ""), .t]
			| map(tostring | gsub("[\u0000-\u001f]"; " ")) | join("\u001f")' 2>/dev/null)
	lim_at "${at:-}"
	[[ -n $ISO_S ]] || return 0
	lim_reset "$ISO_S" "$t"
	# The time one of its limits resets, to the second, when it's in that minute.
	for r in $rs; do [[ $r =~ ^[0-9]{1,12}$ && -n $LRESET ]] && ((r >= LRESET && r < LRESET + 60)) && LRESET=$r; done
	pl=${pl//[^A-Za-z0-9._\/:+-]/_} pl=${pl:0:80}
	echo "$ISO_S ${LRESET:--} ${pl:--}"
}
lim_cached() { # lim_cached FILE FUNC -> LIMV: FUNC FILE's answer, worked out again only when FILE changes
	local st
	LIMV=""
	st=$(fstamp "$1")
	[[ -n $st ]] || return 0
	if [[ ${LIM_STAMP[$1]:-} != "$st" ]]; then LIM_VAL[$1]=$("$2" "$1") LIM_STAMP[$1]=$st; fi
	LIMV=${LIM_VAL[$1]}
}
# Claude Code's transcript keeps no plan: the one its account had when a panel first saw the
# limit is kept for it (in the panel's cache folder, as limit-SESSION), so a panel opened after
# an upgrade can still tell.
lim_base() { # lim_base FILE AT PLAN-NOW -> LBASE: its plan when the limit at AT was hit, as first seen
	local k f a="" p=""
	LBASE=""
	k=${1##*/} k=${k%.jsonl}
	[[ $k =~ ^[A-Za-z0-9_.-]{1,120}$ ]] || return 0
	f=$RDIR/limit-$k
	if [[ ${LIM_BASE[$f]:-} == "$2 "* ]]; then LBASE=${LIM_BASE[$f]#* }; return 0; fi
	[[ -f $f ]] && read -r a p _ 2>/dev/null <"$f"
	if [[ $a != "$2" || -z $p ]]; then
		[[ -n $3 ]] || return 0
		p=$3
		cache_dir
		printf '%s %s\n' "$2" "$p" >"$f" 2>/dev/null
		find "$RDIR" -maxdepth 1 -name 'limit-*' -mtime +8 -delete 2>/dev/null
	fi
	LIM_BASE[$f]="$2 $p" LBASE=$p
}
# limit_look KIND AGENT_PID ROW: whether that agent, waiting, stopped at its usage limit. When
# it did: P_LIM and P_LWHY for ROW, and LST limit (not lifted yet) or ready.
limit_look() {
	local kind=$1 apid=$2 i=$3 f="" at r pl base sid=""
	LST=""
	case $kind in
	claude)
		claude_record "$apid"
		[[ -n $RECORD && $RECORD == "${CL_REC:-}" ]] && sid=${CL_SID:-}
		claude_tfile "$apid" "$sid"
		f=$TFILE
		[[ -n $f ]] && lim_cached "$f" claude_limit_file ;;
	codex)
		f=${CX_FILE:-}
		[[ -n $f ]] && lim_cached "$f" codex_limit_file ;;
	opencode)
		# Its server says a limit holds it now, and when the last one lifts.
		[[ -n ${OC_LIM[$apid]:-} ]] || return 1
		read -r r pl <<<"${OC_LIM[$apid]}"
		P_LIM[i]=$r
		now_s
		if ((NOW >= r)); then LST=ready; else LST=limit; fi
		return 0 ;;
	*) return 1 ;;
	esac
	[[ -n $f && -n $LIMV ]] || return 1
	read -r at r pl <<<"$LIMV"
	# Its plan now, from where its ACCOUNT comes from.
	case $kind in claude) claude_acct "$apid" ;; codex) codex_acct "$apid" ;; esac
	base=${pl#-}
	[[ -n $base ]] || { lim_base "$f" "$at" "$PLAN"; base=$LBASE; }
	[[ $r == - ]] || P_LIM[i]=$r
	# A Codex's sign-in says its plan as its rollout does, but only one written since the limit
	# is taken to say it changed (an older one may just name it otherwise).
	now_s
	if [[ -n $base && -n $PLAN && $base != "$PLAN" ]] &&
		{ [[ $kind != codex ]] || (($(stat -c %Y "${CX_CDIR[$apid]}/auth.json" 2>/dev/null || stat -f %m "${CX_CDIR[$apid]}/auth.json" 2>/dev/null || echo 0) >= at)); }; then
		P_LWHY[i]=plan LST=ready
	elif [[ $r != - ]] && ((NOW >= r)); then LST=ready
	else LST=limit; fi
	return 0
}
# lim_when EPOCH -> LWHEN: when a limit lifts, in 24-hour time: 22:10 today, with its date
# another day (Nov 23 15:04).
lim_when() {
	local d n t
	LWHEN=""
	[[ $1 =~ ^[0-9]+$ ]] || return 0
	printf -v d '%(%Y%m%d)T' "$1"
	now_s
	printf -v n '%(%Y%m%d)T' "$NOW"
	printf -v t '%(%H:%M)T' "$1"
	if [[ $d == "$n" ]]; then LWHEN=$t
	else printf -v d '%(%b %d)T' "$1"; LWHEN="${d/ 0/ } $t"; fi
}
# lim_left EPOCH -> LLEFT: how long until a limit lifts, counting down: whole minutes, rounded up
# (so never 0m while it holds), as 12m, 3h 20m, and past a day its days and hours, 2d 4h.
lim_left() {
	local s m d h
	LLEFT=""
	[[ $1 =~ ^[0-9]+$ ]] || return 0
	now_s
	s=$(($1 - NOW))
	((s < 0)) && s=0
	m=$(((s + 59) / 60)) d=$((m / 1440)) h=$((m % 1440 / 60)) m=$((m % 60))
	if ((d)); then LLEFT=${d}d; ((h)) && LLEFT+=" ${h}h"
	elif ((h)); then LLEFT=${h}h; ((m)) && LLEFT+=" ${m}m"
	else LLEFT=${m}m; fi
}

screen_state() { # screen_state PANE -> LSTATE: asking / working / waiting, read off the bottom of the screen
	local -a SL=()
	mapfile -t SL < <(tm capture-pane -p -t "$1" 2>/dev/null)
	lines_state SL
}
lines_state() { # lines_state ARRAY -> LSTATE: the same, for a screen already read (a linked computer's peek)
	local _ls_r="$1[@]"
	local -a _LS_L=(${!_ls_r+"${!_ls_r}"})
	local n=0 i tail="" prompt=0 pi_rule=0 pi_footer=0 pi_low=0 pi_dlg=0
	local hint='[Ee]nter( to)? (select|submit|confirm) .*[Ee]sc'
	local f=-1 foot='(^|[[:space:]])([0-9]{1,3}([.][0-9]+)?%|\?)/|\([0-9]{1,3}([.][0-9]+)?%\)'
	# An extension can draw a list of its own (its agents, say) between Pi's bottom rule and its
	# footer, as long as it likes: under a Pi footer (its context use, in its last three lines),
	# more than one line between it and the rule over it is that list, and is passed over (one
	# line is its folder, and stays).
	for ((i = ${#_LS_L[@]} - 1; i >= 0 && n < 3; i--)); do
		[[ ${_LS_L[i]} =~ ^[[:space:]]*$ ]] && continue
		((n++))
		[[ ${_LS_L[i]} =~ $foot ]] && { f=$i; break; }
	done
	n=0
	for ((i = f - 1; f > 0 && i >= 0; i--)); do
		[[ ${_LS_L[i]} =~ ^[[:space:]]*─{3,}[[:space:]]*$ ]] && { ((n > 1)) && _LS_L=(${_LS_L[@]+"${_LS_L[@]:0:i+1}"} ${_LS_L[@]+"${_LS_L[@]:f}"}); break; }
		[[ ${_LS_L[i]} =~ ^[[:space:]]*$ ]] || ((n++))
	done
	n=0
	for ((i = ${#_LS_L[@]} - 1; i >= 0 && n < 12; i--)); do
		[[ ${_LS_L[i]} =~ ^[[:space:]]*$ ]] && continue
		((n++))
		# Claude Code's wait-out-a-usage-limit footer ("Continuing automatically at … · esc to
		# cancel · /usage-credits to continue now") is not a question: its esc cancels the retry.
		if [[ ${_LS_L[i]} =~ ^[[:space:]]*Continuing\ automatically\ at\ .*esc\ to\ cancel ]]; then continue; fi
		tail+="${_LS_L[i]}"$'\n'
		# Pi's footer gives its context use ("0.0%/200k", "155K (15.5%)", "?/200k"), in its last
		# three lines (an extension's status line can sit under it), as pi_look reads it.
		((n <= 3)) && [[ ${_LS_L[i]} =~ (^|[[:space:]])([0-9]{1,3}([.][0-9]+)?%|\?)/|\([0-9]{1,3}([.][0-9]+)?%\) ]] && pi_footer=1
		# A Pi dialog: its key hint ("enter select  escape/ctrl+c cancel", "Enter to submit • Esc
		# to go back") the first line over the bottom rule. Asking, footer or not, and a "> "
		# in it is its text box (ctx.ui.input), not the prompt.
		if ((!pi_low && n <= 6)) && [[ ${_LS_L[i]} =~ ^[[:space:]]*─{3,}[[:space:]]*$ ]]; then pi_low=$n
		elif ((pi_low && n == pi_low + 1)) && [[ ${_LS_L[i]} =~ $hint ]]; then pi_dlg=1; fi
		# The agent's own input prompt near the bottom: it is waiting for you, not asking.
		# A menu's cursor isn't it: on a numbered choice, or set apart by a gap, as on a
		# multi-select's "❯    Submit" (read as the prompt, Enter there left the question).
		if ((n <= 6)) && [[ ${_LS_L[i]//$'\xc2\xa0'/ } =~ ^(❯|›|\>)\ ? ]] && ! [[ ${_LS_L[i]} =~ ^(❯|›|\>)[[:space:]]+[0-9]+\. || ${_LS_L[i]} =~ ^(❯|›|\>)[[:space:]]{2,}[^[:space:]] ]]; then prompt=1; fi
		# OpenCode's prompt is a box, its bottom edge ╹▀▀▀; a dialog over it has none.
		((n <= 6)) && [[ ${_LS_L[i]} =~ ^[[:space:]]*╹▀ ]] && prompt=1
		# Pi's editor sits between two rules, then its path/footer below: a pure rule a few
		# rows from the bottom, with no dialog key hint above it, is its prompt.
		if ((n >= 2 && n <= 5)) && [[ ${_LS_L[i]} =~ ^[[:space:]]*─{3,}[[:space:]]*$ ]]; then
			pi_rule=1
		elif ((pi_rule)); then
			((pi_footer)) && prompt=1
			pi_rule=0
		fi
	done
	shopt -s nocasematch
	if ((pi_dlg)) || { ((!prompt)) && [[ $tail =~ $Q_RE ]]; }; then LSTATE=asking
	elif [[ $tail =~ $W_RE ]]; then LSTATE=working
	else LSTATE=waiting; fi
	shopt -u nocasematch
}

# git in a pane's folder, which may be anyone's repo: its config must not get to run a
# command (core.fsmonitor, hooks), and the panel must not take the index lock from you.
pgit() { GIT_OPTIONAL_LOCKS=0 git -c core.fsmonitor= -c core.hooksPath=/dev/null --no-optional-locks -C "$@"; }
git_info() { # git_info DIR -> GITI: "branch" or "branch*" (uncommitted changes), cached 15 s
	# Not called in a $( ): the cache must outlive the call, or git runs for every pane every frame.
	local d=$1 b dirty filters
	# No folder (another user's that can't be read): no key for the cache.
	[[ -n $d ]] || { GITI=""; return; }
	if [[ -n ${GIT_T[$d]:-} ]] && ((SECONDS - GIT_T[$d] < 15)); then GITI=${GIT[$d]}; return; fi
	b=$(pgit "$d" symbolic-ref --short -q HEAD 2>/dev/null || pgit "$d" rev-parse --short HEAD 2>/dev/null)
	if [[ -n $b ]]; then
		# A clean/process filter would run while status rehashes files. Yours (global, system,
		# git-lfs) are trusted; one the repo sets itself means no dirty check there.
		filters=$(pgit "$d" config --show-scope --get-regexp '^filter\..*\.(clean|process)$' 2>/dev/null |
			grep -v $'^\\(global\\|system\\)\t')
		# A submodule's own config isn't in that check, and status would rehash its files with
		# that config's filters: never inside one (a submodule whose commit moved still shows).
		if [[ -z $filters ]]; then
			dirty=$(pgit "$d" status --porcelain -uno --ignore-submodules=dirty 2>/dev/null | head -c1)
			[[ -n $dirty ]] && b+="*"
		fi
	fi
	clean b
	GIT[$d]=$b GIT_T[$d]=$SECONDS GITI=$b
}

STAT_RE='^([^ ]+ +){11}([0-9-]+) +([0-9-]+) +([0-9-]+) +([0-9-]+)'
tree_ticks() { # tree_ticks PID... -> TICKS: CPU ticks used so far by these processes (Linux)
	# Their children's that have ended count too (cutime, cstime), so a command an agent ran
	# between two looks still shows, where it would drop out of the tree uncounted.
	local p l t=0
	for p in "$@"; do
		read -r l 2>/dev/null <"/proc/$p/stat" || continue # gone since ps ran
		# Fields 14-17 (utime stime cutime cstime): the 12th to 15th after the name's ")".
		[[ ${l##*) } =~ $STAT_RE ]] || continue
		t=$((t + BASH_REMATCH[2] + BASH_REMATCH[3] + BASH_REMATCH[4] + BASH_REMATCH[5]))
	done
	TICKS=$t
}
# usecs TIME -> US: a time as EPOCHREALTIME gives it (or whole seconds) in microseconds, so the
# CPU sums are done in the shell's integers rather than an awk run for each pane.
usecs() {
	local s=${1%%[.,]*} f=000000
	[[ $1 == *[.,]* ]] && f=${1#*[.,]}000000
	US=$((10#$s * 1000000 + 10#${f:0:6}))
}

# One record per pane, in these parallel arrays. P_RID is a linked computer's own pane id,
# P_WP the pane's window.pane as tmux's status bar numbers it (empty when not known). P_USER is
# the user its agent (or the program it runs) runs as, empty when not known; P_INST whether that
# user has tmux-revive: "owner" (it's the tmux owner's own), a version, or empty (none known).
# P_ACCT is the account its Claude Code or Codex is signed in to (claude_acct, codex_acct), empty
# for others.
P_ID=() P_LOC=() P_NAME=() P_APP=() P_STATE=() P_DIR=() P_GIT=() P_CPU=() P_MEM=() P_CTX=() P_AGENT=() P_SSH=() P_HOST=() P_RID=() P_WP=() P_USER=() P_INST=() P_ACCT=()
ME=$(id -un 2>/dev/null)
USER_RE='^[A-Za-z_][A-Za-z0-9_.-]{0,31}$'
declare -A UNAMES=() UHOMES=() UAPPS=()
user_of() { # user_of UID -> UNAME: its user name (the number if it has none)
	local n="" h=""
	if [[ -z ${UNAMES[$1]+x} ]]; then
		IFS=: read -r n _ _ _ _ h _ < <(getent passwd "$1" 2>/dev/null)
		[[ -n $n ]] || n=$(id -un "$1" 2>/dev/null)
		[[ $n =~ $USER_RE ]] || n=$1
		UNAMES[$1]=$n UHOMES[$1]=$h
	fi
	UNAME=${UNAMES[$1]}
}
# user_inst NAME UID PID -> INST: as P_INST. Another user's install, where it can be read (as
# root, in root's tmux): its own app folder, as install.sh finds it (XDG_DATA_HOME as that
# user's process has it, else their home's), looked for once a user. Else what their install
# left here (agent-say _user-installed), when their home can't be looked in.
user_inst() {
	local v="" e d="" a=""
	INST=owner
	[[ $1 == "$ME" ]] && return 0
	INST=""
	if [[ -n ${2:-} && -z ${UAPPS[$2]+x} ]]; then
		[[ ${UHOMES[$2]:-} == /* ]] && d=${UHOMES[$2]}/.local/share
		if [[ ${3:-} =~ ^[0-9]+$ && -r /proc/$3/environ && "$(stat -c %u "/proc/$3" 2>/dev/null)" == "$2" ]]; then
			while IFS= read -r -d '' e; do [[ $e == XDG_DATA_HOME=/* ]] && d=${e#*=}; done 2>/dev/null <"/proc/$3/environ"
		fi
		UAPPS[$2]=${d:+$d/tmux-revive/app}
	fi
	[[ -n ${2:-} ]] && a=${UAPPS[$2]}
	[[ -n $a && -f $a/VERSION && ! -L $a/VERSION ]] && read -r v 2>/dev/null <"$a/VERSION"
	[[ $v =~ $VER_RE ]] && { INST=$v; return 0; }
	v=""
	[[ $1 =~ $USER_RE && -f $ASTATE/users/$1 ]] && read -r v 2>/dev/null <"$ASTATE/users/$1"
	[[ $v =~ $VER_RE ]] && INST=$v
	return 0
}
P_GROUPS=0
# ssh_dest ARGS -> SSHD: the host an `ssh ...` command line connects to, as agent-say link takes
# it (no user@, no port), or nothing. Options that take a value are skipped with their value.
ssh_dest() {
	local -a a=()
	local i d
	SSHD=""
	[[ $1 == *ssh* ]] || return 0 # most command lines: no need to split them
	read -ra a <<<"$1"
	[[ ${a[0]##*/} == ssh ]] || return 0
	for ((i = 1; i < ${#a[@]}; i++)); do
		case ${a[i]} in
		-[BbcDEeFIiJLlmOoPpQRSWw]) ((i++)) ;;
		-*) ;;
		*)
			d=${a[i]#ssh://} d=${d##*@} d=${d%%:*}
			[[ $d =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] && SSHD=$d
			return 0 ;;
		esac
	done
}
linked() { [[ -f $ASTATE/links/$1/on ]]; }
# agents_look: P_STATE and P_CTX for the agent panes gather listed (A_AT, the row of each, with
# A_KIND, A_PID and A_TREE). A run of tmux for each agent's screen and of jq for each Claude
# Code record is what made a look at the panes slow on a busy machine: here it's one of each,
# a marker line after each screen to tell them apart. tmux stops at a pane that has closed
# meanwhile, and jq at a record caught half written: those after it are looked at one by one,
# the way they were before.
declare -A JQ_ST=() JQ_SID=() JQ_SU=() JQ_SA=()
agents_look() {
	local i j n=0 kind apid st mark f s sid su w0
	local -a cmd=() out=() recs=() ast=() SL=()
	JQ_ST=() JQ_SID=() JQ_SU=() JQ_SA=()
	((${#A_AT[@]})) || return 0
	mark="@@revive-$RANDOM$RANDOM$RANDOM@@"
	for i in ${A_AT[@]+"${A_AT[@]}"}; do cmd+=(capture-pane -p -t "${P_ID[i]}" \; display-message -p "$mark" \;); done
	mapfile -t out < <(tm ${cmd[@]+"${cmd[@]:0:${#cmd[@]}-1}"} 2>/dev/null)
	j=0
	for i in "${!out[@]}"; do
		((j < ${#A_AT[@]})) || break
		[[ ${out[i]} == "$mark" ]] || continue
		SL=(${out[@]+"${out[@]:n:i-n}"})
		lines_state SL
		ast[j]=$LSTATE n=$((i + 1)) j=$((j + 1))
	done
	for ((; j < ${#A_AT[@]}; j++)); do screen_state "${P_ID[A_AT[j]]}"; ast[j]=$LSTATE; done
	# Claude Code's records, for the agents whose screen isn't asking.
	for j in "${!A_AT[@]}"; do
		[[ ${A_KIND[j]} == claude && ${ast[j]} != asking ]] || continue
		claude_record "${A_PID[j]}"
		[[ -n $RECORD ]] && recs+=("$RECORD")
	done
	if ((${#recs[@]})); then
		while IFS=$'\t' read -r f s sid su sa; do
			[[ -n $f && -z ${JQ_ST[$f]+set} ]] && JQ_ST[$f]=$s JQ_SID[$f]=$sid JQ_SU[$f]=$su JQ_SA[$f]=$sa
		done < <(jq -r '[input_filename, .status // "", .sessionId // "", (.statusUpdatedAt // "" | tostring), (.startedAt // "" | tostring)] | @tsv' ${recs[@]+"${recs[@]}"} 2>/dev/null)
	fi
	for j in "${!A_AT[@]}"; do
		i=${A_AT[j]} kind=${A_KIND[j]} apid=${A_PID[j]} st=${ast[j]}
		CL_REC="" CSU="" CSA="" # what claude_look read is for this pane only
		# Claude Code's record says for itself whether it is busy, and outranks the screen.
		# With nothing in it to go by (no record found for this process, or one with no
		# status), the screen decides, as it does for the other agents. Idle while work it
		# started goes on in the background is working, but takes input.
		if [[ $kind == claude && $st != asking ]]; then
			claude_look "$apid"
			case $CST in busy) st=working ;; "") A_LOAD[i]=$apid ;; *) st=waiting; ((CBG)) && st=agents ;; esac
			[[ $st == waiting ]] && ((CSRV)) && P_SRV[i]=1
		fi
		# Pi at its prompt with a subagent or a script of its own running: working, the same.
		if [[ $kind == pi && $st == waiting ]]; then
			pi_work "$apid"
			((PBG)) && st=agents
			((PSRV)) && P_SRV[i]=1
		fi
		# shellcheck disable=SC2086
		ctx_left "$kind" "$apid" "${P_ID[i]}" ${A_TREE[j]}
		# Stopped at its usage limit: that, though a Codex's rollout says it was waiting on its
		# agents, or Claude Code has a background shell still running (the limit ended that
		# turn), and said once the rest is worked out, as waiting.
		LST=""
		{ [[ $st == waiting ]] || [[ $kind == claude && $st == agents ]]; } && limit_look "$kind" "$apid" "$i"
		[[ -z $LST && $kind == codex && $st == waiting && -n $CX_FILE ]] && codex_waits "$CX_FILE" "$apid" && st=working
		P_STATE[i]=$st P_CTX[i]=$CTX
		case $kind in claude) claude_acct "$apid" && P_ACCT[i]=$ACCT ;; codex) codex_acct "$apid" && P_ACCT[i]=$ACCT ;; opencode) P_ACCT[i]=${OC_ACCT[$apid]:-} ;; esac
		# Waiting on you: since when its record says, and whether a message from another
		# session started the turn that ended there.
		if [[ $st == waiting && -n $CSU ]]; then
			W_SINCE[i]=$CSU
			claude_turn_from "$apid" "$CSU"
			W_FROM[i]=$TFROM
			# Idle since it started (a session resumed, as tmux-revive restores them after a
			# reboot): waiting since its last turn ended, the last moment its transcript tells.
			[[ -n $CSA && -n $TAT ]] && ((CSU - CSA <= 60 && TAT < CSU)) && W_SINCE[i]=$TAT
		# A Codex's rollout is written to only while it works: its last write is when it began
		# to wait, though the panel started long after.
		elif [[ $kind == codex && $st == waiting && -n $CX_FILE ]]; then
			W_SINCE[i]=$(stat -L -c %Y "$CX_FILE" 2>/dev/null || stat -L -f %m "$CX_FILE" 2>/dev/null)
		# OpenCode's server says when its session was last updated: waiting, when its last turn
		# ended, though the panel started long after. Asked no more than every 30 s: not when the
		# panel has seen it begin to work since (WW_W0), and then wait_watch says when it stopped.
		elif [[ $kind == opencode && $st == waiting && -n ${OC_UPD[$apid]:-} ]]; then
			w0=${WW_W0[${P_ID[i]}]:-}
			[[ -n $w0 ]] && ((OC_UPD[$apid] <= w0)) || W_SINCE[i]=${OC_UPD[$apid]}
		# Pi's session file is written only while it works: its last write is when it began to
		# wait, though the panel started long after (and an old one reads IDLE).
		elif [[ $kind == pi && $st == waiting && -n ${PI_UPD[$apid]:-} ]]; then
			W_SINCE[i]=${PI_UPD[$apid]}
		fi
		[[ -n $LST ]] && P_STATE[i]=$LST
	done
	JQ_ST=() JQ_SID=() JQ_SU=() JQ_SA=()
}
gather() {
	local pid ppid rss pcpu stat args id loc ppid0 cmd path name kind apid skind spid st q p tree cpu mem now dt t ssh ctx k all panes
	local -A tnow=() PSTAT=()
	lbox_marks
	PCHILD=() PARGS=() PRSS=() PCPU=() PPAR=() PUID=() INPANE=()
	# Read from a string, not straight from ps: read takes a pipe a byte at a time, and every
	# process's whole command line is in there.
	all=$(ps -ww -eo pid=,ppid=,uid=,rss=,pcpu=,stat=,args= 2>/dev/null) # -ww: never cut to $COLUMNS
	while read -r pid ppid uid rss pcpu stat args; do
		[[ -n $pid ]] || continue
		PCHILD[$ppid]+="$pid " PARGS[$pid]=$args PRSS[$pid]=$rss PCPU[$pid]=$pcpu PPAR[$pid]=$ppid PUID[$pid]=$uid PSTAT[$pid]=$stat
	done <<<"$all"
	rt_now
	now=${RT:-$SECONDS}
	((++GATHER_N)) # a look of its own: what was read for the last one is read again
	P_SRV=() P_LIM=() P_LWHY=()
	P_ID=() P_LOC=() P_NAME=() P_APP=() P_STATE=() P_DIR=() P_GIT=() P_CPU=() P_MEM=() P_CTX=() P_AGENT=() P_SSH=() P_HOST=() P_RID=() P_WP=() P_USER=() P_INST=() P_ACCT=()
	A_AT=() A_KIND=() A_PID=() A_TREE=() A_LOAD=() W_SINCE=() W_FROM=() W_REPLY=()
	panes=$(tm list-panes -a -F $'#{pane_id}\t#{session_name}:#{window_index}.#{pane_index}\t#{pane_pid}\t#{pane_current_command}\t#{pane_current_path}\t#{@agent}' 2>/dev/null)
	lbox_spin
	while IFS=$'\t' read -r id loc ppid0 cmd path name; do
		[[ -n $id ]] || continue
		clean loc cmd path name
		# The pane's process tree, breadth-first, and the first agent in it. One stopped (Ctrl-Z,
		# its record frozen at whatever it said then) is passed over for one that isn't; with
		# only stopped ones, the first of them.
		tree=() q=("$ppid0") kind="" apid="" skind="" spid=""
		while ((${#q[@]})); do
			p=${q[0]} q=(${q[@]+"${q[@]:1}"})
			tree+=("$p") INPANE[$p]=1
			if [[ -z $kind ]]; then
				agent_kind "${PARGS[$p]:-}"
				if [[ -n $AKIND && ${PSTAT[$p]:-} == T* ]]; then
					[[ -n $skind ]] || skind=$AKIND spid=$p
				elif [[ -n $AKIND ]]; then
					kind=$AKIND apid=$p
				fi
			fi
			# shellcheck disable=SC2206
			[[ -n ${PCHILD[$p]:-} ]] && q+=(${PCHILD[$p]})
		done
		[[ -z $kind && -n $skind ]] && kind=$skind apid=$spid
		mem=0
		for p in ${tree[@]+"${tree[@]}"}; do mem=$((mem + ${PRSS[$p]:-0})); done
		# CPU now, not the lifetime average ps reports: ticks used since the last frame.
		if [[ -r /proc/$ppid0/stat ]]; then
			tree_ticks ${tree[@]+"${tree[@]}"}
			t=$TICKS
			cpu=0
			# Kept by pane and its process: a pane id tmux gives out again is another pane.
			if [[ -n $T_PREV && -n ${TICKS_PREV[$id:$ppid0]:-} ]]; then
				# The time between the looks in ms, then ticks / CLK_TCK / seconds as a whole
				# percent, rounded half up; none over no time, and never below 0.
				usecs "$now"
				dt=$US
				usecs "$T_PREV"
				dt=$(((dt - US + 500) / 1000))
				k=$((t - TICKS_PREV[$id:$ppid0]))
				((dt > 0 && k > 0)) && cpu=$(((2 * k * 100000 + CLK * dt) / (2 * CLK * dt)))
			fi
			tnow[$id:$ppid0]=$t
		else
			# ps's own figure (macOS): a percent with decimals, summed and rounded at each step.
			cpu=0
			for p in ${tree[@]+"${tree[@]}"}; do
				[[ ${PCPU[$p]:-0} =~ ^([0-9]*)(\.([0-9]*))? ]]
				dt=${BASH_REMATCH[3]}000
				cpu=$((((cpu + 10#0${BASH_REMATCH[1]}) * 1000 + 10#${dt:0:3} + 500) / 1000))
			done
		fi
		ctx=""
		if [[ $id == "${TMUX_PANE:-}" ]]; then
			st=self P_APP+=("panel") P_AGENT+=(0)
		elif [[ -n $kind ]]; then
			# Its state and context left are looked at once every pane is listed (agents_look):
			# then one tmux reads all the agents' screens, and one jq Claude Code's records.
			st=agent
			A_AT+=("${#P_ID[@]}") A_KIND+=("$kind") A_PID+=("$apid") A_TREE+=("${tree[*]-}")
			P_APP+=("$kind") P_AGENT+=(1)
		elif [[ $SHELLS == *" ${cmd#-} "* ]] && { shell_job "$ppid0"; [[ -z $SJOB ]]; }; then
			st=shell P_APP+=("${cmd#-}") P_AGENT+=(0)
		elif [[ $SHELLS == *" ${cmd#-} "* ]]; then
			st=program P_APP+=("$SJOB") P_AGENT+=(0)
		else
			st=program P_APP+=("$cmd") P_AGENT+=(0)
		fi
		# An ssh connection in a pane without an agent: a host its agents could be linked to.
		ssh=""
		if [[ $st == program ]]; then
			for p in ${tree[@]+"${tree[@]}"}; do
				ssh_dest "${PARGS[$p]:-}"
				ssh=$SSHD
				[[ -n $ssh ]] && break
			done
		fi
		# window.pane from the place: tmux allows no : or . in a session name.
		# Whose it is: its agent's user, else the deepest process in it (root's shell after sudo -i).
		p=${apid:-${tree[${#tree[@]} - 1]}}
		UNAME=""
		[[ -n ${PUID[$p]:-} ]] && user_of "${PUID[$p]}"
		user_inst "$UNAME" "${PUID[$p]:-}" "$p"
		P_SSH+=("$ssh") P_HOST+=("") P_RID+=("") P_WP+=("${loc##*:}") P_USER+=("$UNAME") P_INST+=("$INST") P_ACCT+=("")
		P_ID+=("$id") P_LOC+=("$loc") P_NAME+=("$name") P_STATE+=("$st")
		# Its folder is that process's too. Where tmux can't read the one in front (root's, after
		# sudo in your shell) it gives your shell's, never nothing: another user's is read here
		# (as root can), or none is shown (Linux; macOS keeps no such files to read).
		if [[ ${PUID[$p]:-$UID} != "$UID" && -r /proc/$ppid0/stat ]]; then
			path=$(readlink "/proc/$p/cwd" 2>/dev/null)
			clean path
		fi
		git_info "$path"
		P_DIR+=("$path") P_GIT+=("$GITI") P_CPU+=("$cpu") P_MEM+=("$mem") P_CTX+=("$ctx")
		lbox_spin
	done <<<"$panes"
	agents_look
	lbox_spin
	# Only the panes there now: a closed pane's count goes with it.
	TICKS_PREV=()
	for k in "${!tnow[@]}"; do TICKS_PREV[$k]=${tnow[$k]}; done
	T_PREV=$now
	outside_ssh
	((ROWS)) || remote_panes
	wait_watch
	lbox_spin
}

# The CPU counts --rows keeps between asks: the time of its look, then a "%pane:pid ticks" line
# for each pane. Used only when that time is from 1 to 60 s ago by this computer's clock.
# rt_now -> RT: the time to the microsecond: EPOCHREALTIME's (bash 5), else date's (%6N), so a
# server's bash 4 measures CPU as 5 does; none where date has no %N.
rt_now() {
	RT=${EPOCHREALTIME:-}
	[[ -n $RT ]] && return 0
	RT=$(date +%s.%6N 2>/dev/null)
	[[ $RT =~ ^[0-9]+[.][0-9]{6}$ ]] || RT=""
}
rows_ticks_load() { # rows_ticks_load FILE -> T_PREV, TICKS_PREV
	local now t="" k v age
	rt_now
	now=$RT
	T_PREV="" TICKS_PREV=()
	[[ -n $now && -f $1 ]] || return 0
	{
		read -r t
		while read -r k v; do
			[[ $k =~ ^%[0-9]{1,9}:[0-9]{1,10}$ && $v =~ ^[0-9]{1,15}$ ]] && TICKS_PREV[$k]=$v
		done
	} 2>/dev/null <"$1"
	[[ $t =~ ^[0-9]{1,12}[.,][0-9]+$ ]] || { TICKS_PREV=(); return 0; }
	age=$((${now%[.,]*} - ${t%[.,]*}))
	if ((age >= 1 && age <= 60)); then T_PREV=$t; else TICKS_PREV=(); fi
}
rows_ticks_save() { # rows_ticks_save FILE: through a temporary file, as two asks may overlap
	local t k
	rt_now
	[[ -n $RT ]] || return 0
	cache_dir
	t=$(mktemp "$1.XXXXXX" 2>/dev/null) || return 0
	{
		printf '%s\n' "$T_PREV"
		for k in "${!TICKS_PREV[@]}"; do printf '%s %s\n' "$k" "${TICKS_PREV[$k]}"; done
	} >"$t" && mv -f "$t" "$1"
}

# ------------------------------------------------------------------ other computers
# Panes on linked computers: each link's other end is asked for its panel rows over the
# link's own ssh connection, in the background every 10 s so the panel never waits on it.
# Rows from there are treated as untrusted: cleaned, and every field checked. If that
# computer's tmux-revive is too old to answer, or it can't be reached, its pane names (which
# the link already keeps) are shown instead.
RDIR="$ASTATE/panel"
REMOTE_ROWS_CMD='PATH="$HOME/.local/bin:$PATH" tmux-revive panel --rows'
REMOTE_PEEK_CMD='PATH="$HOME/.local/bin:$PATH" tmux-revive panel --peek'
REMOTE_KEYS_CMD='PATH="$HOME/.local/bin:$PATH" tmux-revive panel --keys'
REMOTE_PASTE_CMD='PATH="$HOME/.local/bin:$PATH" tmux-revive panel --paste'
PASTE_SINCE=1.2.26 # the first tmux-revive with --paste: an older one would start a panel instead
REMOTE_KPEEK_CMD='PATH="$HOME/.local/bin:$PATH" tmux-revive panel --keys-peek'
REMOTE_SERVE_CMD='PATH="$HOME/.local/bin:$PATH" tmux-revive panel --serve'
# The first tmux-revive with --keys-peek and --serve (an older one would start a panel instead):
# keys and the screen after them in one ask, and one connection for a whole answer (chan_open).
KPEEK_SINCE=1.2.65
# A fixed command line: nothing from this panel or that computer goes into it.
REMOTE_UPDATE_CMD='PATH="$HOME/.local/bin:$PATH" tmux-revive update </dev/null 2>&1'
# agent-say name there, for the pane AGENT_SAY_PANE gives. The pane id and the name are
# checked before they go into the command line, and agent-say checks the name again there.
REMOTE_NAME_CMD='PATH="$HOME/.local/bin:$PATH" agent-say name'
declare -A RFETCH_T=() RFETCH_PID=() PFETCH_T=() PFETCH_PID=() PEEK_FILES=() RVER=() ROWNER=() LUP=()
PEEK_EVERY=$REFRESH # seconds between asks for a linked pane's screen; none while answering
ACH="" CH_IN="" CH_OUT="" CH_PID="" CH_ASK=0 RTRIED="" # a question answered over its own connection: see chan_open
cache_dir() { # $RDIR, for this user only (an older panel made it with the default umask)
	[[ -d $RDIR ]] || mkdir -p "$RDIR"
	[[ -n $(find "$RDIR" -maxdepth 0 -perm 700 2>/dev/null) ]] || chmod 700 "$RDIR" 2>/dev/null
}
# remote_run HOST REQUEST...: ask that computer, over the link's ssh connection, for one of
# rows | peek %ID N | keys %ID KEY... | keys-peek %ID N KEY... | paste %ID HEX | serve %ID N |
# update | name %ID NAME (each argument checked by its caller before it gets here). serve keeps
# its input (chan_open's pipe); the others have none.
remote_run() {
	# The same socket as agent-say's link (its CONTROL), so a login opened for the link (a host
	# that wants a password) carries these too. While the link waits for one, nothing is tried:
	# each try would be a refused login in that host's log.
	# Nor while it is stopped on a failure: each try would be one more failed connection there
	# (a server's fail2ban counts them). It waits for you to press B.
	[[ -f $ASTATE/links/$1/login || -f $ASTATE/links/$1/paused ]] && return 255
	local h=$1 c in=/dev/null st
	local -a ka=()
	shift
	# serve's connection, held for a whole answer, has its input, and ssh checks it is still
	# there (a keepalive on that one connection: once it stops answering, it ends, no more).
	[[ $1 == serve ]] && in=/dev/stdin ka=(-o ServerAliveInterval=15 -o ServerAliveCountMax=3)
	remote_how "$h" || return 255
	# A link on its link key: the request goes as plain words, which agent-say _link there
	# checks and runs, with that key alone, on the link's own connection, bound to the host key
	# you confirmed (agent-say _key-opts gives the options). Never through your own open
	# connection or the password login's: either logged in another way, so _link wouldn't run.
	if [[ $RHOW == key ]]; then
		# shellcheck disable=SC2086
		timeout "${RTIMEOUT:-8}" ${AGENT_SAY_SSH:-ssh} -o ConnectTimeout=5 ${ka[@]+"${ka[@]}"} ${RPINS[@]+"${RPINS[@]}"} "$h" "_link $*" <"$in" 2>/dev/null
		st=$?
	else
		# Any other link: the command line for it, as a shell there runs it.
		case $1 in
			rows) c=$REMOTE_ROWS_CMD ;;
			peek) c="$REMOTE_PEEK_CMD '$2' $3" ;;
			keys) c="$REMOTE_KEYS_CMD '$2' ${*:3}" ;;
			keys-peek) c="$REMOTE_KPEEK_CMD '$2' $3 ${*:4}" ;;
			paste) c="$REMOTE_PASTE_CMD '$2' $3" ;;
			serve) c="$REMOTE_SERVE_CMD '$2' $3" ;;
			update) c=$REMOTE_UPDATE_CMD ;;
			name) c="AGENT_SAY_PANE='$2' $REMOTE_NAME_CMD '$3' </dev/null 2>&1" ;;
			*) return 2 ;;
		esac
		if [[ $RHOW == ride ]]; then
			# shellcheck disable=SC2086
			timeout "${RTIMEOUT:-8}" ${AGENT_SAY_SSH:-ssh} ${ka[@]+"${ka[@]}"} ${RPINS[@]+"${RPINS[@]}"} "$h" "$c" <"$in" 2>/dev/null
		else
			# shellcheck disable=SC2086 # AGENT_SAY_SSH may carry its own arguments, as in agent-say
			timeout "${RTIMEOUT:-8}" ${AGENT_SAY_SSH:-ssh} -o BatchMode=yes -o ConnectTimeout=5 -o ControlMaster=auto \
				-o "ControlPath=$ASTATE/ssh-%C" -o ControlPersist=120 ${ka[@]+"${ka[@]}"} ${RPINS[@]+"${RPINS[@]}"} "$h" "$c" <"$in" 2>/dev/null
		fi
		st=$?
	fi
	# A failed ask works the way there out afresh the next time. Asked from a subshell (a $( ),
	# a pipe, a fetch in the background), the panel itself is told by a file (remote_how).
	((st && ${ANSWERING:-0})) && { unset 'RHOWS[$h]'; : >"$ASTATE/panel/forget.$$.$h" 2>/dev/null; }
	return "$st"
}
# remote_how HOST -> RHOW (key, ride, pin or plain) and RPINS, the ssh options for it (from
# agent-say _key-opts, _ride or _pin), or 1: it can't be asked. While a question is answered,
# the way found first is kept (RHOWS) for the rest of the answer, rather than agent-say starting
# again for every key (a tenth of a second or more each time); a failed ask lets it go, and so
# does the answer's end.
declare -A RHOWS=()
remote_how() {
	local h=$1 l=$ASTATE/links/$1 p
	RHOW="" RPINS=()
	# An ask from a subshell failed (remote_run): the way kept is let go. The panel itself takes
	# the file away; a subshell leaves it there, so the panel sees it too.
	if [[ -e $ASTATE/panel/forget.$$.$h ]]; then
		[[ $BASHPID == "$$" ]] && rm -f "$ASTATE/panel/forget.$$.$h"
		unset 'RHOWS[$h]'
	fi
	if ((${ANSWERING:-0})) && [[ -n ${RHOWS[$h]:-} ]]; then
		IFS=$'\x1f' read -ra RPINS <<<"${RHOWS[$h]}"
		RHOW=${RPINS[0]} RPINS=(${RPINS[@]+"${RPINS[@]:1}"})
		return 0
	fi
	if [[ -f $l/linkkey ]]; then
		RHOW=key
		mapfile -t RPINS < <(timeout 20 "$ASAY" _key-opts "$h" </dev/null 2>/dev/null)
		((${#RPINS[@]})) || return 1
	# Bound to the host key you confirmed for the link, as agent-say's own calls are: ssh checks
	# it against the link's pin, whatever the ssh config says. agent-say _pin checks it afresh
	# (a key revoked since, the fingerprint changed) and rebuilds it as needed; a link it
	# refuses gets nothing sent.
	# Or through your own open ssh connection to it, as the link's poller goes (agent-say _ride
	# says when, and how: it shows the key confirmed for the link, and no new connection is made).
	elif [[ -s $l/fingerprint ]] && mapfile -t RPINS < <(timeout 20 "$ASAY" _ride "$h" </dev/null 2>/dev/null) && ((${#RPINS[@]})); then
		RHOW=ride
	elif [[ -s $l/fingerprint ]]; then
		RHOW=pin
		p=$(timeout 20 "$ASAY" _pin "$h" </dev/null 2>/dev/null) && [[ -s $p ]] || return 1
		RPINS=(-o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$p" -o GlobalKnownHostsFile=/dev/null
			-o HostKeyAlias=agent-say-confirmed -o CheckHostIP=no -o UpdateHostKeys=no)
	else
		RHOW=plain RPINS=()
	fi
	((${ANSWERING:-0})) && printf -v "RHOWS[$h]" '%s\x1f' "$RHOW" ${RPINS[@]+"${RPINS[@]}"}
	return 0
}
fetch_rows() { remote_run "$1" rows; }
# rows_get HOST FILE: the rows into FILE, through a temporary file of its own (two panels may
# be asking at once). Capped in bytes: one endless line from over there must not freeze this.
rows_get() {
	local t st
	t=$(mktemp "$2.XXXXXX") || return
	fetch_rows "$1" | head -c 262144 >"$t"
	st=${PIPESTATUS[0]}
	if ((st == 0 || st == 141)); then mv -f "$t" "$2"; return; fi # 141: cut off by head
	rm -f "$t"
}
remote_fetch() { # remote_fetch HOST [now]
	local h=$1 f="$RDIR/$1.rows"
	cache_dir
	if [[ ${2:-} == now ]]; then rows_get "$h" "$f"; return; fi
	[[ -n ${RFETCH_PID[$h]:-} ]] && kill -0 "${RFETCH_PID[$h]}" 2>/dev/null && return
	[[ -n ${RFETCH_T[$h]:-} ]] && ((SECONDS - RFETCH_T[$h] < 10)) && return
	RFETCH_T[$h]=$SECONDS
	rows_get "$h" "$f" &
	RFETCH_PID[$h]=$!
}
# The peek at a pane on a linked computer: its screen, asked for like the rows (in the
# background, no more than once a refresh) and kept in $RDIR/HOST.peek-ID. A failed ask
# (unreachable, or a tmux-revive there too old to answer) leaves HOST.peek-ID.fail instead.
peek_get() { # peek_get HOST %ID LINES FILE
	local st t
	# The id and count are checked before they go into a command line run over there.
	[[ $2 =~ ^%[0-9]+$ && $3 =~ ^[0-9]{1,2}$ ]] || return 1
	t=$(mktemp "$4.XXXXXX") || return 1
	PEEK_TMP=$t # for peek_drop
	remote_run "$1" peek "$2" "$3" | head -c 65536 >"$t"
	st=${PIPESTATUS[0]}
	if ((st == 0 || st == 141)); then # 141: more than head would take, cut off
		mv -f "$t" "$4"; rm -f "$4.fail"
	else
		rm -f "$t" "$4"; : >"$4.fail"
	fi
}
peek_fetch() { # peek_fetch HOST %ID LINES FILE [now]
	local k="$1 $2"
	cache_dir
	PEEK_FILES[$4]=1
	if [[ ${5:-} == now ]]; then peek_get "$1" "$2" "$3" "$4"; return; fi
	[[ -n ${PFETCH_PID[$k]:-} ]] && kill -0 "${PFETCH_PID[$k]}" 2>/dev/null && return
	[[ -n ${PFETCH_T[$k]:-} ]] && ((SECONDS - PFETCH_T[$k] < PEEK_EVERY)) && return
	PFETCH_T[$k]=$SECONDS
	# Told to stop (peek_drop), or hung up on (the panel quit), it still finishes asking (a trap
	# waits for that), then throws the screen away instead of putting it in place.
	(
		trap 'rm -f "${PEEK_TMP:-}"; exit 0' TERM HUP
		peek_get "$1" "$2" "$3" "$4"
	) &
	PFETCH_PID[$k]=$!
}
# peek_drop HOST %ID: a key was just sent there, so the screen being asked for now (asked
# before the key landed) is out of date. It's dropped and the next look asks again at once;
# waiting for it and only then asking left the choice a whole ask behind the keys.
peek_drop() {
	local k="$1 $2"
	[[ -n ${PFETCH_PID[$k]:-} ]] && kill "${PFETCH_PID[$k]}" 2>/dev/null
	PFETCH_PID[$k]="" PFETCH_T[$k]=""
}
remote_peek() { # remote_peek LINES -> L: the selected linked pane's screen, or why it can't be shown
	local h=${P_HOST[SEL]} id=${P_RID[SEL]:-} n=$1 l
	L=("" "  on $h: no peek (update tmux-revive there)")
	# A names-only row of a computer not connected: why there's no peek, and the login B asks for.
	if [[ ${P_STATE[SEL]:-} == linked && ${LUP[$h]:-} != 1 ]]; then
		L=("" "  on $h: can't be reached to peek")
		[[ ${P_LWHY[SEL]:-} == login ]] && L=("" "  on $h: needs login · press B to type its password")
	fi
	[[ $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && $id =~ ^%[0-9]+$ ]] || return 0
	((n > 60)) && n=60
	# With a snapshot (REVIVE_PANEL_SNAP), what it holds for this pane, if anything.
	if [[ -z $SNAP ]]; then peek_look "$h" "$id" "$n"
	elif [[ $RPEEK_FOR != "$h $id" ]]; then RPEEK_AT="" RPEEK=(); fi
	if [[ $RPEEK_AT == new ]]; then
		# Untrusted like the rows: control characters out, and only so many lines, so wide.
		L=()
		for l in ${RPEEK[@]+"${RPEEK[@]}"}; do
			clean l
			L+=("${l:0:500}")
		done
	elif [[ $RPEEK_AT != fail ]]; then
		L=("" "  on $h: asking for its screen...")
	fi
}
# peek_look HOST %ID LINES -> RPEEK_AT, RPEEK: asks for that pane's screen, then says what there
# is: new (RPEEK its last LINES lines as they came, within the last minute), fail (the last ask
# failed) or nothing yet.
RPEEK_FOR="" RPEEK_AT="" RPEEK=()
peek_look() {
	local f="$RDIR/$1.peek-${2#%}" l
	# While a question is answered over its own connection (ACH, chan_open), the screen comes there.
	if ((ONCE)); then peek_fetch "$1" "$2" "$3" "$f" now
	elif [[ $ACH != on && $ACH != dead ]]; then peek_fetch "$1" "$2" "$3" "$f"; fi
	RPEEK_AT="" RPEEK=()
	if [[ -f $f ]] && young "$f"; then
		RPEEK_AT=new
		while IFS= read -r l || [[ -n $l ]]; do RPEEK+=("$l"); done < <(tail -n "$3" "$f")
	elif [[ -e $f.fail ]]; then
		RPEEK_AT=fail
	fi
}
remote_panes() {
	local d h f id loc name app st folder git cpu mem agent got v wp lg ft pid S=$'\x1f'
	local -A rctx=() rbg=() rsrv=() ruser=() rinst=() rwait=() rreply=() racct=() rlim=()
	P_GROUPS=0
	# Other computers' screens are kept no longer than they're shown: a minute at most. So are
	# the temporary files of an ask cut off by the panel closing.
	[[ -d $RDIR ]] && find "$RDIR" -maxdepth 1 \( -name '*.peek-*' -o -name '*.answered-*' -o -name '*.rows.??????' \) -mmin +1 -delete 2>/dev/null
	LUP=()
	for d in "$ASTATE"/links/*/; do
		[[ -f $d/on ]] || continue
		h=$(basename "$d")
		# LUP[HOST]: 1 while its link works (its poller in the process list gather read, and no
		# error), else 0. Its heading here and its LINKS row (links_saves) both go by it alone.
		pid=""
		read -r pid 2>/dev/null <"$d/pid"
		LUP[$h]=0
		[[ $pid =~ ^[0-9]+$ && ${PARGS[$pid]:-} == *"_poll $h"* && ! -s $d/error ]] && LUP[$h]=1
		[[ $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || continue
		# A link waiting for its login (press B) shows its names, marked so, and isn't asked.
		lg=0
		[[ -f $d/login ]] && lg=1
		if ((lg)); then :; elif ((ONCE)); then remote_fetch "$h" now; else remote_fetch "$h"; fi
		f="$RDIR/$h.rows" got=0 RVER[$h]="" ROWNER[$h]="" rctx=() rbg=() rsrv=() ruser=() rinst=() rwait=() rreply=() racct=() rlim=() ft=""
		# Rows a minute old or newer; older means that computer stopped answering.
		if ((!lg)) && [[ -s $f ]] && young "$f"; then
			while IFS=$S read -r id loc name app st folder git cpu mem agent; do
				# Its version, on a line of its own (an older panel's check below skips it).
				if [[ ${id:0:40} =~ ^\#version\ (.*)$ && -z $loc ]]; then
					v=${BASH_REMATCH[1]}
					[[ $v =~ $VER_RE ]] && RVER[$h]=$v
					continue
				fi
				# A pane's context left, on a line of its own before its row (for the same reason).
				if [[ ${id:0:40} =~ ^\#ctx\ (%[0-9]{1,9})\ ([0-9]{1,3})$ && -z $loc ]]; then
					((BASH_REMATCH[2] <= 100)) && rctx[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
					continue
				fi
				# A pane at its prompt while its work goes on in the background, likewise: its row
				# says working (a panel from before this read waiting there), and this line that it
				# takes input.
				if [[ ${id:0:40} =~ ^\#agents\ (%[0-9]{1,9})$ && -z $loc ]]; then
					rbg[${BASH_REMATCH[1]}]=1
					continue
				fi
				# Waiting on you while a server it started runs, likewise.
				if [[ ${id:0:40} =~ ^\#serving\ (%[0-9]{1,9})$ && -z $loc ]]; then
					rsrv[${BASH_REMATCH[1]}]=1
					continue
				fi
				# How long it has waited on you, in seconds (the clocks needn't agree), and whether
				# a message from another session started its turn (a) or you did (u), likewise.
				if [[ ${id:0:40} =~ ^\#wait\ (%[0-9]{1,9})\ ([0-9]{1,9})\ ([au])$ && -z $loc ]]; then
					rwait[${BASH_REMATCH[1]}]="${BASH_REMATCH[2]} ${BASH_REMATCH[3]}"
					continue
				fi
				# Waiting on another session's answer to a message it sent, likewise.
				if [[ ${id:0:40} =~ ^\#reply\ (%[0-9]{1,9})$ && -z $loc ]]; then
					rreply[${BASH_REMATCH[1]}]=1
					continue
				fi
				# Stopped at its usage limit: the seconds until it lifts (- not known), and whether
				# its plan has changed since (1), likewise. When it lifts is worked out by this
				# computer's clock, and shown in its time.
				if [[ ${id:0:40} =~ ^\#limit\ (%[0-9]{1,9})\ (-|[0-9]{1,9})\ ([01])$ && -z $loc ]]; then
					rlim[${BASH_REMATCH[1]}]="${BASH_REMATCH[2]} ${BASH_REMATCH[3]}"
					continue
				fi
				# The account its Claude Code or Codex is signed in to, likewise.
				if [[ ${id:0:40} =~ ^\#acct\ (%[0-9]{1,9})\ ([A-Za-z0-9._+-]{1,12})$ && -z $loc ]]; then
					v=${BASH_REMATCH[2]}
					clean v
					racct[${BASH_REMATCH[1]}]=$v
					continue
				fi
				# Whose tmux it is, and whose each pane is, with whether that user has tmux-revive
				# there (owner, a version, or -), likewise.
				if [[ ${id:0:40} =~ ^\#owner\ ([A-Za-z_][A-Za-z0-9_.-]{0,31})$ && -z $loc ]]; then
					ROWNER[$h]=${BASH_REMATCH[1]}
					continue
				fi
				if [[ ${id:0:80} =~ ^\#user\ (%[0-9]{1,9})\ ([A-Za-z_][A-Za-z0-9_.-]{0,31})\ (owner|-|[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9})$ && -z $loc ]]; then
					ruser[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]} rinst[${BASH_REMATCH[1]}]=${BASH_REMATCH[3]#-}
					continue
				fi
				# Only a complete row from a pane: a %id first and the agent flag last.
				[[ $id =~ ^%[0-9]+$ && $agent =~ ^[01]$ ]] || continue
				# Cut before cleaning, so a huge field costs nothing to look at.
				loc=${loc:0:64} name=${name:0:64} app=${app:0:64} st=${st:0:16} folder=${folder:0:256} git=${git:0:128}
				clean loc name app st folder git
				[[ $name =~ ^[A-Za-z0-9][A-Za-z0-9_.:+=-]*$ ]] || name=""
				case $st in asking | working | waiting | agents | shell | program) ;; *) st=program ;; esac
				[[ $st =~ ^(waiting|working)$ && -n ${rbg[$id]:-} ]] && st=agents
				[[ $st == asking && $f -ot $RDIR/$h.answered-${id#%} ]] && st=waiting # answered from here since
				# Its seconds count from when the rows came (the file's time), not from now.
				v=""
				if [[ $st == waiting && -n ${rlim[$id]:-} ]]; then
					v=${rlim[$id]% *}
					[[ -n $ft ]] || ft=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null)
					now_s
					[[ $v == - ]] && v="" || v=$((${ft:-$NOW} + v))
					st=limit
					[[ ${rlim[$id]#* } == 1 ]] && st=ready
					[[ -n $v ]] && ((NOW >= v)) && st=ready
				fi
				[[ $cpu =~ ^[0-9]{1,4}$ ]] || cpu=0
				[[ $mem =~ ^[0-9]{1,10}$ ]] || mem=0
				[[ $agent == 1 ]] || agent=0
				# Its window.pane there, from its whole place (P_LOC keeps only 20 characters of it).
				wp=${loc##*:}
				[[ $wp =~ ^[0-9]{1,4}\.[0-9]{1,4}$ ]] || wp=""
				P_ID+=("${name:+$name@$h}") P_LOC+=("${loc:0:20}") P_NAME+=("$name") P_APP+=("${app:0:12}")
				P_STATE+=("$st") P_DIR+=("${folder:0:40}") P_GIT+=("${git:0:30}") P_CPU+=("$cpu") P_MEM+=("$mem")
				P_CTX+=("${rctx[$id]:-}") P_AGENT+=("$agent") P_SSH+=("") P_HOST+=("$h") P_RID+=("$id") P_WP+=("$wp")
				P_USER+=("${ruser[$id]:-}") P_INST+=("${rinst[$id]:-}") P_ACCT+=("${racct[$id]:-}")
				[[ $st == waiting && -n ${rsrv[$id]:-} ]] && P_SRV[${#P_ID[@]} - 1]=1
				[[ $st == limit || $st == ready ]] && P_LIM[${#P_ID[@]} - 1]=$v
				[[ $st == ready && ${rlim[$id]#* } == 1 ]] && P_LWHY[${#P_ID[@]} - 1]=plan
				if [[ $st == waiting && -n ${rwait[$id]:-} ]]; then
					now_s
					W_SINCE[${#P_ID[@]} - 1]=$((NOW - ${rwait[$id]% *})) W_FROM[${#P_ID[@]} - 1]=${rwait[$id]#* }
					[[ -n ${rreply[$id]:-} ]] && W_REPLY[${#P_ID[@]} - 1]=1
				fi
				got=1
			done < <(head -n 200 "$f")
		fi
		if ((!got)); then
			# Names only, from the link: linked, drawn not connected while LUP says so (as its
			# heading is). A login it waits for is noted for its peek.
			while IFS= read -r name; do
				[[ $name =~ ^[A-Za-z0-9][A-Za-z0-9_.:+=-]*$ ]] || continue
				P_ID+=("$name@$h") P_LOC+=("") P_NAME+=("$name") P_APP+=("") P_STATE+=(linked) P_DIR+=("")
				P_GIT+=("") P_CPU+=(0) P_MEM+=(0) P_CTX+=("") P_AGENT+=(0) P_SSH+=("") P_HOST+=("$h") P_RID+=("") P_WP+=("")
				P_USER+=("") P_INST+=("") P_ACCT+=("")
				((lg)) && P_LWHY[${#P_ID[@]} - 1]=login
				got=1
			done < <(head -c 65536 "$d/names" 2>/dev/null | head -n 200)
		fi
		((got)) && ((P_GROUPS++))
	done
	# A heading for this computer too, once there's more than one.
	((P_GROUPS)) && ((P_GROUPS++))
}

# ssh sessions in terminals outside tmux (a kitty tab, another window): their hosts can be
# linked too. Only someone's own interactive ssh counts: not the ones git, scp, sftp or
# rsync start for themselves, and not agent-say's own link connections. Only your own ssh:
# anyone on this computer can start a process whose command line says "ssh evil.example".
# REVIVE_PANEL_OUTSIDE_SSH=0 skips this look (the tests: a panel there must not see the ssh
# sessions open in your own terminals).
outside_ssh() {
	local pid a h up where c
	X_SSH=() X_WHERE=()
	[[ ${REVIVE_PANEL_OUTSIDE_SSH:-1} == 0 ]] && return
	for pid in "${!PARGS[@]}"; do
		[[ -n ${INPANE[$pid]:-} || ${PUID[$pid]:-} != "$UID" ]] && continue
		a=${PARGS[$pid]}
		[[ $a == *ssh* ]] || continue # most of them: no need to look closer
		ssh_dest "$a"
		h=$SSHD
		[[ -n $h ]] || continue
		[[ $a == *BatchMode=yes* || $a == *agent-say* || $a == *git-upload-pack* || $a == *git-receive-pack* ||
			$a == *"rsync --server"* || $a == *" -s "* || $a == *sftp* ]] && continue
		c=${PARGS[${PPAR[$pid]:-0}]:-}
		c=${c%% *} c=${c##*/}
		[[ $c == git || $c == scp || $c == sftp || $c == rsync ]] && continue
		# Where it runs: the first ancestor that isn't a shell (kitty, alacritty, sshd...).
		up=${PPAR[$pid]:-0} where=""
		while ((up > 1)); do
			c=${PARGS[$up]:-}
			c=${c%% *} c=${c##*/} c=${c#-}
			[[ $SHELLS == *" $c "* ]] || { where=$c; break; }
			up=${PPAR[$up]:-0}
		done
		clean where
		X_SSH+=("$h") X_WHERE+=("${where:-a terminal}")
	done
	# The process table came in an associative array's order, which is no order at all: LINKS ·
	# SAVES and B list them by host, then where, byte by byte (C), the same in any locale.
	((${#X_SSH[@]} > 1)) && xssh_sort
	return 0
}
xssh_sort() { # X_SSH and X_WHERE, as pairs, in order of host and then where
	local LC_ALL=C i j k
	local -a s=()
	for i in "${!X_SSH[@]}"; do
		k=${X_SSH[i]}$'\x1f'${X_WHERE[i]} # \x1f sorts before any character a host or where has
		for ((j = ${#s[@]}; j > 0; j--)); do
			[[ ${s[j - 1]} > $k ]] || break
			s[j]=${s[j - 1]}
		done
		s[j]=$k
	done
	X_SSH=() X_WHERE=()
	for k in ${s[@]+"${s[@]}"}; do X_SSH+=("${k%%$'\x1f'*}") X_WHERE+=("${k#*$'\x1f'}"); done
}

# ------------------------------------------------------------------ sections
SEL=0 SEL_ID="" PEEK=${REVIVE_PANEL_PEEK:-0} PEEK_SEL="" PEEK_ALL=${REVIVE_PANEL_PEEK:-0} ANSWERING=0 FLASH="" FLASH_T=0 TICK=0
QFREE=0 QFREEN="" QON=0 QEMPTY=0 QHAS=0 QFTXT="" QCUR="" QASK=0 QWROTE=() # answering a free-text choice: see question_free
QSPIN="" QSPIN_ST=0 QKP=0 # keys on their way to a linked computer's question: see send_answer
# nav: this frame only moves the selection. Then the messages, links and saves (MSG, SIDE) are
# kept from the last frame, unless MSG_OLD says they're due a look (new panes were gathered,
# or they were hidden). TCOLS and TLINES: the terminal's size, asked again with the panes.
nav=0 MSG=() SIDE=() MSG_OLD=1 TCOLS="" TLINES=""
# While answering: the rows above the question kept from its first frame (ATOP, the banner's
# height ATOP_BH), and the pane's screen as answer() last read it (QL cleaned for drawing,
# QRAW as it came, QSHOT the same as one string).
ATOP=() ATOP_BH=3 QL=() QRAW=() QSHOT=""
SPIN=(▖ ▘ ▝ ▗)
# The windows: 0 PANES, 1 PEEK (or the question), 2 MESSAGES, 3 LINKS · SAVES. J moves FOCUS
# along the ones drawn (WON, from the last frame); the arrows and PgUp/PgDn/Home/End scroll
# the focused one. Each window's view: PO the first PANES row shown (it follows the selection),
# PB how far the peek is scrolled back from the bottom of the screen, MO and SO the first
# MESSAGES and LINKS · SAVES rows shown. MMAN: MESSAGES scrolled by hand (otherwise it shows
# the newest, and never scrolls a waiting access request off its top). WH: each one's height
# last drawn, for a page's worth. PB_FOR: whose screen PB is for.
FOCUS=0 PO=0 PB=0 MO=0 SO=0 MMAN=0 PB_FOR="" MOLD=0 MWAIT=-1
WON=(1 0 0 0) WH=(1 1 1 1)
tab_next() { # tab_next [STEP] -> NEXTW: the window J (STEP 1) or K (3) moves the focus to
	local j f=$FOCUS
	NEXTW=$FOCUS
	for j in 1 2 3 4; do f=$(((f + ${1:-1}) % 4)); ((WON[f])) && { NEXTW=$f; return; }; done
}
# wstyle ASKING -> WF the window with the focus (the question's while answering it), WB each
# window's border colour and WK the key hint on its title. The focused one's border is bright
# cyan, as its title band, or bright magenta on a question, the asking colour; the others are
# FRAME. "[⇧J] focus" (Shift-J, not j) goes on the window J moves to next and "[⇧K] focus" on the
# one K moves to, both going round; with two windows they're the same one, "[⇧J/⇧K] focus". None
# with one window, nor while answering, where keys go to the agent and the question says
# how to leave.
wstyle() {
	WF=$FOCUS WB=("$FRAME" "$FRAME" "$FRAME" "$FRAME") WK=("" "" "" "")
	((ANSWERING)) && WF=1
	if ((WF == 1 && $1)); then WB[1]=$BMAG; else WB[WF]=$BCYN; fi
	((ANSWERING)) && return
	local nj
	tab_next; nj=$NEXTW
	tab_next 3
	((nj == FOCUS)) && return
	if ((NEXTW == nj)); then kc ⇧J/⇧K " focus"; WK[nj]=$KC; return; fi
	kc ⇧J " focus"; WK[nj]=$KC
	kc ⇧K " focus"; WK[NEXTW]=$KC
}
WF=0 WB=() WK=()
# HSEL: a linked computer's heading is selected (f on one of its panes folds it to that line,
# a row the arrows stop on; Enter opens it again). SEL stays on one of its panes, so the rest
# still has a pane.
# FOLD: the computers folded, kept in REVIVE_DIR so they stay folded the next time.
HSEL="" FOLDDIR="$DIR/panel/fold"
declare -A FOLD=()
fold_load() { local f; FOLD=(); for f in "$FOLDDIR"/*; do [[ -f $f ]] && FOLD[${f##*/}]=1; done; }
fold_toggle() { # fold_toggle HOST
	[[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return
	if [[ -n ${FOLD[$1]:-} ]]; then
		unset "FOLD[$1]"
		rm -f "$FOLDDIR/$1"
	else
		FOLD[$1]=1
		mkdir -p "$FOLDDIR" && : >"$FOLDDIR/$1"
	fi
}
# panes_rows -> NAV: the PANES list top down, one entry a row: a pane's index, or h:HOST for a
# computer's heading (h: alone for this computer's, which doesn't fold). A folded computer's
# panes aren't in it.
panes_rows() {
	local i g=-
	NAV=()
	for ((i = 0; i < ${#P_ID[@]}; i++)); do
		if ((P_GROUPS)) && [[ ${P_HOST[i]} != "$g" ]]; then g=${P_HOST[i]}; NAV+=("h:$g"); fi
		[[ -n ${P_HOST[i]} && -n ${FOLD[${P_HOST[i]}]:-} ]] && continue
		NAV+=("$i")
	done
}
nav_at() { # nav_at -> NAT: where the selection is in NAV
	local i
	NAT=0
	for i in "${!NAV[@]}"; do
		if [[ -n $HSEL ]]; then [[ ${NAV[i]} == "h:$HSEL" ]] && { NAT=$i; return; }
		elif [[ ${NAV[i]} == "$SEL" ]]; then NAT=$i; return; fi
	done
}
# nav_stop INDEX: is that row of NAV one the selection stops on? A pane, or a folded
# computer's heading (its one row). An open computer's heading isn't, nor this computer's.
nav_stop() {
	local h=${NAV[$1]}
	[[ $h == h:* ]] || return 0
	h=${h#h:}
	[[ -n $h && -n ${FOLD[$h]:-} ]]
}
# nav_go INDEX [STEP]: select that row of NAV, or failing that the next stop STEP (1 or -1)
# away, or at the end of the list the nearest stop back. A heading selects one of its
# computer's panes behind it.
nav_go() {
	local k=${#NAV[@]} i=$1 d=${2:-1} j
	((k)) || return
	((i < 0)) && i=0
	((i >= k)) && i=$((k - 1))
	j=$i
	while ((j >= 0 && j < k)) && ! nav_stop "$j"; do j=$((j + d)); done
	if ((j < 0 || j >= k)); then j=$i; while ((j >= 0 && j < k)) && ! nav_stop "$j"; do j=$((j - d)); done; fi
	((j < 0 || j >= k)) && return
	i=$j
	if [[ ${NAV[i]} == h:* ]]; then
		HSEL=${NAV[i]#h:}
		for j in "${!P_HOST[@]}"; do [[ ${P_HOST[j]} == "$HSEL" ]] && { SEL=$j; break; }; done
	else
		HSEL="" SEL=${NAV[i]}
	fi
}
# sel_fix: after the panes are gathered again. A heading whose computer has gone is let go; a
# pane selected inside a folded computer gives way to its heading.
sel_fix() {
	local j h=""
	if [[ -n $HSEL ]]; then
		for j in "${!P_HOST[@]}"; do [[ ${P_HOST[j]} == "$HSEL" ]] && { h=$HSEL; SEL=$j; break; }; done
		HSEL=$h
	fi
	h=${P_HOST[SEL]:-}
	((P_GROUPS)) && [[ -z $HSEL && -n $h && -n ${FOLD[$h]:-} ]] && HSEL=$h
	SEL_ID=${P_ID[SEL]:-}
}

state_cell() { # state_cell STATE [ROW] -> CELL: coloured status, 18 characters wide (the column 20 on a wide panel)
	CPAD="  " # what fills a wide panel's column after it
	case $1 in
	asking) CELL="$B$BMAG$BLINK?$R$B$BMAG NEEDS ANSWER    $R" ;;
	grant) CELL="$B$BMAG$BLINK⚑ [G]RANT ACCESS$R  " ;; # its agent waits for access (G)
	working) CELL="$BYEL${SPIN[TICK % 4]} WORKING         $R" ;;
	waiting)
		wait_colour "${2:-}"
		if ((WUNK)); then CELL="$GRY  ---             $R"
		# A server it started still runs: waiting all the same, and said so.
		elif [[ -n ${2:-} && -n ${P_SRV[$2]:-} ]]; then
			if ((WIDLE)); then CELL="$GRY◇ IDLE · server   $R"; else CELL="$WCOL◆ WAITING · server$R"; fi
		elif ((WIDLE)); then CELL="$GRY◇ IDLE            $R"
		elif ((WREPLY)); then CELL="$WCOL◆ WAITING ON AGENT$R"
		# The whole of it where the column is 20 wide, one space left before FOLDER.
		elif ((WAGENT && ${sw:-0})); then CELL="$WCOL◆ AGENT'S TURN DONE$R" CPAD=" "
		elif ((WAGENT)); then CELL="$WCOL◆ AGENT TURN DONE $R"
		else CELL="$WCOL◆ WAITING ON YOU  $R"; fi ;;
	# Stopped at its usage limit, and how long until it lifts (lim_left), counting down in
	# amber: nothing to do yet. A day or more counts in days (a weekly limit). When, to the
	# minute, is in its peek.
	limit)
		lim_left "${2:+${P_LIM[$2]:-}}"
		if [[ -z $LLEFT ]]; then CELL="◷ USAGE LIMIT"
		else CELL="◷ BACK IN $LLEFT"; fi
		fld "$CELL" 18
		((${#CELL} > 18)) && { fld "$CELL" 19; CPAD=" "; }
		CELL="$e[38;5;214m$FLD$R" ;;
	# Its limit lifted, or its plan changed since (an upgrade): it can go on, and waits on you
	# for it, in WAITING ON YOU's brightest.
	ready)
		if [[ -n ${2:-} && ${P_LWHY[$2]:-} == plan ]]; then CELL="$B$e[38;5;118m◆ READY · NEW PLAN$R"
		else CELL="$B$e[38;5;118m◆ READY TO RESUME $R"; fi ;;
	# Idle at its prompt while its work goes on in the background: working all the same (its
	# peek says it takes input).
	agents) CELL="$BYEL${SPIN[TICK % 4]} WORKING         $R" ;;
	shell) CELL="$GRY· shell           $R" ;;
	self) CELL="$BBLU✦ this panel      $R" ;;
	linked) CELL="$GRY◌ linked          $R" ;;
	# Names only, its link not working (LUP), whatever the reason: as LINKS says it.
	offline) CELL="$BRED◌$R ${GRY}not connected   $R" ;;
	*) CELL="$CYN▸ running         $R" ;;
	esac
}

intros_look() { # -> INTROS: who waits for access (G), each introduction's sender as NAME@HOST
	local d f ri h i k
	INTROS=()
	for d in "$ASTATE"/intros/*/; do [[ -f $d/from ]] && read -r f <"$d/from" && INTROS+=("$f"); done
	# And on a linked computer whose link works (remote_intros): its sender as NAME@LINK, for its
	# row there, when just one of that computer's panes has that name (the computer's name for
	# itself in it isn't the link's).
	remote_intros
	for ri in ${RINTROS[@]+"${RINTROS[@]}"}; do
		read -r h _ f _ <<<"$ri"
		f=${f%@*} k=0
		for i in "${!P_ID[@]}"; do [[ ${P_HOST[i]:-} == "$h" && ${P_NAME[i]:-} == "$f" ]] && k=$((k + 1)); done
		((k == 1)) && INTROS+=("$f@$h")
	done
}
INTROS=()
draw_panes() {
	local i n=${#P_ID[@]} name key folder git cells mark wide=1 sw=2 NW=10 FW=10 GW v KW=3 pad UW=4 VW=3 AW=7 us=1 as=0 extra
	# Who waits for access (G): each introduction's sender, as NAME@HOST.
	local gw=" " st f
	[[ -n $SNAP ]] || intros_look
	for f in ${INTROS[@]+"${INTROS[@]}"}; do gw+="$f "; done
	local -a lab=() nm=() ver=() stc=() need=()
	local -A ses=() many=() cnt=() needc=()
	# An unnamed pane's NAME is a dim ---: the # column already says where it is. Unless its
	# computer has more than one tmux session, when [0.0] alone could be any of them: then its
	# session's name. So first, which computers (this one is @) have more than one.
	for ((i = 0; i < n; i++)); do
		[[ -n ${P_LOC[i]} ]] || continue
		v=${P_LOC[i]%%:*} key=@${P_HOST[i]}
		[[ -z ${ses[$key]+x} ]] && ses[$key]=$v
		[[ ${ses[$key]} == "$v" ]] || many[$key]=1
	done
	# Worked out again on every frame, so a resized terminal gets them too. The name and folder
	# are as wide as their longest (10 to 29 and 10 to 35), USER, ACCOUNT and VER too (4 to 10,
	# 7 to 12, 3 to 11) with a space after each; ACCOUNT only when a row has one to show, so a
	# list with no Claude Code in it keeps that room. GIT has the rest of the row, so
	# CTX LEFT ends at the panel's right edge. The rest of the row is fixed: the # cell (its
	# widest label, the mark and two spaces: 6 for [1]), APP 10, STATE 20 (18 narrow), CPU and MEM 19,
	# CTX LEFT 12, and a space after the name, folder and GIT.
	# The # label: the pane's window.pane (3.1), or where that isn't known (a linked computer
	# that only gave its pane names) the row's count, 1 to 9.
	for ((i = 0; i < n; i++)); do
		if [[ -n ${P_NAME[i]} ]]; then nm[i]=${P_NAME[i]}
		elif [[ -n ${P_LOC[i]} && -n ${many[@${P_HOST[i]}]:-} ]]; then nm[i]=${P_LOC[i]%%:*}
		else nm[i]=---; fi
		name=${nm[i]} folder=${P_DIR[i]/#$HOME/\~} folder=${folder##*/}
		((${#name} > NW)) && NW=${#name}
		((${#folder} > FW)) && FW=${#folder}
		if [[ -n ${P_WP[i]:-} ]]; then lab[i]=${P_WP[i]}; elif ((i < 9)); then lab[i]=$((i + 1)); else lab[i]=""; fi
		((${#lab[i]} + 2 > KW)) && KW=$((${#lab[i]} + 2))
		# VER: the row's user's tmux-revive, or [U] when that user has none (U has the command
		# to install it). A linked computer whose rows say nothing of whose tmux it is has a
		# tmux-revive from before users: [U] there too, as U updates it.
		v=${P_INST[i]:-}
		if [[ $v == owner ]]; then
			v=$VERSION
			[[ -n ${P_HOST[i]} ]] && { v=${RVER[${P_HOST[i]}]:-}; [[ $v =~ $VER_RE ]] || v=""; }
		elif [[ -z $v && -n ${P_USER[i]:-} ]]; then v="[U]"
		elif [[ -n ${P_HOST[i]} && -n ${P_RID[i]:-} && -z ${ROWNER[${P_HOST[i]}]:-} ]]; then v="[U]"; fi
		ver[i]=$v
		((${#v} > VW)) && VW=${#v}
		((${#P_USER[i]} > UW)) && UW=${#P_USER[i]}
		v=${P_ACCT[i]:-}
		[[ -n $v ]] && as=1
		((${#v} > AW)) && AW=${#v}
		# Its agent waiting for access through here: said in its STATE, unless it asks a question.
		st=${P_STATE[i]}
		[[ $st != asking && -n ${P_NAME[i]} && $gw == *" ${P_NAME[i]}@${P_HOST[i]:-${AGENT_SAY_HOST:-$HOST}} "* ]] && st=grant
		# A names-only row of a computer whose link isn't working: not connected, as its heading.
		[[ $st == linked && ${LUP[${P_HOST[i]:-}]:-} != 1 ]] && st=offline
		# Whether the row needs you (a question, access waiting, ready to go on after a usage
		# limit, [U]), and how many on each
		# computer do, for its heading.
		stc[i]=$st need[i]=0 key=${P_HOST[i]:-.}
		cnt[$key]=$((${cnt[$key]:-0} + 1))
		[[ $st == asking || $st == grant || $st == ready || ${ver[i]} == "[U]" ]] && need[i]=1 needc[$key]=$((${needc[$key]:-0} + 1))
	done
	((NW > 29)) && NW=29
	((FW > 35)) && FW=35
	((UW > 10)) && UW=10
	((AW > 12)) && AW=12
	((VW > 11)) && VW=11
	# More rows than the list has room for (PH, from draw): it scrolls, and its rows are one
	# narrower for the scroll bar.
	local tot=${#NAV[@]} cw=$IW
	((tot > PH)) && cw=$((IW - 1))
	# USER, ACCOUNT and VER, and a space after each.
	extra=$((UW + VW + 2 + (as ? AW + 1 : 0)))
	GW=$((cw - 67 - KW - NW - FW - extra))
	sw=2 # STATE is 20 wide, room for AGENT'S TURN DONE and a gap; 18 when the panel is narrow
	# A narrow panel cuts GIT first, down to 13, then the folder and the name, down to 10. Too
	# narrow for that, the folder and GIT go and the name has their room: the narrowest panel
	# takes the name down to 10 to keep CTX LEFT.
	v=$((13 - GW < FW - 10 ? 13 - GW : FW - 10)); ((v > 0)) && FW=$((FW - v)) GW=$((GW + v))
	v=$((13 - GW < NW - 10 ? 13 - GW : NW - 10)); ((v > 0)) && NW=$((NW - v)) GW=$((GW + v))
	((GW < 13)) && wide=0 sw=0 NW=$((cw - 63 - KW - extra))
	# Narrower still, ACCOUNT goes before the name gets under 10, then USER and VER.
	((NW < 10 && as)) && as=0 NW=$((NW + AW + 1)) extra=$((extra - AW - 1))
	((NW < 10)) && us=0 NW=$((NW + extra))
	# Built from the same widths as the rows below, so the columns line up.
	local hdr num
	fld ' #' $((KW + 3)); hdr=$FLD
	fld NAME $((NW + 1)); hdr+=$FLD
	if ((us)); then
		fld USER $((UW + 1)); hdr+=$FLD
		((as)) && fld ACCOUNT $((AW + 1)) && hdr+=$FLD
		fld VER $((VW + 1)); hdr+=$FLD
	fi
	fld APP 10; hdr+=$FLD
	fld STATE $((18 + sw)); hdr+=$FLD
	if ((wide)); then
		fld FOLDER $((FW + 1)); hdr+=$FLD
		fld GIT $((GW + 1)); hdr+=$FLD
	fi
	fld CPU 13; hdr+="$FLD   MEM  "
	fld 'CTX LEFT' 10; hdr+=$FLD
	((tot > PH)) && RBAR=" "
	row "$GRY$hdr$R"
	RBAR=""
	# The list's rows (NAV's order), and which need you, before the window's share is cut out.
	local -a lr=() ln=()
	local en c group sl
	for en in ${NAV[@]+"${NAV[@]}"}; do
		# One heading per computer, once panes from a linked one are listed: a linked one's says
		# how many panes it has and how many of them need you, which shows when it's folded.
		if [[ $en == h:* ]]; then
			group=${en#h:}
			if [[ -z $group ]]; then
				lr+=("$BLU▓▒░$R $B$BWHT${HOST^^}$R $GRY· this computer$R") ln+=(0)
				continue
			fi
			c=${cnt[$group]:-0}
			if [[ $HSEL == "$group" ]]; then mark="$BYEL▶$R$BLU▒░$R $REV$B$BCYN${group^^}$R"; else mark="$BLU▓▒░$R $B$BWHT${group^^}$R"; fi
			# Its link working, or not: then the key that makes it again (B), whatever the reason.
			if [[ ${LUP[$group]:-} == 1 ]]; then mark+=" $GRY· linked · $c pane"
			else mark+=" $GRY· not connected ·$R $BBLU[$B${BYEL}B$R$BBLU]$R${BWHT}ridge$R $GRY· $c pane"; fi
			((c == 1)) || mark+=s
			mark+=$R
			((${needc[$group]:-0})) && mark+=" $GRY·$R $B$BMAG${needc[$group]} needs you$R"
			lr+=("$mark") ln+=($((${needc[$group]:-0} > 0)))
			continue
		fi
		i=$en
		name=${nm[i]}
		printf -v pad '%*s' $((KW - ${#lab[i]} - 2)) ''
		if [[ -n ${lab[i]} ]]; then key="$BBLU[$BWHT$B${lab[i]}$R$BBLU]$R$pad"; else key="$GRY ·$R$pad"; fi
		folder=${P_DIR[i]/#$HOME/\~}
		folder=${folder##*/}
		git=${P_GIT[i]}
		cells="$key "
		sl=0; [[ -z $HSEL ]] && ((i == SEL)) && sl=1
		if ((sl)); then mark="$BYEL▶$R"; else mark=" "; fi
		cells+="$mark "
		fld "$name" "$NW"
		if ((sl)); then cells+="$REV$BCYN$FLD$R "
		elif [[ -z ${P_NAME[i]} ]]; then cells+="$GRY$FLD$R "
		else cells+="$BWHT$FLD$R "; fi
		if ((us)); then
			fld "${P_USER[i]:-}" "$UW"
			cells+="$CYN$FLD$R "
			if ((as)); then
				fld "${P_ACCT[i]:-}" "$AW"
				cells+="$CYN$FLD$R "
			fi
			fld "${ver[i]}" "$VW"
			if [[ ${ver[i]} == "[U]" ]]; then cells+="$BYEL$FLD$R "
			elif [[ -n ${ver[i]} && -n $VERSION ]] && ver_lt "${ver[i]}" "$VERSION"; then cells+="$BYEL$FLD$R "
			else cells+="$GRY$FLD$R "; fi
		fi
		fld "${P_APP[i]}" 9
		if ((P_AGENT[i])); then cells+="$BCYN$FLD$R "; else cells+="$CYN$FLD$R "; fi
		state_cell "${stc[i]}" "$i"
		cells+=$CELL
		((sw)) && cells+=$CPAD
		if ((wide)); then
			fld "$folder" "$FW"
			cells+="$BBLU$FLD$R "
			fld "$git" "$GW"
			if [[ $git == *\* ]]; then cells+="$BYEL$FLD$R "; else cells+="$GRN$FLD$R "; fi
		fi
		# Names-only rows from a link have nothing measured: leave CPU and memory blank.
		if [[ ${P_STATE[i]} != linked ]]; then
			meter "${P_CPU[i]}"
			human "${P_MEM[i]}"
			printf -v num '%4s%%  %6s' "${P_CPU[i]}" "$HUMAN"
			cells+="$BCYN$METER$R $num"
			ctx_cell "${P_CTX[i]}" "${P_AGENT[i]}"
			cells+="  $CTX_CELL"
		fi
		lr+=("$cells") ln+=("${need[i]}")
	done
	((n)) || { row "$GRY  no tmux panes found$R"; return; }
	# The window: PH rows from PO, moved just enough to keep the selection in view. Rows that
	# need you above or below it light that end's arrow.
	nav_at
	((NAT < PO)) && PO=$NAT
	((NAT >= PO + PH)) && PO=$((NAT - PH + 1))
	((PO > tot - PH)) && PO=$((tot - PH))
	((PO < 0)) && PO=0
	local up=0 dn=0
	for ((i = 0; i < tot; i++)); do
		((ln[i])) || continue
		((i < PO)) && up=1
		((i >= PO + PH)) && dn=1
	done
	sbar "$PH" "$tot" "$PO" "$up" "$dn" "${WB[0]}"
	local w
	for ((i = 0; i < PH && PO + i < tot; i++)); do
		RBAR=${SB[i]:-}
		c=${lr[PO + i]}
		# With the focus in PANES, the selected row has a faint background right across, so its
		# numbers on the far right are easy to match to its name. Every reset puts it back.
		if ((WF == 0 && PO + i == NAT)); then
			w=$IW
			[[ -n $RBAR ]] && w=$((IW - 1))
			vlen "$c"
			((VLEN > w)) && { trim_colored "$c" "$w"; c=$TRIM VLEN=$w; }
			printf -v pad '%*s' $((w - VLEN)) ''
			c="$SELBG${c//$R/$R$SELBG}$pad$R"
			row "$c" "$w"
		else
			row "$c"
		fi
	done
	RBAR=""
}

ctx_cell() { # ctx_cell PERCENT AGENT -> CTX_CELL: context left as a meter, red as it runs out; a
	# dash for an agent that keeps no count the panel can read, nothing for anything else
	local c
	CTX_CELL=""
	if [[ -z $1 ]]; then (($2)) && CTX_CELL="$GRY·····    –$R"; return 0; fi
	if (($1 <= 15)); then c=$BRED; elif (($1 <= 40)); then c=$BYEL; else c=$BGRN; fi
	meter "$1"
	printf -v CTX_CELL '%s %3s%%' "$c$METER$R" "$1"
}
# kc KEY LABEL -> KC: a key as the command bar shows it. kcs KEY LABEL...: several, two spaces apart
kc() { KC="$BBLU[$B$BYEL$1$R$BBLU]$R$BWHT$2$R"; }
kcs() {
	local k=""
	while (($# >= 2)); do kc "$1" "$2"; k+="${k:+  }$KC"; shift 2; done
	KC=$k
}
# The tips under the hidden peek's title, one at a time, the next every TIP_SECS (30). A key
# in [brackets] is drawn as the key bar draws keys. One too wide for the panel is passed over.
TIPS=(
	"Turn [P]eek on to preview a selected session."
	"[U]pdate Revive on all open sessions. Some user sessions require a manual update."
	"[B]ridge a server so that its code sessions are discoverable."
	"[N]ame a Tmux pane so other code sessions can reference it."
	"Send a [M]essage to any connected code session."
	"[O]pen the selected Tmux pane on this computer and work in it."
	"When a code session asks a question, press [Enter] and answer from the peek window."
	"[G]rant access when one code session requests to talk to another."
	"[⇧J] and [⇧K] move between windows. [j] and [k] move inside one."
	"[0]-[9] jump to a tmux window. [0] is window 10."
	"[D]etach and come back anytime. Every session, Claude too, picks up where it left off."
	"[S]ave a snapshot now. It also saves on its own when you [D]etach."
	"[A]rt changes the artwork. [?] opens help."
	"Computer shut down mid-task? After the restart, Revive asks each session to pick up where it left off."
)
TIP_SECS=${REVIVE_PANEL_TIP_SECS:-30}
[[ $TIP_SECS =~ ^[1-9][0-9]{0,4}$ ]] || TIP_SECS=30
tip_line() { # -> TIPL: this moment's tip, centered in the panel's width and coloured
	local n=${#TIPS[@]} i j t c=""
	i=$((${SNAP_SECS:-$SECONDS} / TIP_SECS % n))
	for ((j = 0; j < n; j++)); do t=${TIPS[(i + j) % n]}; ((${#t} <= IW - 2)) && break; done
	((${#t} > IW - 2)) && t="[P]eek"
	rep ' ' $(((IW - ${#t}) / 2))
	while [[ $t =~ ^([^[]*)\[([^]]+)\](.*)$ ]]; do
		c+="$CYN${BASH_REMATCH[1]}$BBLU[$B$BYEL${BASH_REMATCH[2]}$R$BBLU]$R" t=${BASH_REMATCH[3]}
	done
	TIPL="$REP$c$CYN$t$R"
}
# pane_screen ARRAY %ID [-e]: the pane's screen into ARRAY, a line each, as capture-pane gives
# it (-e: with its colours). With a snapshot (REVIVE_PANEL_SNAP), the one it holds (SCREEN, or
# SCREEN_E coloured) if it's of that pane (SCREEN_ID), else none.
SCREEN_ID="" SCREEN=() SCREEN_E=()
pane_screen() {
	if [[ -z $SNAP ]]; then mapfile -t "$1" < <(tm capture-pane ${3:+"$3"} -p -t "$2" 2>/dev/null); return 0; fi
	local _ps_s=SCREEN${3:+_E}
	eval "$1=()"
	[[ $SCREEN_ID == "$2" ]] && eval "$1=(\${$_ps_s[@]+\"\${$_ps_s[@]}\"})"
	return 0
}
draw_peek() { # draw_peek LINES: the bottom of the selected pane's screen, or the question it's asking
	local -a L=()
	local id=${P_ID[SEL]:-} i keys name=${P_NAME[SEL]:-${P_LOC[SEL]:-}} fc=4 ft=""
	if [[ ${P_STATE[SEL]:-} == asking ]]; then
		draw_question "$1"
		return
	fi
	((WF == 1)) && fc=6 ft="▸ "
	kc p " hide"
	# Its agents working in the background don't keep it from taking what you type.
	if [[ ${P_STATE[SEL]:-} == agents ]]; then sectk "${ft}PEEK · $name · agents busy, takes input" "$KC" $fc "${WB[1]}" "${WK[1]}"
	elif [[ ${P_STATE[SEL]:-} == limit ]]; then
		lim_when "${P_LIM[SEL]:-}"
		lim_left "${P_LIM[SEL]:-}"
		sectk "${ft}PEEK · $name · usage limit${LWHEN:+, back $LWHEN (in $LLEFT)}" "$KC" $fc "${WB[1]}" "${WK[1]}"
	elif [[ ${P_STATE[SEL]:-} == ready && ${P_LWHY[SEL]:-} == plan ]]; then sectk "${ft}PEEK · $name · new plan, ready to resume" "$KC" $fc "${WB[1]}" "${WK[1]}"
	elif [[ ${P_STATE[SEL]:-} == ready ]]; then sectk "${ft}PEEK · $name · limit lifted, ready to resume" "$KC" $fc "${WB[1]}" "${WK[1]}"
	elif [[ -n ${P_SRV[SEL]:-} ]]; then sectk "${ft}PEEK · $name · a server it started runs" "$KC" $fc "${WB[1]}" "${WK[1]}"; else sectk "${ft}PEEK · $name" "$KC" $fc "${WB[1]}" "${WK[1]}"; fi
	if [[ -n ${P_HOST[SEL]:-} ]]; then
		remote_peek 60 # all it may ask for, to scroll back through
	elif [[ -n $id ]]; then
		pane_screen L "$id"
		for i in "${!L[@]}"; do clean "L[$i]"; done # capture-pane passes C1 characters through
	fi
	peek_rows "$1" "$GRY" 0 "${WB[1]}"
}
# peek_rows LINES COLOUR STYLED BAR-COLOUR: the bottom of its screen (L), row for row: the box's
# last line is the pane's last line of text, and it reads upward from there, each after
# a │ in COLOUR. STYLED 1: each line in its QSTYLE colour (the question), else dim. A screen
# shorter than the box is padded above, so the bottoms still line up; a taller one scrolls
# back PB rows from the bottom, with a scroll bar in BAR-COLOUR. A line wider than the box
# goes on in the rows under it (peek_wrap), so none of it is lost: the pane can be as wide as
# the panel, and the box is narrower by its border and scroll bar.
# peek_wrap WIDTH -> PWL, PWS, PWH: L as the box's rows, a line too long for WIDTH carried on in
# the rows under it, broken at a space when there's one in its second half. The rows it goes
# on in start as far in as the line's text does (a choice's, after its number), so a wrapped
# paragraph still reads as one. Each row
# keeps its line's QSTYLE (the highlighted choice's band goes on too) and its part of the
# line's QHI. Overflow that's only blanks or box drawing is cut as before: a rule drawn the
# pane's full width would otherwise leave a stub of a row under it.
PW_STUB='^[[:space:]─━═╌│┃╭╮╯╰┌┐└┘├┤┬┴┼]*$'
peek_wrap() {
	local w=$1 i s o r t cut next ind pad a b x y k
	PWL=() PWS=() PWH=()
	for i in "${!L[@]}"; do
		s=${L[i]} o=0 pad=""
		while :; do
			k=${#PWL[@]} r=$((w - ${#pad}))
			PWS[k]=${QSTYLE[i]:-}
			if ((${#s} <= r)) || [[ ${s:r} =~ $PW_STUB ]]; then
				cut=${#s} next=${#s}
			else
				t=${s:0:r+1} t=${t% *} # up to the last space that fits
				if [[ $t != "${s:0:r+1}" && -n ${t//[[:space:]│┃]/} ]] && ((${#t} > r / 2)); then cut=${#t} next=$((cut + 1))
				else cut=$r next=$r; fi
			fi
			PWL[k]=$pad${s:0:cut}
			if [[ -n ${QHI[i]:-} ]]; then
				read -r a b <<<"${QHI[i]}"
				x=$((a > o ? a : o)) y=$((a + b))
				((y > o + cut)) && y=$((o + cut))
				((y > o + r)) && y=$((o + r))
				((y > x)) && PWH[k]="$((x - o + ${#pad})) $((y - x))"
			fi
			((next < ${#s})) || break
			if ((!o)); then
				[[ $s =~ ^[[:space:]│┃]*(❯[[:space:]]*)?([0-9]+\.[[:space:]]+)? ]] # a choice's: under its text
				ind=${#BASH_REMATCH[0]}
				((ind > w / 2)) && ind=0
				printf -v pad '%*s' "$ind" ''
			fi
			s=${s:next} o=$((o + next))
		done
	done
}
peek_rows() {
	local h=$1 c=$2 n start i w=$((IW - 2)) vw=$IW st a b
	local -a PWL=() PWS=() PWH=()
	# Many blank rows under the last text go but one: an agent just resumed, or a screen just
	# cleared, has its text at the top and the rest blank, and the bottom alone showed nothing.
	# A row or two (under a question's footer) stay, so the bottoms still line up.
	blank_tail L
	# Wrapped at the box's width; if that's more rows than fit, the scroll bar takes a column,
	# so again at one narrower. From here on n, PB and the rest count the box's rows.
	peek_wrap "$w"
	((${#PWL[@]} > h && h > 0)) && peek_wrap $((IW - 3))
	n=${#PWL[@]}
	((PB > n - h)) && PB=$((n - h))
	((PB < 0)) && PB=0
	start=$((n - h - PB))
	((start < 0)) && start=0
	sbar "$h" "$n" "$start" 0 0 "$4"
	((${#SB[@]})) && w=$((IW - 3)) vw=$((IW - 1))
	for ((i = n; i < h; i++)); do row "$c│$R"; done
	for ((i = 0; i < h && start + i < n; i++)); do
		RBAR=${SB[i]:-}
		fld "${PWL[start + i]}" "$w"
		if (($3)); then st=${PWS[start + i]:-$BWHT}; else st=$DIM; fi
		if (($3)) && [[ -n ${PWH[start + i]:-} ]]; then
			read -r a b <<<"${PWH[start + i]}"
			row "$c│$R $st${FLD:0:a}$QBAND$B$BWHT${FLD:a:b}$R$st${FLD:a+b}$R" "$vw"
		else
			row "$c│$R $st$FLD$R" "$vw"
		fi
	done
	RBAR=""
}

# The question the selected pane is asking, in place of its peek: only the dialog at the
# bottom of its screen, bright, from the top of the box down. Enter answers it from here (keys
# go to the pane until Ctrl-]); a chat with the agent is O, in the pane itself.
draw_question() { # draw_question LINES
	local id=${P_ID[SEL]:-} i keys ek name=${P_NAME[SEL]:-${P_LOC[SEL]:-}} ft=""
	local -a fits=()
	# Focused, or answering, its title says so; its band stays magenta, the asking colour.
	((WF == 1)) && ft="▸ "
	if ((ANSWERING)); then
		# [Enter] picks the choice the cursor is on, but on an empty free-text choice it opens the
		# box to type the answer in (Claude Code would take it as declining). On the free-text
		# choice, empty or not, [E]dit opens that box too.
		if ((QON && QEMPTY)); then kcs Enter " type" E dit
		elif ((QON)); then kcs Enter " select" E dit
		else kcs Enter " select"; fi
		ek=$KC
		kcs Esc " or" "Ctrl-]" " leaves"
		# Short of room, "keys go to" goes first (the title names the pane), then how to leave
		# (the key bar says it too). While keys are on their way to a linked computer (QSPIN),
		# the spinner and where they're going stand in its place, then the spinner alone.
		tab "${ft}QUESTION · $name" 5
		vlen "$TAB"; i=$VLEN
		fits=("$B${BMAG}keys go to $name$R  $ek  $KC" "$ek  $KC" "$ek")
		[[ -n $QSPIN ]] && fits=("$B$BMAG⟳ sending to $QSPIN…$R  $ek  $KC" "$B$BMAG⟳ sending to $QSPIN…$R  $ek" "$B$BMAG⟳$R  $ek" "$ek")
		for keys in ${fits[@]+"${fits[@]}"}; do
			vlen "$keys"; ((VLEN <= W - 8 - i)) && break
		done
	else
		if [[ -n ${P_HOST[SEL]:-} ]]; then kcs Enter " answer"; else kcs Enter " answer" O " open the chat"; fi
		keys=$KC
	fi
	sectk "${ft}QUESTION · $name" "$keys" 5 "${WB[1]}" "${WK[1]}"
	if ((ANSWERING)); then
		L=(${QL[@]+"${QL[@]}"}) # answer() has just read it
	elif [[ -n ${P_HOST[SEL]:-} ]]; then
		remote_peek 60
	elif [[ -n $id ]]; then
		pane_screen L "$id"
		for i in "${!L[@]}"; do clean "L[$i]"; done
	fi
	# The dialog sits at the bottom of the agent's screen, so show that bottom row for row,
	# exactly like the peek: the question, every choice and the footer, nothing cut out.
	# (Cutting it at a rule lost the question: Claude Code draws one between its choices.)
	question_parts
	QHI=()
	[[ -z ${P_HOST[SEL]:-} && -n $id ]] && qhi "$id"
	peek_rows "$1" "$BMAG" 1 "$BMAG"
}

# qhi %ID -> QHI[i]="START LENGTH": on a question's tab bar ("←  ☐ Fruit  ✔ Submit  →"), the
# tab Claude Code highlights, which it marks only by a background colour that the plain
# capture loses. Read from the pane's coloured capture, SGR codes only; START counts
# characters of the plain line, which is the same text. Drawn on the QBAND (peek_rows).
# OpenCode marks its highlighted choice by colour alone too: its number in its label's colour,
# where the others' numbers are dimmer than their labels. The one choice like that, from its
# number to its end (none when more are: a screen with no colours).
qhi() {
	local i=0 s p c pos st en on n=0 hit=-1 a b t # i=0: no lines at all (a pane gone while answered), and set -u holds
	local oc='^([[:space:]]*┃[[:space:]]*)([0-9]+\.[[:space:]]+)[^[:space:]]'
	local -a E=() P=()
	QHI=()
	for i in "${!L[@]}"; do [[ ${L[i]} =~ ^[[:space:]]*←.*→[[:space:]]*$ || ${L[i]} =~ $oc ]] && break; done
	[[ ${L[i]:-} =~ ^[[:space:]]*←.*→[[:space:]]*$ || ${L[i]:-} =~ $oc ]] || return 0
	pane_screen E "$1" -e
	for i in "${!L[@]}"; do
		[[ ${L[i]} =~ ^[[:space:]]*←.*→[[:space:]]*$ ]] || continue
		s=${E[i]:-} pos=0 st=-1 en=-1 on=0
		while [[ -n $s ]]; do
			if [[ $s =~ ^$e\[([0-9\;:]*)m ]]; then
				s=${s:${#BASH_REMATCH[0]}}
				IFS=';' read -ra P <<<"${BASH_REMATCH[1]:-0}"
				((${#P[@]})) || P=(0)
				for ((c = 0; c < ${#P[@]}; c++)); do
					p=${P[c]%%:*}
					case $p in
					"" | 0 | 27 | 49) on=0 ;;
					7 | 4[0-7] | 10[0-7]) on=1 ;;
					48) on=1; [[ ${P[c + 1]:-} == 5 ]] && ((c += 2)); [[ ${P[c + 1]:-} == 2 ]] && ((c += 4)) ;;
					38 | 58) [[ ${P[c + 1]:-} == 5 ]] && ((c += 2)); [[ ${P[c + 1]:-} == 2 ]] && ((c += 4)) ;;
					esac
				done
			else
				[[ ${s:0:1} == "$e" ]] && { s=${s:1}; continue; } # any other escape: not text
				if ((on)) && [[ ${s:0:1} != " " || $st -ge 0 ]]; then ((st < 0)) && st=$pos; [[ ${s:0:1} != " " ]] && en=$pos; fi
				s=${s:1} pos=$((pos + 1))
			fi
		done
		((st >= 0 && en >= st)) && QHI[i]="$st $((en - st + 1))"
	done
	for i in "${!L[@]}"; do
		[[ ${L[i]} =~ $oc ]] || continue
		a=${#BASH_REMATCH[1]} b=$((${#BASH_REMATCH[1]} + ${#BASH_REMATCH[2]}))
		fg_at "${E[i]:-}" "$a" "$b"
		[[ $FGA == "$FGB" ]] && n=$((n + 1)) hit=$i
	done
	((n == 1)) || return 0
	[[ ${L[hit]} =~ $oc ]]
	a=${#BASH_REMATCH[1]} t=${L[hit]%"${L[hit]##*[![:space:]]}"}
	QHI[hit]="$a $((${#t} - a))"
}
# fg_at COLOURED-LINE A B -> FGA, FGB: the text colour (its SGR codes, empty for the default) at
# characters A and B of the line's text; FGA "?" and FGB "!" when the text is shorter.
fg_at() {
	local s=$1 pos=0 fg="" c p
	local -a P=()
	FGA="?" FGB="!"
	while [[ -n $s ]] && ((pos <= $3)); do
		if [[ $s =~ ^$e\[([0-9\;:]*)m ]]; then
			s=${s:${#BASH_REMATCH[0]}}
			IFS=';' read -ra P <<<"${BASH_REMATCH[1]:-0}"
			((${#P[@]})) || P=(0)
			for ((c = 0; c < ${#P[@]}; c++)); do
				p=${P[c]}
				case $p in
				"" | 0 | 39) fg="" ;;
				3[0-7] | 9[0-7] | 38:*) fg=$p ;;
				38)
					if [[ ${P[c + 1]:-} == 5 ]]; then fg="38;5;${P[c + 2]:-}" c=$((c + 2))
					elif [[ ${P[c + 1]:-} == 2 ]]; then fg="38;2;${P[c + 2]:-};${P[c + 3]:-};${P[c + 4]:-}" c=$((c + 4)); fi ;;
				48 | 58)
					if [[ ${P[c + 1]:-} == 5 ]]; then c=$((c + 2))
					elif [[ ${P[c + 1]:-} == 2 ]]; then c=$((c + 4)); fi ;;
				esac
			done
		else
			[[ ${s:0:1} == "$e" ]] && { s=${s:1}; continue; } # any other escape: not text
			((pos == $2)) && FGA=$fg
			((pos == $3)) && FGB=$fg
			s=${s:1} pos=$((pos + 1))
		fi
	done
}

# question_parts: a colour for each line of L by what it is, so the question stands out:
# the question itself bold yellow, the highlighted choice bold bright white on a band, the other
# choices white with their descriptions dim, the history above and the footer grey. Only
# colours are chosen here, nothing is cut, so a dialog shaped some other way just looks
# plainer. Codex marks its highlighted choice with a › where Claude Code has a ❯, draws no
# rule over its dialog (two blank lines set it apart instead), and ends it in key hints,
# "enter select · esc back". Pi's example tools mark theirs "> 2.". Pi's own dialogs number
# nothing: over their key hint ("escape/ctrl+c cancel") and the blank line on it, a run of
# choices, "→" on the highlighted one (a wrapped one goes on, one space in, in its colour), or
# its text box's "> typed" line. -> QSTYLE[i]
question_parts() {
	local i first=-1 top=-1 last=-1
	local hint='(Esc to|Enter to|to navigate|to cancel|[Ee]nter (select|confirm|submit|choose|toggle|edit|done)|[Ee]sc (back|cancel|close|dismiss)|escape/ctrl\+c cancel)'
	QSTYLE=()
	for ((i = ${#L[@]} - 1; i >= 0; i--)); do [[ ${L[i]} =~ $hint ]] && { last=$i; break; }; done
	if ((last > 0)) && [[ ${L[last]} == *escape/ctrl+c\ cancel* ]]; then
		i=$((last - 1))
		while ((i >= 0)) && [[ ${L[i]} =~ ^[[:space:]]*$ ]]; do ((i--)); done
		while ((i >= 0)) && ! [[ ${L[i]} =~ ^[[:space:]]*$ ]]; do first=$i; ((i--)); done
		if ((first >= 0)); then
			for ((i = first - 1; i >= 0; i--)); do [[ ${L[i]} =~ ^[[:space:]]*[─━═╌]{8,} ]] && { top=$i; break; }; done
			((top < 0)) && top=$((first > 6 ? first - 6 : 0))
			for ((i = 0; i < ${#L[@]}; i++)); do
				if ((i < top)); then QSTYLE[i]=$GRY$DIM
				elif [[ ${L[i]} =~ ^[[:space:]]*[─━═╌]{8,} ]]; then QSTYLE[i]=$MAG
				elif ((i < first)); then QSTYLE[i]=$B$BYEL
				elif ((i >= last)); then QSTYLE[i]=$GRY
				elif [[ ${L[i]} =~ ^[[:space:]]*\([0-9]+/[0-9]+\)[[:space:]]*$ ]]; then QSTYLE[i]=$GRY # its scroll counter
				elif [[ ${L[i]} =~ ^(\ →\ |\>(\ |$)) ]]; then QSTYLE[i]=$QBAND$B$BWHT
				elif ((i > first)) && [[ ${L[i]} =~ ^\ [^[:space:]] ]]; then QSTYLE[i]=${QSTYLE[i - 1]} # a wrapped choice
				else QSTYLE[i]=$BWHT; fi
			done
			return 0
		fi
	fi
	last=-1
	# The first choice: "1." (or "❯ 1.", "> 1.") nearest the bottom that starts a run of choices.
	for ((i = ${#L[@]} - 1; i >= 0; i--)); do
		[[ ${L[i]} =~ ^[[:space:]│┃]*([❯›][[:space:]]*|\>[[:space:]]+)?1\.[[:space:]] ]] && { first=$i; break; }
	done
	((first < 0)) && return 0
	# OpenCode's dialog has no rule over it: its box's ┃ runs down its left side from the top.
	if [[ ${L[first]} =~ ^[[:space:]]*┃ ]]; then
		for ((top = first; top > 0; top--)); do [[ ${L[top - 1]} =~ ^[[:space:]]*┃ ]] || break; done
	fi
	# The dialog's top: the nearest rule above the first choice, else the blank-line gap.
	for ((i = first - 1; top < 0 && i >= 0 && i >= first - 20; i--)); do
		[[ ${L[i]} =~ ^[[:space:]]*[─━═╌]{8,} ]] && { top=$i; break; }
	done
	# No rule: above the question, past the blank lines under it, two blank lines in a row.
	if ((top < 0)); then
		i=$((first - 1))
		while ((i > 0)) && [[ ${L[i]} =~ ^[[:space:]]*$ ]]; do ((i--)); done
		while ((i > 0 && i >= first - 10)); do
			[[ ${L[i]} =~ ^[[:space:]]*$ && ${L[i - 1]} =~ ^[[:space:]]*$ ]] && { top=$i; break; }
			((i--))
		done
	fi
	((top < 0)) && top=$((first > 6 ? first - 6 : 0))
	# The footer: "Enter to select", "Esc to cancel" and the like, after the choices.
	for ((i = ${#L[@]} - 1; i > first; i--)); do
		[[ ${L[i]} =~ (Esc to|Enter to|to navigate|to cancel|[Ee]nter (select|confirm|submit|choose|toggle|edit|done)|[Ee]sc (back|cancel|close|dismiss)) ]] && { last=$i; break; }
	done
	for ((i = 0; i < ${#L[@]}; i++)); do
		if ((i < top)); then QSTYLE[i]=$GRY$DIM                          # history above it
		elif [[ ${L[i]} =~ ^[[:space:]]*[─━═╌]{8,} ]]; then QSTYLE[i]=$MAG  # its rules
		elif ((i < first)); then QSTYLE[i]=$B$BYEL                         # the question
		elif ((last >= 0 && i >= last)); then QSTYLE[i]=$GRY                # the footer
		# The highlighted choice brighter than the rest, on the QBAND.
		elif [[ ${L[i]} =~ ^[[:space:]│┃]*([❯›]|\>[[:space:]]+[0-9]+\.).*\[[^[:space:]]\] ]]; then QSTYLE[i]=$QBAND$B$BGRN # highlighted, and ticked
		elif [[ ${L[i]} =~ ^[[:space:]│┃]*([❯›]|\>[[:space:]]+[0-9]+\.) ]]; then QSTYLE[i]=$QBAND$B$BWHT # the highlighted choice
		elif [[ ${L[i]} =~ ^[[:space:]│┃]*[0-9]+\.[[:space:]]*\[[^[:space:]]\] ]]; then QSTYLE[i]=$B$BGRN # a ticked choice ([✔], as Claude Code greens it)
		elif [[ ${L[i]} =~ ^[[:space:]│┃]*(\[.\][[:space:]]*)?[0-9]+\. ]]; then QSTYLE[i]=$BWHT # a choice
		# A multi-select's Next or Submit, a choice too though it has no number: white like
		# them, not grey like a description, which read as not to be used.
		elif [[ ${L[i]} =~ ^[[:space:]│┃]*(Next|Submit)[[:space:]]*$ ]]; then QSTYLE[i]=$BWHT
		else QSTYLE[i]=$GRY; fi                                               # a choice's description
	done
}

# remote_intros -> RINTROS: access waiting on a linked computer whose link works, as its check-in
# last listed it (agent-say's poller writes links/HOST/intros: ID FROM TO HELD CREATED, by tabs),
# each "HOST ID FROM TO". Not while its link isn't working: that list is stale. G answers them.
remote_intros() {
	local d h id f t n c nre='^[A-Za-z0-9][A-Za-z0-9_.:+=-]*@[A-Za-z0-9][A-Za-z0-9._-]*$'
	RINTROS=()
	for d in "$ASTATE"/links/*/; do
		h=$(basename "$d")
		[[ -f $d/on && ${LUP[$h]:-} == 1 && $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || continue
		while IFS=$'\t' read -r id f t n c || [[ -n $id ]]; do
			[[ $id =~ ^[0-9a-f]{32}$ && $f =~ $nre && $t =~ $nre && $n =~ ^[0-9]{1,6}$ && $c =~ ^[0-9]{1,12}$ ]] && RINTROS+=("$h $id $f $t")
			id=""
		done < <(head -n 50 "$d/intros" 2>/dev/null)
	done
}

messages() { # -> MSG lines for the message center; INTRO_ON
	MSG=()
	local h b from to when id rest qn why k i j d c f t gn now more
	local -a H=() BS=() WAIT=() ASKS=() OLDM=()
	local -A asks=() last=() shown=()
	# Access waiting on you, by its introduction's time: a held message's id starts with it.
	INTRO_ON=0 # anything for G: access waiting, or approved or declined and not yet lapsed (the key bar offers G)
	for d in "$ASTATE"/intros/*/; do
		[[ -f $d/from ]] || continue
		INTRO_ON=1
		ASKS+=("$d")
		c=$(head -n 1 "$d/created" 2>/dev/null)
		[[ $c =~ ^[0-9]{1,12}$ ]] && asks[$c]=1
	done
	# And on a linked computer: G lists those too.
	remote_intros
	((${#RINTROS[@]})) && INTRO_ON=1
	if [[ -f $AMAIL ]]; then
		# A held message gets a row when it's held and another when its fate is known, under
		# the same id: only the last one for each is shown, so its row says what became of it.
		while IFS=$'\t' read -r h b; do
			clean h b
			[[ $h =~ ^\#\#\ \[([^ ]+)\ -\>\ ([^ ]+)\ ([^]]+)\]\ \#([^ ]+)(.*)$ ]] || continue
			k="${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[4]}"
			j=${last[$k]:-}; [[ -n $j ]] && H[j]="" # superseded (j is a number set here, never text)
			last[$k]=${#H[@]}
			H+=("$h") BS+=("$b")
		done < <(tail -n 600 "$AMAIL" 2>/dev/null | awk '/^## \[/{h=$0; getline b; print h "\t" b}' | tail -n 40)
		for i in "${!H[@]}"; do
			[[ -n ${H[i]} ]] || continue
			[[ ${H[i]} =~ ^\#\#\ \[([^ ]+)\ -\>\ ([^ ]+)\ ([^]]+)\]\ \#([^ ]+)(.*)$ ]] || continue
			from=${BASH_REMATCH[1]} to=${BASH_REMATCH[2]} when=${BASH_REMATCH[3]} id=${BASH_REMATCH[4]} rest=${BASH_REMATCH[5]} b=${BS[i]}
			# Written in UTC (agent-say's date -u): shown in this computer's time.
			iso_epoch "$when"
			if [[ -n $ISO_S ]]; then printf -v when '%(%H:%M)T' "$ISO_S"; else when=${when:11:5}; fi
			c=${id#h} c=${c%%.*} c=${c:-x}
			if [[ $rest == " (held: waiting for access)" && -n ${asks[$c]:-} ]]; then
				# Not failed: waiting on you. "waiting" first, so a narrow panel cuts the pair, not it.
				shown[$c]=1
				WAIT+=("$GRY$when$R $B$BYEL$BLINK⚑$R $B${BMAG}waiting for [G]rant access$R $BWHT$from$R$GRY→$R$BWHT$to$R $GRY· $b$R")
			elif [[ $rest == *"NOT DELIVERED"* ]]; then
				# Why, short: not the tab it was allowed for (closed, or no agent in it now).
				why=${rest#*NOT DELIVERED: } why=${why%)}
				[[ $why == *"has changed since it was given permission"* ]] && why="${to%@*} has changed since it was allowed"
				MSG+=("$GRY$when$R $BRED✗$R $BWHT$from$R$GRY→$R$BWHT$to$R ${BRED}not delivered: ${why:0:60}$R $GRY· $b$R")
			elif [[ $rest == " (held"* ]]; then
				MSG+=("$GRY$when$R $BYEL⏸$R $BWHT$from$R$GRY→$R$BWHT$to$R ${BYEL}held ·$R $GRY$b$R")
			else
				MSG+=("$GRY$when$R $BGRN✉$R $BWHT$from$R$GRY→$R$BWHT$to$R $GRY$b$R")
			fi
		done
		# The last four show under the waiting ones; older ones sit above them (OLDM), to scroll
		# back to.
		if ((${#MSG[@]} > 4)); then OLDM=(${MSG[@]+"${MSG[@]:0:${#MSG[@]}-4}"}) MSG=(${MSG[@]+"${MSG[@]: -4}"}); fi
	fi
	# One waiting whose held rows are older than the ones read: from its introduction instead.
	for d in ${ASKS[@]+"${ASKS[@]}"}; do
		c=$(head -n 1 "$d/created" 2>/dev/null)
		[[ -n $c && -n ${shown[$c]:-} ]] && continue
		f=$(head -n 1 "$d/from") t=$(head -n 1 "$d/to") b=$(head -c 200 "$d/intro" 2>/dev/null)
		clean f t b
		[[ $c =~ ^[0-9]{1,12}$ ]] && printf -v when '%(%H:%M)T' "$c" || when="--:--"
		WAIT+=("$GRY$when$R $B$BYEL$BLINK⚑$R $B${BMAG}waiting for [G]rant access$R $BWHT$f$R$GRY→$R$BWHT$t$R${b:+ $GRY· $b$R}")
	done
	# Waiting ones first, so other messages never push them off: a few, then a count.
	if ((${#WAIT[@]} > 3)); then
		more=$((${#WAIT[@]} - 2))
		WAIT=(${WAIT[@]+"${WAIT[@]:0:2}"} "$B$BYEL$BLINK⚑$R $B$BMAG$more more waiting for [G]rant access$R")
	fi
	((${#WAIT[@]} + ${#MSG[@]})) || MSG+=("$GRY no messages yet · ask an agent to use agent-say$R")
	MSG=(${OLDM[@]+"${OLDM[@]}"} ${WAIT[@]+"${WAIT[@]}"} ${MSG[@]+"${MSG[@]}"})
	MOLD=${#OLDM[@]}                     # how many older ones sit above
	MWAIT=$((${#WAIT[@]} ? MOLD : -1)) # where the waiting ones start, if any
	# Approved: allow lines within their day with a minute left, as G lists them (agent-say culls
	# the rest when G is pressed).
	local ttl=${AGENT_SAY_SESSION_TTL:-86400}
	[[ $ttl =~ ^[1-9][0-9]{0,9}$ ]] || ttl=86400
	now_s
	now=$NOW
	# Declined ones too: G lists them, to clear one.
	read -r gn d <<<"$(awk -v c="$((now - ttl + 59))" '$6 ~ /^[0-9]+$/ && $6 > c {n += $1 == "allow"; d += $1 == "deny"} END {print n + 0, d + 0}' "$ASTATE/grants" 2>/dev/null)"
	((d)) && INTRO_ON=1
	((gn)) && INTRO_ON=1 && MSG+=("$BGRN✓$R $GRY$gn approved · $R$BBLU[$B${BYEL}G$R$BBLU]$R$GRY to see$R")
	# Only ones still being tried: their process rewrites msg.X.err every 2 s, and one a reboot
	# or logout ended (nothing touched in 5 minutes) is no longer waiting (agent-say queue_waiting).
	qn=$(find "$ASTATE/queue" -maxdepth 1 -name 'msg.*' -mmin -5 2>/dev/null | awk '{sub(/\.err$/, "")} !s[$0]++ {n++} END {print n + 0}')
	((qn)) && MSG+=("$BYEL⧗ $qn queued, waiting for a busy pane$R")
}

links_saves() { # -> SIDE lines: saves, then links
	SIDE=()
	local last at reason n iv d h up names mode al wn
	last=$(cd -P "$DIR/last" 2>/dev/null && pwd)
	# The folders in snapshots/ (as find -type d counts them: dot ones too, no links), without a
	# find and a wc each frame.
	n=0
	for d in "$DIR"/snapshots/* "$DIR"/snapshots/.[!.]* "$DIR"/snapshots/..?*; do
		[[ -d $d && ! -L $d ]] && ((n++))
	done
	iv=$(opt @revive-interval 60)
	if [[ -n $last && -f $last/state.json ]]; then
		IFS=$'\t' read -r at reason < <(jq -r '[.saved_at, .reason] | @tsv' "$last/state.json" 2>/dev/null)
		clean at reason
		SIDE+=("$BCYN▓ SAVED$R $BWHT${at:11:8}$R $GRY($reason)$R")
	else
		SIDE+=("$BCYN▓ SAVED$R $GRY never$R")
	fi
	SIDE+=("$GRY  $n kept · every ${iv}s · on detach$R")
	for d in "$ASTATE"/links/*/; do
		[[ -f $d/on ]] || continue
		h=$(basename "$d")
		up=${LUP[$h]:-}
		clean h
		names=$(grep -c . "$d/names" 2>/dev/null)
		# What the link lets that computer do here (agent-say link HOST --read-only / --allow).
		mode=""
		[[ -f $d/read-only ]] && mode+=" $BYEL· read-only$R"
		if [[ -f $d/allow ]]; then
			al=$(head -c 200 "$d/allow" | paste -sd, -)
			clean al
			mode+=" $BYEL· only ${al:0:40}$R"
		fi
		# Access waiting on that computer, as its check-in last counted it (agent-say's poller
		# writes it): a count here, only while linked; G lists them (remote_intros).
		# Right after the name, so a narrow panel cuts the rest, not it.
		wn=""
		read -r wn 2>/dev/null <"$d/waiting"
		[[ $wn =~ ^[1-9][0-9]{0,5}$ ]] || wn=""
		# Working or not, as gather found it (LUP, as the heading in PANES says). Not: B makes it
		# again, and its list says why it isn't.
		if [[ $up == 1 ]]; then
			SIDE+=("$BGRN●$R $BWHT$h$R${wn:+ $BYEL· ⚑ $wn awaiting approval$R}$mode $GRY· linked · ${names:-0} names$R")
		else
			SIDE+=("$BRED●$R $BWHT$h$R$mode $GRY· not connected ·$R $BBLU[$B${BYEL}B$R$BBLU]$R${BWHT}ridge$R")
		fi
	done
	for d in "$ASTATE"/peers/*/; do
		[[ -d $d ]] || continue
		h=$(basename "$d")
		clean h
		if young "$d/alive"; then SIDE+=("$BGRN◌$R $BWHT$h$R $GRY· checks in here$R"); fi
	done
	# Access waiting and approved here shows in MESSAGES (messages()); on a linked computer, as a
	# count on its row above.
	# ssh connections in panes that aren't linked yet: offered for linking with B.
	local i seen=" "
	for i in "${!P_SSH[@]}"; do
		h=${P_SSH[i]}
		[[ -z $h || $seen == *" $h "* ]] && continue
		seen+="$h "
		linked "$h" && continue
		SIDE+=("$BYEL◇$R $BWHT$h$R $GRY· ssh in ${P_NAME[i]:-${P_LOC[i]}} ·$R $BBLU[$B${BYEL}B$R$BBLU]$R${BWHT}ridge?$R")
	done
	for i in "${!X_SSH[@]}"; do
		h=${X_SSH[i]}
		[[ $seen == *" $h "* ]] && continue
		seen+="$h "
		linked "$h" && continue
		SIDE+=("$BYEL◇$R $BWHT$h$R $GRY· ssh in ${X_WHERE[i]} ·$R $BBLU[$B${BYEL}B$R$BBLU]$R${BWHT}ridge?$R")
	done
	((${#SIDE[@]} > 2)) || SIDE+=("$GRY  no links · ssh to a host and press B$R")
}

# draw_top: draw's rows from the top of the frame down to the CPU graph, and BH, the banner's
# height. Returns 1 when the ? page has drawn the rest instead.
draw_top() {
	local i counts w=0 a=0 s=0
	for ((i = 0; i < n; i++)); do
		case ${P_STATE[i]} in working | agents) ((w++)) ;; asking) ((a++)) ;; esac
		((P_AGENT[i])) && ((s++))
	done

	# Banner: block letters, a little CRT and the board's details. The big one when there's room.
	rep ═ $((W - 2))
	line "$FRAME╔$REP╗$R"
	local total=0 BAN=() now
	if ((lines - PH >= 30)); then
		BH=6
		monitor "$w" "$a" "$s"
		rep ─ 25
		now_s
		printf -v now '%(%a %H:%M:%S)T' "$NOW"
		local tag=("$BBLU░▒▓$R$B$BWHT T M U X $R$BBLU▓▒░$R" "$B${BCYN}C O N T R O L   P A N E L$R"
			"$GRY$REP$R" "$GRY node   $BWHT$HOST$R" "$GRY time   $BWHT$now$R"
			"$GRY sysop  $BWHT${USER:-you}$GRY · $n panes · $s agents$R")
		for i in 0 1 2 3 4 5; do
			padv "${tag[i]}" 36
			if ((IW >= 100)); then BAN[i]=" ${BIG_ROWS[i]}  ${MON[i]}   $PADV"; else BAN[i]=" ${BIG_ROWS[i]}  $PADV"; fi
		done
	else
		now_s
		printf -v now '%(%H:%M:%S)T' "$NOW"
		local tag=("$BBLU░▒▓$R$B$BWHT T M U X $R$BBLU▓▒░$R" "$B${BCYN}C O N T R O L   P A N E L$R" "$GRY node $BWHT$HOST$GRY · $now · $n panes · $s agents$R")
		local shade=("$BCYN" "$CYN" "$BBLU")
		for i in 0 1 2; do padv "${tag[i]}" 60; BAN[i]="  ${shade[i]}$B${BANNER[i]}$R   $PADV"; done
	fi
	# Whatever width is left beside the banner shows the scene.
	vlen "${BAN[0]}"
	local tw=$((IW - VLEN - 1))
	if ((tw >= 8)); then
		art "$tw" "$BH" still # beside the banner the scene holds still
		# Every banner row is as wide as the first (the letters, the CRT and the padded details).
		for ((i = 0; i < BH; i++)); do row "${BAN[i]} ${ART[i]}" "$IW"; done
	else
		for ((i = 0; i < BH; i++)); do row "${BAN[i]}"; done
	fi
	((HELP)) && { help_frame "$lines" "$BH"; return 1; } # the ? page takes everything below
	counts="$BYEL$w working$R$GRY · $R$BMAG$a asking$R"
	((a)) && counts="$BYEL$w working$R$GRY · $R$B$BMAG$BLINK$a asking$R"
	if ((WF == 0)); then sect "▸ PANES" 6 "${WB[0]}" "${WK[0]}"; else sect PANES 4 "${WB[0]}" "${WK[0]}"; fi
	ROWL=${WB[0]} ROWR=${WB[0]}
	draw_panes
	# CPU across every pane, as a running graph.
	for i in "${!P_CPU[@]}"; do [[ -z ${P_HOST[i]} ]] && total=$((total + P_CPU[i])); done
	CPU_HIST+=("$total")
	((${#CPU_HIST[@]} > 200)) && CPU_HIST=(${CPU_HIST[@]+"${CPU_HIST[@]: -200}"})
	vlen "$counts"
	spark $((IW - 8 - VLEN))
	row "$GRY cpu $R$SPARK  $counts"
	ROWL=$FRAME ROWR=$FRAME
}

draw() {
	local cols lines n i LW RW avail peek_h=0 l r BH=3 PH sst=""
	# A box left over the panel goes, all of it drawn again. Drawn by a key's own steps, the
	# boxes it opened before are done with (box_out).
	((BOX_UP)) && PREV=() BOX_UP=0
	((BOX_ON)) && BOX_DONE=1 BOX_PLAY=() BOX_AT=-1
	[[ -n $TCOLS ]] || TCOLS=$(tput cols 2>/dev/null || echo 100) TLINES=$(tput lines 2>/dev/null || echo 40)
	# A --once is drawn at COLUMNS x LINES, its notice box too (notice_box reads TCOLS, TLINES).
	((ONCE)) && TCOLS=${COLUMNS:-$TCOLS} TLINES=${LINES:-$TLINES}
	cols=$TCOLS lines=$TLINES
	W=$((cols < 80 ? 80 : cols)) IW=$((W - 4))
	OUT=() PEEK_ROW=0
	n=${#P_ID[@]}
	# PANES takes about half of what the banner, bars and messages leave, so the peek keeps
	# its room; it scrolls past that.
	panes_rows
	PH=${#NAV[@]}
	i=$(((lines - 16) / 2))
	((i < 3)) && i=3
	((PH > i)) && PH=$i
	((PH)) || PH=1 # "no tmux panes found"
	# The selected pane's state; none while a heading is selected (no peek, no question).
	[[ -n $HSEL ]] || sst=${P_STATE[SEL]:-}
	# Another pane selected: its peek starts at the bottom of its screen.
	[[ "$SEL_ID|$HSEL" == "$PB_FOR" ]] || PB=0 PB_FOR="$SEL_ID|$HSEL"
	# A question needs every row it can get: the messages step aside until it's answered.
	local msgs=1 ask=0
	[[ $sst == asking ]] && msgs=0 ask=1
	# The styles for PANES's title, drawn first: whether J goes to PANES next turns on the
	# windows after the focused one, MESSAGES and LINKS · SAVES, known already.
	WON[2]=$msgs WON[3]=$msgs
	wstyle $ask
	if ((ANSWERING && ${#ATOP[@]})); then
		# Answering: nothing above the question can change (no panes are gathered meanwhile),
		# so those rows are kept from the first frame, and only the question and the bar drawn.
		OUT=(${ATOP[@]+"${ATOP[@]}"}) BH=$ATOP_BH
	else
		draw_top || return
		((ANSWERING)) && ATOP=(${OUT[@]+"${OUT[@]}"}) ATOP_BH=$BH
	fi

	# Nor are the messages looked at meanwhile. Moving the selection can't change them, so
	# they're kept.
	local bottom=-1 bcap
	if ((ask)); then
		MSG_OLD=1
	else
		# With a snapshot, what they were when it was saved (snap_look), G's key with them.
		if ((!nav || MSG_OLD)); then
			if [[ -n $SNAP ]]; then INTRO_ON=$MSG_INTRO; else messages; links_saves; fi
			MSG_OLD=0
		fi
		# As tall as they are without the older messages kept above, and a quarter of the height
		# at most (4 rows at least): MESSAGES and LINKS · SAVES scroll past that.
		bottom=$((${#MSG[@]} - MOLD))
		((${#SIDE[@]} > bottom)) && bottom=${#SIDE[@]}
		bcap=$((lines / 4))
		((bcap < 4)) && bcap=4
		((bottom > bcap)) && bottom=$bcap
	fi
	# Fixed rows: frame 2, banner, section bars 3, column header 1, totals 1, keys 1. The peek
	# takes all the rest. Hidden (P), only its title stays, offering P to show it, and the
	# scene fills the space below, so the panel fills its pane. With nothing to peek at (a
	# heading, the panel's own pane) neither shows. A question shows even with the peek
	# hidden: it's waiting on you.
	avail=$((lines - BH - 8 - PH - bottom))
	# No peek at the panel's own pane: it would only show itself. Nor at a heading.
	# P shows it for the pane selected then (PEEK_SEL), only: another pane selected, or a
	# heading, hides it again, so a screen is read only while you're looking at it.
	# REVIVE_PANEL_PEEK=1: shown from the start, for whichever pane is selected.
	if ((PEEK && !PEEK_ALL)); then
		[[ -z $PEEK_SEL ]] && PEEK_SEL=${P_ID[SEL]:-}
		[[ -z $HSEL && ${P_ID[SEL]:-} == "$PEEK_SEL" ]] || PEEK=0 PEEK_SEL=""
	fi
	local show=0 bar=0
	if ((n && avail >= 4)) && [[ -n $sst && $sst != self ]]; then
		if ((PEEK)) || [[ $sst == asking ]]; then show=1; else bar=1; fi
	fi
	# The windows drawn, for J and K; one that's gone hands the focus back to PANES, drawn again.
	WON=(1 "$show" "$msgs" "$msgs")
	((ANSWERING || WON[FOCUS])) || { FOCUS=0; draw; return; }
	wstyle $ask
	if ((show)); then
		# All the room, title and all.
		peek_h=$avail avail=0
		PEEK_ROW=$((${#OUT[@]} + 1))
		ROWL=${WB[1]} ROWR=${WB[1]}
		draw_peek $((peek_h - 1))
		ROWL=$FRAME ROWR=$FRAME
	elif ((bar)); then
		kc P "eek"
		sectk "PEEK · ${P_NAME[SEL]:-${P_LOC[SEL]:-}}" "$KC" 4
		avail=$((avail - 1))
		# Under its title, centered: a tip, the next one every TIP_SECS.
		if ((avail >= 1)); then
			tip_line
			row "$TIPL"
			avail=$((avail - 1))
		fi
	fi
	if ((avail >= 3)); then
		sect "ART · ${TITLES[SCENE]}"
		art "$IW" $((avail - 1))
		for l in ${ART[@]+"${ART[@]}"}; do row "$l" "$IW"; done
		avail=0
	fi
	for ((; avail > 0; avail--)); do row ""; done

	WH=("$PH" $((peek_h - 1)) "$bottom" "$bottom")
	LW=$(((IW - 3) * 3 / 5)) RW=$((IW - 3 - LW))
	if ((msgs)); then
		# The │ between them, and the ╤ over it, are the focused one's edge when either is.
		local mt="MESSAGES" st="LINKS · SAVES" mc=4 sc=4 mid=$FRAME
		((WF == 2)) && mt="▸ $mt" mc=6 mid=${WB[2]}
		((WF == 3)) && st="▸ $st" sc=6 mid=${WB[3]}
		sect2 "$((LW + 1))" "$mid" "$mt" $mc "${WB[2]}" "${WK[2]}" "$st" $sc "${WB[3]}" "${WK[3]}"
		# MESSAGES shows its newest unless scrolled by hand, but never past the first access
		# waiting on you. Rows waiting on you (access, or a message not delivered) out of view
		# light that end's arrow.
		local mn=${#MSG[@]} up=0 dn=0 lw=$LW rw=$RW
		local -a msb=() ssb=()
		((MMAN)) || { MO=$((mn - bottom)); ((MWAIT >= 0 && MWAIT < MO)) && MO=$MWAIT; }
		((MO > mn - bottom)) && MO=$((mn - bottom))
		((MO < 0)) && MO=0
		((SO > ${#SIDE[@]} - bottom)) && SO=$((${#SIDE[@]} - bottom))
		((SO < 0)) && SO=0
		for ((i = 0; i < mn; i++)); do
			[[ ${MSG[i]} == *"waiting for [G]rant access"* || ${MSG[i]} == *"✗"* ]] || continue
			((i < MO)) && up=1
			((i >= MO + bottom)) && dn=1
		done
		sbar "$bottom" "$mn" "$MO" "$up" "$dn" "${WB[2]}"
		msb=(${SB[@]+"${SB[@]}"})
		sbar "$bottom" "${#SIDE[@]}" "$SO" 0 0 "${WB[3]}"
		ssb=(${SB[@]+"${SB[@]}"})
		ROWL=${WB[2]} ROWR=${WB[3]}
		((${#msb[@]})) && lw=$((LW - 1))
		((${#ssb[@]})) && rw=$((RW - 1))
		for ((i = 0; i < bottom; i++)); do
			l=${MSG[MO + i]:-} r=${SIDE[SO + i]:-}
			vlen "$l"
			((VLEN > lw)) && { trim_colored "$l" "$lw"; l=$TRIM; }
			vlen "$l"
			rep ' ' $((lw - VLEN))
			l+=$REP
			((${#msb[@]})) && l+=" ${msb[i]}"
			vlen "$r"
			((VLEN > rw)) && { trim_colored "$r" "$rw"; r=$TRIM; }
			RBAR=${ssb[i]:-}
			if ((${#msb[@]})); then row "$l$mid│$R $r"; else row "$l $mid│$R $r"; fi
		done
		RBAR="" ROWL=$FRAME ROWR=$FRAME
	fi

	# Command bar.
	local k=""
	((!ANSWERING)) && [[ $sst == asking ]] && k="$B$BMAG[Enter]$R$B$BWHT answer$R  "
	# Keys that can't act on the selected pane are faded: on a linked computer's pane, nothing
	# to rename unless its rows say which pane it is, and never O: opening it would move
	# focus somewhere you may be busy (another pane, or tmux over there). On a heading, none
	# of the pane's own keys.
	local off=" " rh=${P_HOST[SEL]:-}
	if [[ -n $HSEL ]]; then
		off+="O M N "
	elif [[ -n $rh ]]; then
		[[ -n ${P_RID[SEL]:-} ]] || off+="N "
		[[ -n ${P_NAME[SEL]:-} ]] || off+="M "
		off+="O "
	fi
	local cs=("O:pen" "M:essage" "N:ame" "B:ridge" "U:pdate")
	# f on a linked computer's pane or heading: fold that computer to its heading, or open it.
	# (F, every one at once, is the help page's.)
	local fh=${HSEL:-${P_HOST[SEL]:-}}
	if [[ -n $fh ]]; then
		if [[ -n ${FOLD[$fh]:-} ]]; then cs+=("F: unfold"); else cs+=("F:old"); fi
	fi
	((${INTRO_ON:-0})) && cs+=("G:rant access")
	cs+=("A:rt" "S:ave" "D:etach" "Q:uit" "?: help")
	for c in ${cs[@]+"${cs[@]}"}; do
		if [[ $off == *" ${c%%:*} "* ]]; then
			k+="$GRY[${c%%:*}]${c#*:}$R  "
		else
			k+="$BBLU[$B$BYEL${c%%:*}$R$BBLU]$R$BWHT${c#*:}$R  "
		fi
	done
	vlen "$k"
	# How to move: in PANES the arrows select, elsewhere they scroll. J is on the title of the
	# window it goes to.
	if ((FOCUS)); then
		if ((VLEN + 19 <= IW)); then k+="$GRY↑↓ PgUp PgDn scroll$R"
		elif ((VLEN + 9 <= IW)); then k+="$GRY↑↓ scroll$R"; fi
	elif ((VLEN + 15 <= IW)); then k+="$GRY↑↓ 0-9 select$R"; fi
	if [[ -n $FLASH ]] && ((${SNAP_SECS:-$SECONDS} - FLASH_T < 5)); then k="$BGBLU$B$BWHT $FLASH $R  $k"; fi
	# While answering keys go to the agent, so the bar says that and how to stop.
	if ((ANSWERING)); then
		k="$e[45m$B$BWHT ANSWERING ${P_NAME[SEL]:-${P_LOC[SEL]:-}} $R  $BMAG keys go to its question ·$R "
		k+="$B${BYEL}Esc$R$BMAG or $B${BYEL}Ctrl-]$R$BMAG leaves$R"
		# A key the panel kept from the question (a letter before [E]dit) says why.
		[[ -n $FLASH ]] && ((${SNAP_SECS:-$SECONDS} - FLASH_T < 5)) && k="$BGBLU$B$BWHT $FLASH $R  $k"
	fi
	rep ═ $((W - 2))
	line "$FRAME╠$REP╣$R"
	row "$k"
	local sig="$BLU▓▒░$R$GRY tmux-revive bbs · est. 2026 $R$BLU░▒▓$R"
	vlen "$sig"
	rep ═ $((W - 4 - VLEN))
	line "$FRAME╚$REP$R$sig$FRAME══╝$R"

	if ((ONCE)); then
		printf '%s\n' ${OUT[@]+"${OUT[@]}"}
		# A notice's box, as the live panel paints it over these rows, on a line of its own.
		notice_up && { notice_box; printf '%s\n' "$NB"; }
	else
		# Only the lines that changed since the last frame are sent, each placed by row, and the
		# whole update is wrapped in synchronized-output marks (?2026) so the terminal shows it at
		# once. A twinkling star then rewrites one line, not the whole screen. The cursor is left
		# at the top: at the bottom right, past the last cell, a single character written there
		# would scroll the whole panel.
		local buf="" i
		for i in "${!OUT[@]}"; do
			[[ ${OUT[i]} == "${PREV[i]-}" ]] && continue
			buf+="$e[$((i + 1));1H${OUT[i]}$e[K"
		done
		((${#OUT[@]} < ${#PREV[@]})) && buf+="$e[$((${#OUT[@]} + 1));1H$e[J"
		PREV=(${OUT[@]+"${OUT[@]}"})
		# A notice over it all, painted again with every frame: the rows under it may have changed.
		notice_up && { notice_box; buf+=$NB; }
		[[ -n $buf ]] && printf '%s' "$e[?2026h$buf$e[H$e[?2026l"
	fi
}

trim_colored() { # trim_colored TEXT WIDTH -> TRIM: cut to WIDTH visible characters, keeping the colours
	local s=$1 w=$2 out="" n=0
	while [[ -n $s ]] && ((n < w - 1)); do
		if [[ $s =~ ^($e\[[0-9\;]*m) ]]; then
			out+=${BASH_REMATCH[1]} s=${s:${#BASH_REMATCH[1]}}
		else
			out+=${s:0:1} s=${s:1}
			((n++))
		fi
	done
	TRIM=$out…$R
}

# ------------------------------------------------------------------ actions
# flash TEXT: on the key bar for 5 seconds, for what is under way ("linking…") and what
# answering says. What a key did, once done, is a notice (below), in a box until Esc.
flash() { FLASH=$1 FLASH_T=$SECONDS; clean FLASH; } # agent-say's reply can quote anything
# A code shown only in a popup, typed back there: a popup isn't a pane, so no agent can read
# it or type into it with send-keys. The popup's own shell then runs agent-say's FUNCTION
# ARGS... CODE (approve, grant_refresh), which refuses without that code; no command does it.
# code_popup QUESTION VERB FUNCTION ARGS... -> CP_OUT: the last line it said, or nothing (no
# match). Returns 1, CP_OUT empty, when the popup was closed with no code typed (Esc).
code_popup() {
	box_answered code "$1" && { CP_OUT=$BOX_ANS; return "$BOX_RC"; }
	local q=$1 verb=$2 out="$ASTATE/intros/.allow.out" pc
	shift 2
	mkdir -p "$ASTATE/intros"
	# agent-say is read in first for its input box; the code is made after, in the popup only.
	# Typed back, the popup closes at once: its shell goes on with FUNCTION in the background (a
	# fork of it, so the code goes nowhere else), and says which one in OUT.pid.
	pc=$(printf '%q ' bash -c 'export AGENT_SAY_MAILBOX="$3"; o=$4 s=$5; source "$s" || exit 1; c=$(( $(od -An -N4 -tu4 /dev/urandom) % 9000 + 1000 )); input_box ACCESS "Type $c and press Enter to $2" plain "Anything else counts as no · Esc cancels" "$1" || { printf "\\37" >"$o"; exit 1; }; [[ $BOX_REPLY == "$c" ]] || exit 1; export AGENT_SAY_APPROVE_CODE="$c"; shift 5; trap "" HUP; ( exec </dev/null >"$o" 2>&1; "$@" "$c" ) & echo $! >"$o.pid"' _ "$q" "$verb" "$AMAIL" "$out" "$ASAY" "$@")
	rm -f "$out" "$out.pid"
	# Tall enough for the question whole, however long the names in it are (it wraps, never cut).
	tm display-popup -E -w 76 -h $((12 + ${#q} / 60)) "$pc" 2>/dev/null
	# While FUNCTION runs (delivering what waited can take a while), a small box says so, with
	# nothing in it to answer, and goes when it's done. The panel waits for it too, should no
	# popup show.
	if [[ -s $out.pid ]]; then
		pc=$(printf '%q ' bash -c 'read -r p <"$1" 2>/dev/null; [[ $p =~ ^[0-9]+$ ]] || exit 0; trap "" INT; stty -echo -icanon 2>/dev/null; e=$(printf "\033"); b="$e[44m$e[1;97m" R="$e[0m" g=("▒" "▓" "█" "▓" "▒") t="${2^}ing…" l=$(( (22 - ${#2}) / 2 )); printf "%s" "$e[?25l$e[1;1H$b╔═$R$e[34m░▒▓$b ACCESS $R$e[34m▓▒░$b═══════════╗$R$e[2;1H$b║                          ║$R$e[3;1H$b║                          ║$e[3;$((l + 2))H$t$R$e[4;1H$b║                          ║$R$e[5;1H$b╚══════════════════════════╝$R"; i=0 d=1; while kill -0 "$p" 2>/dev/null; do s=""; for ((j = 0; j < 20; j++)); do if ((j >= i && j < i + 5)); then s+="$e[96m${g[j - i]}"; else s+="$e[36m░"; fi; done; printf "%s" "$e[4;5H$e[44m$s$R"; ((i + d < 0 || i + d > 15)) && d=$((-d)); i=$((i + d)); sleep 0.08; done' _ "$out.pid" "$verb")
		tm display-popup -E -B -w 28 -h 5 "$pc" 2>/dev/null
		local p=""
		read -r p <"$out.pid"
		while [[ $p =~ ^[0-9]+$ ]] && kill -0 "$p" 2>/dev/null; do sleep 0.1; done
	fi
	CP_OUT=$(tail -n 1 "$out" 2>/dev/null)
	rm -f "$out" "$out.pid"
	[[ $CP_OUT == "$NOTE" ]] && { CP_OUT=""; box_out 1 ""; return; }
	box_out 0 "$CP_OUT" done
}

# read_host_keys HOST [--new | --fresh] -> KEYS: its key fingerprints, the one ssh would use
# first, and KEY_STATE: where they came from (agent-say's key_state: recorded, trusted (your
# known_hosts), live (read through your open ssh connection), changed, unknown (first seen by
# ssh-keyscan); anything else is taken as unknown).
read_host_keys() {
	local k
	KEYS=() KEY_STATE=unknown
	while IFS= read -r k; do
		if [[ $k =~ ^state:\ (recorded|trusted|live|changed|unknown)$ ]]; then KEY_STATE=${BASH_REMATCH[1]}
		elif [[ $k =~ ^SHA256:[A-Za-z0-9+/=]{1,64}\ \([A-Z0-9-]{1,16}\)$ ]]; then KEYS+=("$k"); fi
	done < <(timeout 20 "$ASAY" _host-keys "$1" ${2:+"$2"} </dev/null 2>/dev/null | head -n 9)
}

# login_window HOST: log in to a host that wants a password, once, for its link. ssh runs in a
# popup over the panel (in a window of its own when no client can show a popup) and asks you
# itself; the panel and agent-say never see what you type. Only a key you press opens it.
# login_window HOST [FINGERPRINT...]: the keys you just confirmed; none, the link's own.
# Returns whether a login is open now.
login_window() {
	[[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return 1
	# Over the panel drawn clean. Esc in it can't be told from a login that failed: either way
	# it's done, and the box before doesn't come back.
	box_answered login "$@" && return "$BOX_RC"
	local h=$1 cmd w i
	shift
	# tmux runs it with the server's environment, not this panel's: say where agent-say keeps
	# its state, which ssh it uses, and where it reads host keys (as for the keys you confirmed).
	cmd=$(printf '%q ' env AGENT_SAY_MAILBOX="$AMAIL" ${AGENT_SAY_SCAN_ID:+AGENT_SAY_SCAN_ID="$AGENT_SAY_SCAN_ID"} ${AGENT_SAY_SSH:+AGENT_SAY_SSH="$AGENT_SAY_SSH"} \
		${AGENT_SAY_KNOWN_HOSTS:+AGENT_SAY_KNOWN_HOSTS="$AGENT_SAY_KNOWN_HOSTS"} \
		${AGENT_SAY_KEYSCAN:+AGENT_SAY_KEYSCAN="$AGENT_SAY_KEYSCAN"} "$ASAY" _login "$h" "$@")
	if [[ -n $(tm list-clients -F x 2>/dev/null) ]]; then
		tm display-popup -E -w 84 -h 14 "$cmd" 2>/dev/null # returns when it closes
	else
		# Until that window closes (ten minutes at most; sshd gives up on a login sooner).
		w=$(tm new-window -P -F '#{window_id}' -n "login $h" "$cmd") || return 1
		for ((i = 0; i < 2000; i++)); do
			tm list-windows -a -F '#{window_id}' 2>/dev/null | grep -qxF -- "$w" || break
			sleep 0.3
		done
	fi
	PREV=()
	"$ASAY" _login "$h" --check
	box_out $? "" done
}

# ------------------------------------------------------------------ one box at a time
# The boxes over the panel (pick, ask, note, edit_box, code_popup, login_window) show one at a
# time. A box that opens from another (B's steps, G's Approve and its code) has the panel under
# it drawn clean first, so the one before is gone. Esc on it brings the one before back as it
# was (its title, its choices, the one highlighted, what was typed), and the key goes on from
# there; finished, the key goes on as it does.
# What each box of the key asked and answered is kept, in order (BOX_LOG: its look, then its
# status and answer, split by BOX_RS). Going back runs the key again (box_flow): the boxes
# before come back answered as they were, unseen (BOX_PLAY), and the one to go back to is shown
# again (BOX_AT), with its answer (BOX_SEL) highlighted or typed in. Only while the key has
# drawn nothing but boxes: once it draws the panel (to say what it's doing, or after doing it:
# a host key read, a link, a login), the boxes before are done with (BOX_DONE), and Esc only
# closes, as it did.
BOX_RS=$'\x1e' BOX_LOG=() BOX_PLAY=() BOX_N=0 BOX_AT=-1 BOX_SEL="" BOX_RE="" BOX_SIG="" BOX_RC=0 BOX_ANS=""
BOX_UP=0 BOX_ON=0 BOX_DONE=0 BOX_BACK=0
# box_flow FUNCTION ARGS...: a key's work (act KEY), run again while a box in it goes back.
box_flow() {
	local f=$FLASH ft=$FLASH_T
	BOX_PLAY=() BOX_AT=-1
	while :; do
		BOX_LOG=() BOX_N=0 BOX_DONE=0 BOX_BACK=0 BOX_ON=1
		"$@"
		((BOX_BACK)) || break
		FLASH=$f FLASH_T=$ft # what the way out of it said, unsaid: it goes on from the box before
	done
	BOX_ON=0 BOX_LOG=() BOX_PLAY=() BOX_AT=-1
	((BOX_UP)) && PREV=() BOX_UP=0
}
# box_answered KIND ARGS...: before a box is drawn. Answered already, run again to go back past
# it: BOX_RC, its status, and BOX_ANS, its answer, for it to return (0). Otherwise (1) it's to
# be drawn, over the panel drawn clean if a box was on it; BOX_RE, what it had when it's the one
# gone back to.
box_answered() {
	local l r
	box_sig "$@"
	BOX_RE=""
	# Going back, and still opening boxes: they go as if escaped, unseen.
	((BOX_BACK)) && { BOX_RC=1 BOX_ANS=""; return 0; }
	if ((BOX_N < ${#BOX_PLAY[@]})); then
		l=${BOX_PLAY[BOX_N]}
		if [[ ${l%%"$BOX_RS"*} == "$BOX_SIG" ]]; then
			BOX_LOG[BOX_N++]=$l
			r=${l#*"$BOX_RS"} BOX_RC=${r%%"$BOX_RS"*} BOX_ANS=${r#*"$BOX_RS"}
			return 0
		fi
		BOX_PLAY=() BOX_AT=-1 # not the box it was: from here on, as they come
	fi
	((BOX_N == BOX_AT)) && BOX_RE=$BOX_SEL BOX_PLAY=() BOX_AT=-1
	((BOX_UP)) && box_clean
	return 1
}
# box_sig KIND ARGS... -> BOX_SIG: the box as box_answered knows it again, the same though a
# clock or a count in it has moved on (pick_box's, after a PTICK: the items it shows now).
box_sig() {
	local s="$*"
	s=${s//[0-9]/}
	BOX_SIG=${s//$BOX_RS/}
}
# box_out STATUS ANSWER [done]: a box closed, finished (0) with ANSWER, or escaped. done: what it
# did is done (a code typed back, a login), so nothing before it comes back. Returns STATUS.
box_out() {
	local j=$((BOX_N - 1)) r
	BOX_LOG[BOX_N++]="$BOX_SIG$BOX_RS$1$BOX_RS$2"
	BOX_UP=1
	[[ -n ${3:-} ]] && BOX_DONE=1
	(($1 == 0)) && return 0
	# Escaped: the box it opened from, if it was finished, comes back.
	if ((BOX_ON && !BOX_DONE && j >= 0)); then
		r=${BOX_LOG[j]#*"$BOX_RS"}
		if [[ ${r%%"$BOX_RS"*} == 0 ]]; then
			BOX_PLAY=(${BOX_LOG[@]+"${BOX_LOG[@]:0:j}"}) BOX_AT=$j BOX_SEL=${r#*"$BOX_RS"} BOX_BACK=1
		fi
	fi
	return "$1"
}
# box_clean: the panel drawn whole, with nothing over it, by the boxes themselves (draw, called
# by a key's own steps instead, ends what boxes went before).
box_clean() {
	local BOX_ON=0
	BOX_UP=0 PREV=()
	draw
}

ask() { # ask PROMPT -> REPLY on the bottom line. Enter accepts; Esc, Ctrl-C or an empty line backs out (returns 1)
	box_answered ask "$1" && { REPLY=$BOX_ANS; return "$BOX_RC"; }
	local rows cols k rest show room ok=1
	rows=$(tput lines 2>/dev/null || echo 40) cols=$(tput cols 2>/dev/null || echo 80)
	REPLY=$BOX_RE
	# Ctrl-C backs out of the prompt rather than closing the panel. Bash runs a trap but then
	# goes back to waiting in read, so read in short slices and check the flag between them.
	local INTR=0
	trap 'INTR=1' INT
	while :; do
		# Show the end of what's typed if it's longer than the line.
		room=$((cols - ${#1} - 26))
		((room < 10)) && room=10
		show=$REPLY
		((${#show} > room)) && show="…${show: -$((room - 1))}"
		printf '%s' "$e[${rows};1H$e[2K  $B$BYEL$1$R $show$GRY▏ Enter sends · Esc cancels$R$e[${rows};$((4 + ${#1} + ${#show}))H$e[?25h"
		k=""
		until IFS= read -rsn1 -t 0.2 k; do
			# Over 128 is the timeout slice; anything else means the input closed.
			(($? <= 128 || INTR)) && { k=CANCEL; break; }
			k=""
		done
		case $k in
		CANCEL) ok=0; break ;;                       # Ctrl-C
		$'\e')
			# A lone Esc backs out; an arrow or other key sequence is just ignored.
			rest=""
			IFS= read -rsn1 -t 0.05 rest || true
			[[ -z $rest ]] && { ok=0; break; }
			IFS= read -rsn4 -t 0.02 _ || true ;;
		"") break ;;                                # Enter
		$'\x7f' | $'\b') REPLY=${REPLY%?} ;;          # Backspace
		$'\x15') REPLY="" ;;                         # Ctrl-U clears the line
		[[:cntrl:]]) ;;
		*) REPLY+=$k ;;
		esac
	done
	trap 'exit 0' INT
	printf '%s' "$e[?25l$e[${rows};1H$e[2K"
	((ok)) && [[ -n $REPLY ]] && { box_out 0 "$REPLY"; return; }
	REPLY=""
	box_out 1 ""
}

# text_clean VAR...: written text (typed or pasted) as the panel keeps it: line breaks as LF
# (CR LF and CR become one), and no control characters but LF and tab; no C1 controls, bidi
# overrides or zero-width characters either (as clean).
text_clean() {
	local _tc_n _tc_s
	for _tc_n; do
		_tc_s=${!_tc_n-} _tc_s=${_tc_s//$'\r\n'/$'\n'} _tc_s=${_tc_s//$'\r'/$'\n'}
		_tc_s=${_tc_s//[$'\x01'-$'\x08\x0b'-$'\x1f\x7f']/} _tc_s=${_tc_s//[$C1]/} _tc_s=${_tc_s//[$ZW]/}
		printf -v "$_tc_n" %s "$_tc_s"
	done
}
# edit_box TITLE HINT [TEXT] -> REPLY: a box over the panel to write in, as much as you like:
# paragraphs, wrapped at its width, with a cursor that Left, Right, Up, Down, Home, End, PgUp
# and PgDn move. Backspace and Delete delete. Enter finishes (returns 0); Alt-Enter or Ctrl-J
# starts a new line; Esc or Ctrl-C closes it (returns 1, REPLY empty). The terminal marks
# pasted text while it's open (bracketed paste), so a paste comes in as text, line breaks and
# all, never as Enter. EB_MAX characters at most, as text_clean leaves them. The panel under it
# is drawn whole again after (PREV is emptied).
EB_MAX=10000
edit_box() {
	box_answered edit "$1" "$2" && { REPLY=$BOX_ANS; return "$BOX_RC"; }
	local title=$1 hint=$2 txt=${3:-} cur k rest seq p c n ok=0 otty dirty=1 vtop=0 more fd cpid
	local w h th tw top left
	local -a VS=() VN=() PS=() PE=() PC=()
	[[ -n $BOX_RE ]] && txt=$BOX_RE
	text_clean txt
	txt=${txt:0:EB_MAX} cur=${#txt}
	# Enter (CR) told apart from Ctrl-J (LF), and Ctrl-C a key: the terminal turns neither into
	# anything else. Bash's read puts CR-to-LF back on for a terminal, so the keys are read
	# through cat, from a pipe.
	otty=$(stty -g 2>/dev/null)
	stty -icrnl -isig 2>/dev/null
	exec {fd}< <(exec cat)
	cpid=$!
	printf '%s' "$e[?2004h"
	while :; do
		eb_draw
		more=0
		while :; do
			k=""
			if ((more)); then IFS= read -rn1 -d '' -u "$fd" k || break
			else
				until IFS= read -rn1 -d '' -t 0.2 -u "$fd" k; do
					(($? <= 128)) && { k=$'\x03'; break; } # the input closed
					k=""
					[[ -z $TCOLS ]] && eb_draw # the terminal was resized
				done
			fi
			case $k in
			$'\x03') break 2 ;;    # Ctrl-C
			$'\r') ok=1; break 2 ;; # Enter
			$'\n') eb_ins $'\n' ;;  # Ctrl-J
			$'\t') eb_ins $'\t' ;;
			$'\x7f' | $'\b') ((cur > 0)) && { txt=${txt:0:cur-1}${txt:cur} cur=$((cur - 1)) dirty=1; } ;;
			$'\e')
				rest="" seq=""
				IFS= read -rn1 -d '' -t 0.05 -u "$fd" rest
				case $rest in
				"") break 2 ;; # a lone Esc closes it
				$'\r' | $'\n') eb_ins $'\n' ;; # Alt-Enter
				'[') while IFS= read -rn1 -d '' -t 0.05 -u "$fd" rest; do seq+=$rest; [[ $rest == [@-~] || ${#seq} -gt 8 ]] && break; done ;;
				O) IFS= read -rn1 -d '' -t 0.05 -u "$fd" seq ;;
				esac
				case $seq in
				200~)
					# A paste, to its end mark: text, whatever it holds.
					p="" n=0
					while IFS= read -rn1 -d '' -t 1 -u "$fd" c; do
						p+=$c
						[[ $c == '~' && ${p: -6} == $'\e[201~' ]] && break
						((++n > 4 * EB_MAX)) && p="" n=0 # far too much: kept only from here on
					done
					p=${p%$'\e[201~'}
					text_clean p
					eb_ins "$p" ;;
				C) ((cur < ${#txt})) && ((cur++)) ;;
				D) ((cur > 0)) && ((cur--)) ;;
				3~) ((cur < ${#txt})) && { txt=${txt:0:cur}${txt:cur+1} dirty=1; } ;;
				A | B | 5~ | 6~ | H | 1~ | 7~ | F | 4~ | 8~) eb_move "$seq" ;;
				esac ;;
			[[:cntrl:]]) ;;
			*) eb_ins "$k" ;;
			esac
			# Keys already waiting (typing fast, a paste the terminal didn't mark) before drawing.
			read -t 0 -u "$fd" || break
			more=1
		done
	done
	printf '%s' "$e[?2004l$e[?25l"
	kill "$cpid" 2>/dev/null
	exec {fd}<&-
	[[ -n $otty ]] && stty "$otty" 2>/dev/null
	PREV=()
	REPLY=""
	((ok)) || { box_out 1 ""; return; }
	REPLY=$txt
	box_out 0 "$REPLY"
}
eb_ins() { # eb_ins TEXT: at the cursor, as much as EB_MAX leaves room for
	local s=$1 room=$((EB_MAX - ${#txt}))
	((room > 0)) || return 0
	s=${s:0:room}
	txt=${txt:0:cur}$s${txt:cur} cur=$((cur + ${#s})) dirty=1
}
eb_wrap() { # -> VS, VN: where each line on screen starts in txt, and its length, wrapped at tw
	local l s=0 len cut q
	local -a LN=()
	VS=() VN=()
	mapfile -t LN <<<"$txt"
	for l in ${LN[@]+"${LN[@]}"}; do
		len=${#l}
		# At the last space that fits (it stays at the line's end), or where it must.
		while ((len > tw)); do
			q=${l:0:tw}
			q=${q% *}
			if ((${#q} < tw)) && ((${#q} > 0)); then cut=$((${#q} + 1)); else cut=$tw; fi
			VS+=("$s") VN+=("$cut")
			s=$((s + cut)) l=${l:cut} len=$((len - cut))
		done
		VS+=("$s") VN+=("$len")
		s=$((s + len + 1))
	done
	dirty=0
}
eb_line() { # -> EL: the line on screen the cursor is on; EM: the last column it may have there
	local j
	((dirty)) && eb_wrap
	for ((j = ${#VS[@]} - 1; j > 0; j--)); do ((VS[j] <= cur)) && break; done
	EL=$j
	eb_max "$j"
}
eb_max() { # eb_max LINE -> EM: a wrapped line's last column is its last character; a line's end, past it
	EM=${VN[$1]}
	(($1 + 1 < ${#VS[@]} && VS[$1 + 1] == VS[$1] + VN[$1])) && EM=$((EM - 1))
}
eb_move() { # eb_move KEY: Up, Down, PgUp, PgDn (as their sequences), Home, End
	local t col
	eb_line
	col=$((cur - VS[EL])) t=$EL
	case $1 in
	A) t=$((EL - 1)) ;; B) t=$((EL + 1)) ;; 5~) t=$((EL - th)) ;; 6~) t=$((EL + th)) ;;
	H | 1~ | 7~) cur=${VS[EL]}; return ;;
	F | 4~ | 8~) cur=$((VS[EL] + EM)); return ;;
	esac
	((t < 0)) && { cur=0; return; }
	((t >= ${#VS[@]})) && { cur=${#txt}; return; }
	eb_max "$t"
	((col > EM)) && col=$EM
	cur=$((VS[t] + col))
}
# The box's frame: its border in a bright colour of the terminal's own, and its title on a
# fixed band, as QBAND is (a palette background hid the text on some). EBC, set for one call
# (EBC=m edit_box ...): m, magenta for answering a question; otherwise blue-cyan, as a message.
# The text inside is on the terminal's own background, as the panel's is.
# Words it colours as they're written (display only; REPLY is the text as typed): a /skill
# (bold orange, a fixed colour: a theme's yellow can be its text colour), an @name or @path (cyan),
# `code` (green), a URL (magenta, underlined).
EB_SLASH="$B$e[38;5;208m" EB_AT=$BCYN EB_CODE=$BGRN EB_URL="$e[4m$BMAG"
EB_RE="[[:space:](](/[[:alnum:]_:-]+)|[[:space:](](@[^[:space:]\`]+)|(\`[^\`"$'\n'"]*\`)|(https?://[^[:space:]\`]+)"
eb_paint() { # -> PS, PE, PC: the words to colour on the rows on show, where each starts and ends in txt, and its colour
	local n=${#VS[@]} a b j last ls le p q end c0 seg rest m x t tok st col
	PS=() PE=() PC=()
	((n)) || return 0
	last=$((vtop + th - 1))
	((last >= n)) && last=$((n - 1))
	a=${VS[vtop]} b=$((VS[last] + VN[last]))
	# Only the text near the rows on show is looked at: back to the start of the line the first
	# is part of, on to the end of the last's (a line wraps onto many rows).
	for ((j = vtop; j > 0 && VS[j] == VS[j - 1] + VN[j - 1]; j--)); do :; done
	ls=${VS[j]}
	for ((j = last; j + 1 < n && VS[j + 1] == VS[j] + VN[j]; j++)); do :; done
	le=$((VS[j] + VN[j]))
	p=$a c0=" "
	if ((a > ls)); then
		# Inside `code` that started on a row above: an odd number of backticks before it.
		t=${txt:ls:a-ls} x=${t//\`/} c0=x
		if (((${#t} - ${#x}) % 2)); then
			t=${txt:a:le-a} x=${t%%\`*}
			((${#x} < ${#t})) && PS+=("$a") PE+=($((a + ${#x} + 1))) PC+=("$EB_CODE") p=$((a + ${#x} + 1))
		fi
		if ((p == a)); then
			# Otherwise from the start of the word the first row starts in (a URL runs on).
			j=$((a - ls))
			((j > 1000)) && j=1000
			t=${txt:a-j:j} x=${t##*[[:space:]\`]}
			p=$((a - ${#x}))
			[[ $p == "$ls" || ${txt:p-1:1} == [[:space:]\(] ]] && c0=" "
		fi
	fi
	end=$((b + 2000))
	((end > le)) && end=$le
	seg=${txt:p:end-p} q=0
	while ((p + q < b)); do
		# rest[0] stands for the character before seg[q]: a space if a word may start after it.
		# Looked for in the next 256 characters, as matching costs by the length; in all the
		# rest when that might cut a word, or `code`, short.
		rest=$c0${seg:q:256} m="" x=""
		[[ $rest =~ $EB_RE ]] && m=${BASH_REMATCH[0]} x=${rest%%"$m"*}
		if ((${#rest} > 256)) && [[ -z $m || $x == *\`* || $((${#x} + ${#m})) -ge ${#rest} ]]; then
			rest=$c0${seg:q}
			[[ $rest =~ $EB_RE ]] || break
			m=${BASH_REMATCH[0]} x=${rest%%"$m"*}
		fi
		[[ -n $m ]] || break
		st=$((p + q + ${#x} - 1))
		q=$((q + ${#x} - 1 + ${#m})) c0=x
		if [[ -n ${BASH_REMATCH[1]} ]]; then
			# A /skill ends the word: not /usr/bin, nor /notes.txt.
			tok=${BASH_REMATCH[1]} st=$((st + 1)) t=${seg:q:2}
			[[ -z $t || $t == [[:space:],\;!?\)\"\']* || $t == . || $t == .[[:space:]] ]] || continue
			while [[ $tok == *: ]]; do tok=${tok%:}; done
			col=$EB_SLASH
		elif [[ -n ${BASH_REMATCH[3]} ]]; then tok=$m col=$EB_CODE
		else
			if [[ -n ${BASH_REMATCH[2]} ]]; then tok=${BASH_REMATCH[2]} st=$((st + 1)) col=$EB_AT; else tok=$m col=$EB_URL; fi
			while [[ $tok == *[.,\;:!?\)\"\'] ]]; do tok=${tok%?}; done
		fi
		((${#tok} > 1)) || continue
		PS+=("$st") PE+=($((st + ${#tok}))) PC+=("$col")
	done
}
eb_draw() { # the box, centred over the panel, as pick draws its own; the cursor where it writes
	local i j k r s t buf edge row col rs len pos from to fc=$BCYN band=25 room
	[[ ${EBC:-} == m ]] && fc=$BMAG band=90
	local tb="$e[48;5;${band}m" tf="$e[38;5;${band}m"
	[[ -n $TCOLS ]] || { TCOLS=$(tput cols 2>/dev/null || echo 100) TLINES=$(tput lines 2>/dev/null || echo 40); box_clean; dirty=1; }
	w=$((TCOLS - 8)) h=$((TLINES - 6))
	((w > 100)) && w=100
	((w < 30)) && w=$((TCOLS - 2))
	((h > 24)) && h=24
	((h < 7)) && h=$((TLINES - 1))
	th=$((h - 4)) tw=$((w - 4))
	((th < 1)) && th=1
	top=$(((TLINES - h) / 2)) left=$(((TCOLS - w) / 2))
	# With the peek showing (a question, or the screen you're writing to), the box keeps above
	# it, over PANES, so all of the peek can still be read: 7 rows at least, its shadow too.
	if ((${PEEK_ROW:-0} > 1)); then
		room=$((PEEK_ROW - 2))
		((h > room)) && h=$room
		((h < 7)) && h=7
		th=$((h - 4))
		top=$(((PEEK_ROW - 1 - h - 1) / 2 + 1))
	fi
	((top < 1)) && top=1
	((left < 1)) && left=1
	eb_line
	((EL < vtop)) && vtop=$EL
	((EL >= vtop + th)) && vtop=$((EL - th + 1))
	eb_paint
	# The title on its band, faded in and out with shade blocks, as a section's is.
	fld "$title" $((w - 14))
	s=${FLD%"${FLD##*[! ]}"}
	rep ═ $((w - ${#s} - 11))
	buf="$e[$top;${left}H$fc╔═$R$tf░▒▓$tb$B$BWHT $s $R$tf▓▒░$R$fc$REP╗$R"
	k=0
	for ((r = 0; r < th; r++)); do
		j=$((vtop + r)) s="" len=0
		if ((j < ${#VS[@]})); then
			rs=${VS[j]} len=${VN[j]}
			t=${txt:rs:len}
			t=${t//$'\t'/ }
			# The coloured words on this row, or the part of one that's on it.
			while ((k < ${#PS[@]} && PE[k] <= rs)); do ((k++)); done
			pos=0
			for ((i = k; i < ${#PS[@]} && PS[i] < rs + len; i++)); do
				from=$((PS[i] - rs)) to=$((PE[i] - rs))
				((from < 0)) && from=0
				((to > len)) && to=$len
				s+=${t:pos:from-pos}${PC[i]}${t:from:to-from}$R
				pos=$to
			done
			s+=${t:pos}
		fi
		printf -v t '%*s' $((tw - len)) ''
		edge="$fc║"
		((r == 0 && vtop > 0)) && edge="$BYEL▲"
		((r == th - 1 && vtop + th < ${#VS[@]})) && edge="$BYEL▼"
		buf+="$e[$((top + 1 + r));${left}H$fc║$R $s$t $edge$R$GRY▓$R"
	done
	rep ─ $((w - 2))
	buf+="$e[$((top + 1 + th));${left}H$fc╟$tf$REP$fc╢$R$GRY▓$R"
	fld "$hint" $((w - 4))
	buf+="$e[$((top + 2 + th));${left}H$fc║$R $BCYN$FLD$R $fc║$R$GRY▓$R"
	rep ═ $((w - 2))
	buf+="$e[$((top + 3 + th));${left}H$fc╚$REP╝$R$GRY▓$R"
	# A shadow that darkens from the left, under the box and down its right side.
	rep ▓ $((w - 2))
	buf+="$e[$((top + 4 + th));$((left + 1))H$GRY░▒$REP$R"
	row=$((top + 1 + EL - vtop)) col=$((left + 2 + cur - VS[EL]))
	printf '%s' "$e[?2026h$buf$e[$row;${col}H$e[?25h$e[?2026l"
}

# pick TITLE ITEM...: a BBS-style popup over the panel, a blue double-line box with a shaded
# shadow, listing ITEMs. ↑↓ (j k) or 1-9 choose, Enter picks (-> PICKED, the index), Esc or q closes
# it (returns 1). Ctrl-C closes it too, read in slices as in ask. An ITEM starting with $NOTE
# is a line to read (a heading, some words), not a choice: unnumbered, and never picked.
# Set for one call (PKEYS=u pick ...): PKEYS, letters that also pick the highlighted item
# (-> PKEY, the letter; Enter leaves it empty), on the items PKROWS lists (" 0 3 ");
# PHINT, the hint line instead of the usual one; PSEL, the item highlighted first; PHI items from
# PHS (0 when unset) drawn in green (G's: the selected session's; B's: the server); PTICK, a function run every
# 0.2 s that returns 0 when PITEMS holds the items anew (no wider). It sees sel, the item
# highlighted, and may set PTSEL, the item to highlight among the new ones, PHI and PHS; otherwise the highlight stays
# at its place among the choices, or on the last one. Fewer lines, the panel is drawn again under
# the box; none left to choose, the box closes (returns 1).
NOTE=$'\x1f' # clean takes control characters out of anything shown, so none can start with it
pick() {
	box_answered pick "$@" && { read -r PICKED PKEY <<<"$BOX_ANS"; return "$BOX_RC"; }
	local re=${BOX_RE%% *} # the item picked, gone back to
	PSEL=${re:-${PSEL:-}} pick_box "$@"
	box_out $? "${PICKED:-} $PKEY"
}
pick_box() {
	local title=$1 rows cols w h top left i k rest sel=-1 line hint=${PHINT:-"↑↓ choose · Enter picks · Esc closes"} INTR=0
	shift
	local -a items=("$@") ch=() num=()
	PKEY=""
	for i in "${!items[@]}"; do
		[[ ${items[i]} == "$NOTE"* ]] && continue
		num[i]=${#ch[@]} ch+=("$i")
		((sel < 0)) && sel=$i
	done
	((${#ch[@]})) || return 1
	[[ -n ${PSEL:-} && -n ${num[PSEL]:-} ]] && sel=$PSEL
	rows=$(tput lines 2>/dev/null || echo 40) cols=$(tput cols 2>/dev/null || echo 80)
	w=$((${#hint} + 6))
	for i in ${items[@]+"${items[@]}"}; do ((${#i} + 10 > w)) && w=$((${#i} + 10)); done
	((${#title} + 12 > w)) && w=$((${#title} + 12))
	((w > cols - 4)) && w=$((cols - 4))
	h=$((${#items[@]} + 5))
	top=$(((rows - h) / 2)) left=$(((cols - w) / 2))
	((top < 1)) && top=1
	((left < 1)) && left=1
	local bg="$e[44m" hi="$e[46m$e[30m"
	trap 'INTR=1' INT
	while :; do
		# Frame, title tab and shadow.
		rep ═ $((w - ${#title} - 11))
		line="$BGBLU$BWHT╔═$R$BLU░▒▓$BGBLU$B$BWHT $title $R$BLU▓▒░$BGBLU$BWHT$REP╗$R"
		printf '%s' "$e[$top;${left}H$line"
		rep ' ' $((w - 2))
		local blank=$REP
		printf '%s' "$e[$((top + 1));${left}H$bg$BWHT║$blank║$R$GRY░$R"
		local phi=${PHI:-0} phs=${PHS:-0} hc tc te
		[[ $phi =~ ^[0-9]{1,4}$ ]] || phi=0
		[[ $phs =~ ^[0-9]{1,4}$ ]] || phs=0
		for ((i = 0; i < ${#items[@]}; i++)); do
			local key="  "
			hc=$BCYN tc=$BWHT te=""
			((i >= phs && i < phs + phi)) && hc=$BGRN tc=$BGRN te=$BWHT
			if [[ ${items[i]} == "$NOTE"* ]]; then
				fld "${items[i]#"$NOTE"}" $((w - 6))
				printf '%s' "$e[$((top + 2 + i));${left}H$bg$BWHT║  $hc$FLD$BWHT  ║$R$GRY░$R"
				continue
			fi
			((num[i] < 9)) && key="$((num[i] + 1)) "
			if ((i == sel)); then
				fld " $key ${items[i]}" $((w - 5))
				printf '%s' "$e[$((top + 2 + i));${left}H$bg$BWHT║ $hi$B▶$FLD$R$bg$BWHT ║$R$GRY░$R"
			else
				fld "$key" 3
				local kf=$FLD
				fld "${items[i]}" $((w - 9))
				printf '%s' "$e[$((top + 2 + i));${left}H$bg$BWHT║  $BYEL$kf$tc$FLD$te  ║$R$GRY░$R"
			fi
		done
		if [[ -n ${PBAR:-} && ${!PBAR:-} =~ ^([0-9]+)\ ([1-9][0-9]*)$ ]]; then
			# PBAR: the name of a variable holding "DONE TOTAL", drawn as a bar in the blank row.
			local pd=${BASH_REMATCH[1]} pt=${BASH_REMATCH[2]} pl pw pf
			pl=" $pd/$pt"
			pw=$((w - 6 - ${#pl})) pf=$((pw * pd / pt))
			rep █ "$pf"; local pon=$REP
			rep ░ $((pw - pf))
			printf '%s' "$e[$((top + 2 + ${#items[@]}));${left}H$bg$BWHT║  $BCYN$pon$CYN$REP$BWHT$pl  ║$R$GRY░$R"
		else
			printf '%s' "$e[$((top + 2 + ${#items[@]}));${left}H$bg$BWHT║$blank║$R$GRY░$R"
		fi
		fld "$hint" $((w - 4))
		printf '%s' "$e[$((top + 3 + ${#items[@]}));${left}H$bg$BWHT║ $BCYN$FLD$BWHT ║$R$GRY░$R"
		rep ═ $((w - 2))
		printf '%s' "$e[$((top + 4 + ${#items[@]}));${left}H$bg$BWHT╚$REP╝$R$GRY░$R"
		rep ░ "$w"
		printf '%s' "$e[$((top + 5 + ${#items[@]}));$((left + 1))H$GRY$REP$R"
		k=""
		until IFS= read -rsn1 -t 0.2 k; do
			(($? <= 128 || INTR)) && { k=CLOSE; break; }
			k="" PTSEL=""
			[[ -n ${PTICK:-} ]] && "$PTICK" && { k=TICK; break; }
		done
		case $k in
		TICK)
			local tw=${#items[@]} tn=${num[sel]}
			items=(${PITEMS[@]+"${PITEMS[@]}"}) num=() ch=()
			for i in "${!items[@]}"; do
				[[ ${items[i]} == "$NOTE"* ]] && continue
				num[i]=${#ch[@]} ch+=("$i")
			done
			((${#ch[@]})) || { trap 'exit 0' INT; return 1; }
			((tn < ${#ch[@]})) || tn=$((${#ch[@]} - 1))
			sel=${ch[tn]}
			[[ $PTSEL =~ ^[0-9]+$ && -n ${num[PTSEL]:-} ]] && sel=$PTSEL
			box_sig pick "$title" ${items[@]+"${items[@]}"}
			((${#items[@]} == tw)) || box_clean ;;
		CLOSE | q | Q) trap 'exit 0' INT; return 1 ;;
		$'\e')
			rest=""
			IFS= read -rsn2 -t 0.05 rest || true
			case $rest in
			'') trap 'exit 0' INT; return 1 ;; # a lone Esc closes the window
			'[A') ((num[sel] > 0)) && sel=${ch[num[sel] - 1]} ;;
			'[B') ((num[sel] < ${#ch[@]} - 1)) && sel=${ch[num[sel] + 1]} ;;
			esac ;;
		k) ((num[sel] > 0)) && sel=${ch[num[sel] - 1]} ;;
		j) ((num[sel] < ${#ch[@]} - 1)) && sel=${ch[num[sel] + 1]} ;;
		[1-9]) ((k - 1 < ${#ch[@]})) && sel=${ch[k - 1]} && { PICKED=$sel; trap 'exit 0' INT; return 0; } ;;
		"") PICKED=$sel; trap 'exit 0' INT; return 0 ;; # Enter
		*)
			[[ ${#k} == 1 && -n ${PKEYS:-} && $PKEYS == *"${k,,}"* ]] || continue
			[[ ${PKROWS:-} == *" $sel "* ]] || continue
			PICKED=$sel PKEY=${k,,}
			trap 'exit 0' INT; return 0 ;;
		esac
	done
}

# ------------------------------------------------------------------ answering a question
# The checks on what a question is sent (key_ok, paste_ok) are at the top, with the requests
# from other computers they guard.
lit_tokens() { # lit_tokens TEXT -> TOKS+=: typed text as lit: tokens, 32 characters each
	local t=$1 x
	while [[ -n $t ]]; do
		x=$(printf '%s' "${t:0:32}" | od -An -v -tx1 | tr -d ' \n')
		TOKS+=("lit:$x") t=${t:32}
	done
}
# A question on a linked computer whose tmux-revive is KPEEK_SINCE or newer is answered over one
# ssh connection, opened at the first look and held for the whole answer: panel.sh serve there
# takes the keys, written answers and looks a line at a time, and answers each with the screen
# (chan_open). Every key then costs the time there and back, and nothing more: no ssh, agent-say
# or panel starting up for it. An older one is asked once a key, the old way (send_answer).
# ACH (the artwork has a CH of its own): "" not opened yet; on; no, asked the old ways; dead:
# it failed, so nothing more is sent this answer and no connection is tried again (a server's
# fail2ban counts them) until you answer again. CH_IN, CH_OUT: its pipe's ends. CH_ASK: a look
# asked for and not read yet. They are set with the other links' state: peek_look reads ACH.
chan_open() { # chan_open HOST %ID: the connection, and the screen it sends first, kept
	local h=$1 f got
	ACH=no
	# The host and id are checked before they go into a command line (as remote_peek checks them).
	[[ $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && $2 =~ ^%[0-9]+$ ]] || { chan_lost "$h"; return 1; }
	[[ -n ${RVER[$h]:-} ]] && ! ver_lt "${RVER[$h]}" "$KPEEK_SINCE" || return 0
	[[ -f $ASTATE/links/$h/login || -f $ASTATE/links/$h/paused ]] && { chan_lost "$h"; return 1; }
	cache_dir
	f=$(mktemp -u "$RDIR/chan.XXXXXX") && mkfifo -m 600 "$f" 2>/dev/null || return 0
	QSPIN=$h; draw
	# Its last line, from here: how the ssh ended.
	exec {CH_OUT}< <(trap '' INT; RTIMEOUT=86400 remote_run "$h" serve "$2" 60 <"$f" 2>/dev/null; echo "end $?")
	CH_PID=$! # its timeout, and the ssh under that, are its children (chan_close)
	exec {CH_IN}>"$f"
	rm -f "$f"
	# A login's shell there may say something first: a few lines of that are passed over.
	chan_read 20
	got=$?
	QSPIN=""
	((got == 0)) && [[ $CHW == screen || $CHW == gone ]] && { ACH=on; chan_keep "$h" "$2"; return 0; }
	# It answered, but not as serve does (too old after all, or its shell said too much): the
	# old ways, on the connections they use. Not reached at all, or no answer in time: no more.
	if [[ -n $CHGOT && $CHST != 255 && $CHST != 124 ]]; then chan_close; ACH=no; return 0; fi
	chan_lost "$h"
	return 1
}
# chan_read [SKIP] -> CHW (sent, screen, gone, bad or fail) and CHL, the screen with it: the
# connection's next answer, its lines checked (SKIP lines that aren't one passed over first).
# 1: none, CHST then how its ssh ended, if it has; CHGOT, anything came at all.
chan_read() {
	local skip=${1:-0} hd n l
	CHW="" CHL=() CHST="" CHGOT=""
	while :; do
		IFS= read -r -n 4096 -t "${RTIMEOUT:-8}" -u "$CH_OUT" hd || return 1
		[[ $hd =~ ^end\ ([0-9]{1,3})$ ]] && { CHST=${BASH_REMATCH[1]}; return 1; }
		CHGOT=1
		[[ $hd =~ ^(sent|screen|gone|bad|fail)\ ([0-9]{1,2})$ ]] && ((BASH_REMATCH[2] <= 60)) && break
		((skip-- > 0)) || return 1
	done
	CHW=${BASH_REMATCH[1]} n=${BASH_REMATCH[2]}
	while ((n-- > 0)); do
		IFS= read -r -n 4096 -t "${RTIMEOUT:-8}" -u "$CH_OUT" l || return 1
		CHL+=("$l")
	done
	return 0
}
chan_keep() { # chan_keep HOST %ID: the screen that came (CHL) in its peek file, as a peek's; gone: .fail
	local f="$RDIR/$1.peek-${2#%}"
	PEEK_FILES[$f]=1
	if [[ $CHW == gone ]]; then rm -f "$f"; : >"$f.fail"; return 0; fi
	[[ $CHW == bad ]] && return 0
	if ((${#CHL[@]})); then printf '%s\n' ${CHL[@]+"${CHL[@]}"} >"$f"; else : >"$f"; fi
	rm -f "$f.fail"
}
chan_send() { # chan_send REQUEST...: one request on the connection
	local ok=0
	trap '' PIPE # its other end gone: a failed write, not the panel killed
	printf '%s\n' "$*" >&"$CH_IN" 2>/dev/null && ok=1
	trap - PIPE
	((ok))
}
# chan_ask HOST %ID REQUEST...: sent, and its answer read and kept (CHW, CHL); the look still
# out is read first. 1: the connection failed (chan_lost).
chan_ask() {
	local h=$1 id=$2
	shift 2
	if ((CH_ASK)); then
		CH_ASK=0
		chan_read && chan_keep "$h" "$id" || { chan_lost "$h"; return 1; }
	fi
	chan_send "$@" && chan_read && chan_keep "$h" "$id" || { chan_lost "$h"; return 1; }
}
# chan_look HOST %ID: the look asked for last, kept if it has come, and the next asked for.
# 1: nothing new (it hasn't come yet), or the connection failed.
chan_look() {
	if ((CH_ASK)); then
		read -t 0 -u "$CH_OUT" || return 1
		CH_ASK=0
		chan_read && chan_keep "$1" "$2" || { chan_lost "$1"; return 1; }
	fi
	chan_send peek || { chan_lost "$1"; return 1; }
	CH_ASK=1
}
chan_lost() { # chan_lost HOST: the connection failed, so this answer ends (answer)
	chan_close
	ACH=dead QSPIN=""
	flash "on $1: can't be reached to answer"
}
# chan_close: its pipe closed, and its ssh stopped (TERM to the timeout it runs under, which
# hands it on), not left to linger after a stall. Never started again from here.
chan_close() {
	[[ -n $CH_IN ]] && exec {CH_IN}>&-
	[[ -n $CH_OUT ]] && exec {CH_OUT}<&-
	if [[ -n $CH_PID ]]; then
		pkill -TERM -P "$CH_PID" 2>/dev/null
		kill -TERM "$CH_PID" 2>/dev/null
	fi
	CH_IN="" CH_OUT="" CH_PID="" CH_ASK=0
	return 0
}
# q_predict Up|Down: the cursor (❯) moved on QL to the choice under or over it, as the agent
# there will draw it once the key gets there, so a move over the link shows at once; the
# screen that comes after the key replaces it (question_look). Only from one numbered choice
# to the next, where the cursor's column is blank; otherwise nothing is moved (1).
# QPL, QPSHOT: the moved lines; QPBASE, the screen they were moved from.
QPL=() QPSHOT="" QPBASE=""
q_predict() {
	local i c=-1 t=-1 col n m
	for ((i = ${#QL[@]} - 1; i >= 0; i--)); do
		[[ ${QL[i]} =~ ^[[:space:]│┃]*❯ ]] || continue
		[[ ${QL[i]} =~ ^([[:space:]│┃]*)❯[[:space:]]*([0-9]{1,3})\. ]] || return 1
		c=$i col=${#BASH_REMATCH[1]} n=$((10#${BASH_REMATCH[2]}))
		break
	done
	((c >= 0)) || return 1
	if [[ $1 == Down ]]; then
		m=$((n + 1))
		for ((i = c + 1; i < ${#QL[@]}; i++)); do
			[[ ${QL[i]} =~ ^[[:space:]│┃]*([0-9]{1,3})\. ]] && ((10#${BASH_REMATCH[1]} == m)) && { t=$i; break; }
		done
	else
		m=$((n - 1))
		for ((i = c - 1; i >= 0; i--)); do
			[[ ${QL[i]} =~ ^[[:space:]│┃]*([0-9]{1,3})\. ]] && ((10#${BASH_REMATCH[1]} == m)) && { t=$i; break; }
		done
	fi
	((t >= 0 && m >= 1)) && [[ ${QL[t]:col:1} == " " ]] || return 1
	[[ -n $QPSHOT ]] || QPBASE=$QSHOT
	QL[c]="${QL[c]:0:col} ${QL[c]:col+1}"
	QL[t]="${QL[t]:0:col}❯${QL[t]:col+1}"
	QPL=(${QL[@]+"${QL[@]}"})
	printf -v QPSHOT '%s\n' ${QL[@]+"${QL[@]}"}
	return 0
}
paste_answer() { # paste_answer TEXT: into the selected pane's question, here or over the link
	local h=${P_HOST[SEL]:-} id=${P_RID[SEL]:-} x out st
	x=$(printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n')
	if [[ -z $h ]]; then paste_send "${P_ID[SEL]}" "$x" && return; flash "the answer didn't reach that pane"; return 1; fi
	[[ $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && $id =~ ^%[0-9]+$ ]] || return 1
	paste_ok "$x" || { flash "that answer can't be sent"; return 1; }
	if [[ -z ${RVER[$h]:-} ]] || ver_lt "${RVER[$h]}" "$PASTE_SINCE"; then
		flash "on $h: can't take a written answer (update tmux-revive there)"; return 1
	fi
	[[ $ACH == dead ]] && { flash "on $h: can't be reached to answer"; return 1; }
	QSPIN=$h QSPIN_ST=0 QKP=0
	draw
	if [[ $ACH == on ]]; then
		chan_ask "$h" "$id" paste "$x" || return 1
		QSPIN=""
		[[ $CHW == sent ]] && { QKP=1; return 0; }
		flash "on $h: the answer didn't get through"; return 1
	fi
	out=$(remote_run "$h" paste "$id" "$x")
	st=$?
	QSPIN=""
	[[ $out == sent ]] && return 0
	if ((st == 124 || st == 255)); then flash "on $h: can't be reached to answer"
	else flash "on $h: the answer didn't get through"; fi
	return 1
}
send_answer() { # send_answer TOKEN...: to the selected pane, here or over the link
	local h=${P_HOST[SEL]:-} id=${P_RID[SEL]:-} out st k f t
	local -a A=()
	if [[ -z $h ]]; then keys_send "${P_ID[SEL]}" "$@" && return; flash "the keys didn't reach that pane"; return 1; fi
	[[ $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && $id =~ ^%[0-9]+$ ]] || return 1
	for k; do key_ok "$k" || return 1; done
	[[ $ACH == dead ]] && { flash "on $h: can't be reached to answer"; return 1; }
	# Up or Down moves the choice here at once (q_predict); and the spinner turns till the
	# screen after the keys has come.
	(($# == 1)) && [[ $1 == Up || $1 == Down ]] && q_predict "$1" && question_free
	QSPIN=$h QSPIN_ST=0 QKP=0
	draw
	if [[ $ACH == on ]]; then
		chan_ask "$h" "$id" keys "$@" || return 1
		QSPIN=""
		[[ $CHW == sent ]] && { QKP=1; return 0; }
		flash "on $h: the keys didn't get through"; return 1
	fi
	if [[ -n ${RVER[$h]:-} ]] && ! ver_lt "${RVER[$h]}" "$KPEEK_SINCE"; then
		# The keys and the screen after them, in one ask: kept as a peek would keep it. What is
		# being asked for now was asked before the keys, so it's let go first (peek_drop).
		peek_drop "$h" "$id"
		cache_dir
		f="$RDIR/$h.peek-${id#%}"
		t=$(mktemp "$f.XXXXXX") || return 1
		remote_run "$h" keys-peek "$id" 60 "$@" | head -c 65536 >"$t"
		st=${PIPESTATUS[0]}
		mapfile -t A <"$t"
		QSPIN=""
		if ((st == 0 || st == 141)) && [[ ${A[0]:-} == sent ]]; then
			PEEK_FILES[$f]=1
			if ((${#A[@]} > 1)); then printf '%s\n' ${A[@]+"${A[@]:1}"} >"$t"; else : >"$t"; fi
			mv -f "$t" "$f"; rm -f "$f.fail"
			QKP=1
			return 0
		fi
		rm -f "$t"
		out=${A[*]-}
	else
		out=$(remote_run "$h" keys "$id" "$@")
		st=$?
		[[ $out == sent ]] && { QSPIN_ST=1; return 0; } # it turns till the next look's ask is back
		QSPIN=""
	fi
	if ((st == 124 || st == 255)); then flash "on $h: can't be reached to answer"
	elif ((st == 0 || st == 1)) && [[ -z $out ]]; then flash "on $h: can't answer from here (update tmux-revive there)"
	else flash "on $h: the keys didn't get through"; fi
	return 1
}
# question_look -> QL, QRAW, QSHOT: the selected pane's screen while answering. A pane here
# is one capture-pane. A linked computer's comes in its peek file, which changes only when a
# fetch comes back (or over the connection, chan_look), so while one is still out there's
# nothing new to read. A choice moved here (q_predict) stays moved while the screen that comes
# is still the one from before the keys; the screen after them always wins.
question_look() {
	local i h=${P_HOST[SEL]:-} id=${P_RID[SEL]:-} busy=0
	local -a L=()
	if [[ -n $h ]]; then
		[[ -z $ACH ]] && chan_open "$h" "$id"
		if [[ $ACH == on ]]; then
			chan_look "$h" "$id" || [[ -z $QSHOT && $ACH == on ]] || return
		elif [[ $ACH == dead ]]; then
			return
		else
			[[ -n ${PFETCH_PID[$h $id]:-} ]] && kill -0 "${PFETCH_PID[$h $id]}" 2>/dev/null && busy=1
			((busy)) && [[ -n $QSHOT ]] && return
			# The ask after the keys has come back: this look reads it, and the spinner stops.
			((QSPIN_ST == 2 && !busy)) && QSPIN="" QSPIN_ST=0
			# The way there worked out here, once, for the asks that go in the background too.
			# An ask that failed since (forget, remote_run): worked out afresh.
			[[ -e $RDIR/forget.$$.$h ]] && RTRIED=""
			[[ -n $RTRIED || -f $ASTATE/links/$h/login || -f $ASTATE/links/$h/paused ]] || { RTRIED=1; remote_how "$h"; }
		fi
		QKP=0
		remote_peek 60
		((QSPIN_ST == 1)) && QSPIN_ST=2 # the ask this look began is the one after the keys
		QL=(${L[@]+"${L[@]}"})
		printf -v QSHOT '%s\n' ${QL[@]+"${QL[@]}"}
		if [[ -n $QPSHOT ]]; then
			if [[ -n $QSPIN && $QSHOT == "$QPBASE" ]]; then QL=(${QPL[@]+"${QPL[@]}"}) QSHOT=$QPSHOT
			else QPSHOT="" QPBASE="" QPL=(); fi
		fi
		return
	else
		mapfile -t QRAW < <(tm capture-pane -p -t "${P_ID[SEL]}" 2>/dev/null)
		QL=(${QRAW[@]+"${QRAW[@]}"})
		for i in "${!QL[@]}"; do clean "QL[$i]"; done # capture-pane passes C1 characters through
	fi
	printf -v QSHOT '%s\n' ${QL[@]+"${QL[@]}"}
}
# question_free -> QFREE, QFREEN, QON, QEMPTY, QHAS: Claude Code's last choice is often a
# free-text box ("5. Type something.", "3. [ ] Type something"), where any letter is typed, j
# and k too. Once seen, j and k move and letters wait for E, whatever row the panel last saw
# lit: that view lags the keys still queued. An answer in it replaces the label, so it is
# known as the one before "Chat about this" as well, which Claude Code adds only under a
# question that has one: a choice already written in (typed in the pane, or before the panel
# last left the question, or on another tab) is found though "Type something" was never seen.
# Newer ones (2.1.340) say "Type something else" and have no "Chat about this": there it's the
# last choice in the box an "Ask" header opens. Each tab of the question has its own; a step
# with none (the review after Submit, its "Submit answers") and a permission prompt have none.
# As this look sees it: QCUR, the cursor's choice (x: a row with no number); QON, on it; QEMPTY, it still says "Type something"
# (Enter there declines the whole question: see answer); QHAS, its row is there at all.
question_free() {
	local i cur="" ph="" chat="" nums=" " last="" sub=0 ask=0 n=0 low=0
	# A Pi dialog (its key hint the first line over the bottom rule, as lines_state finds it)
	# has none: letters go to its own text box, Enter as it is.
	local -a ql=(${QL[@]+"${QL[@]}"})
	local f=-1 foot='(^|[[:space:]])([0-9]{1,3}([.][0-9]+)?%|\?)/|\([0-9]{1,3}([.][0-9]+)?%\)'
	# An extension can draw a list of its own (its agents, say) between Pi's bottom rule and its
	# footer, as long as it likes: under a Pi footer (its context use, in its last three lines),
	# more than one line between it and the rule over it is that list, and is passed over (one
	# line is its folder, and stays).
	for ((i = ${#ql[@]} - 1; i >= 0 && n < 3; i--)); do
		[[ ${ql[i]} =~ ^[[:space:]]*$ ]] && continue
		((n++))
		[[ ${ql[i]} =~ $foot ]] && { f=$i; break; }
	done
	n=0
	for ((i = f - 1; f > 0 && i >= 0; i--)); do
		[[ ${ql[i]} =~ ^[[:space:]]*─{3,}[[:space:]]*$ ]] && { ((n > 1)) && ql=(${ql[@]+"${ql[@]:0:i+1}"} ${ql[@]+"${ql[@]:f}"}); break; }
		[[ ${ql[i]} =~ ^[[:space:]]*$ ]] || ((n++))
	done
	n=0
	for ((i = ${#ql[@]} - 1; i >= 0 && n < 12; i--)); do
		[[ ${ql[i]} =~ ^[[:space:]]*$ ]] && continue
		((n++))
		if ((!low && n <= 6)) && [[ ${ql[i]} =~ ^[[:space:]]*─{3,}[[:space:]]*$ ]]; then low=$n
		elif ((low)); then
			[[ ${ql[i]} =~ [Ee]nter(\ to)?\ (select|submit|confirm)\ .*[Ee]sc ]] && { QFREE=0 QFREEN="" QON=0 QEMPTY=0 QHAS=0 QCUR="" QFTXT=""; return 0; }
			break
		fi
	done
	for ((i = ${#QL[@]} - 1; i >= 0; i--)); do
		if [[ ${QL[i]} =~ ^[[:space:]│┃]*(❯[[:space:]]*)?([0-9]+)\.[[:space:]]*(\[.\][[:space:]]*)?Type\ something(\.|\ else)?[[:space:]]*$ ]]; then
			ph=${BASH_REMATCH[2]}
		elif [[ ${QL[i]} =~ ^[[:space:]│┃]*(❯[[:space:]]*)?([0-9]+)\.[[:space:]]*Chat\ about\ this ]]; then
			chat=${BASH_REMATCH[2]}
		fi
		[[ ${QL[i]} =~ ^[[:space:]│┃]*(❯[[:space:]]*)?[0-9]+\.[[:space:]]*Submit\ answers ]] && sub=1
		if [[ ${QL[i]} =~ ^[[:space:]│┃]*(❯[[:space:]]*)?([0-9]+)\. ]]; then
			nums+="${BASH_REMATCH[2]} "
			[[ -z $last ]] && last=${BASH_REMATCH[2]}
		fi
		if [[ -z $cur && ${QL[i]} =~ ^[[:space:]│┃]*❯ ]]; then
			cur=x
			[[ ${QL[i]} =~ ^[[:space:]│┃]*❯[[:space:]]*([0-9]+)\. ]] && cur=${BASH_REMATCH[1]}
		fi
		[[ ${QL[i]} =~ ^[[:space:]│┃]*(❯[[:space:]]*)?1\.[[:space:]] ]] && break
	done
	# Above the choices, up to the rule over the box: its "Ask · Fruit" or "Ask  Fruit   Color".
	for ((i--; i >= 0; i--)); do
		[[ ${QL[i]} =~ ^[[:space:]]*─ ]] && break
		[[ ${QL[i]} =~ ^[[:space:]]*Ask([[:space:]]+·|[[:space:]][[:space:]]) ]] && { ask=1; break; }
	done
	if [[ -n $ph ]]; then QFREE=1 QFREEN=$ph
	elif [[ -n $chat ]] && ((chat > 1)); then QFREE=1 QFREEN=$((chat - 1))
	elif ((ask && !sub)) && [[ -n $last ]]; then QFREE=1 QFREEN=$last
	else QFREEN=""; fi
	QON=0 QEMPTY=0 QHAS=0 QCUR=$cur
	[[ -n $QFREEN && $cur == "$QFREEN" ]] && QON=1
	[[ -n $ph && $ph == "$QFREEN" ]] && QEMPTY=1
	[[ -n $QFREEN && $nums == *" $QFREEN "* ]] && QHAS=1
	# QFTXT: what its row says (an answer in it, or the label), less the ✔ Claude Code puts
	# after an answer picked on a tab, which isn't part of it.
	QFTXT=""
	((QHAS)) || return 0
	for ((i = ${#QL[@]} - 1; i >= 0; i--)); do
		[[ ${QL[i]} =~ ^[[:space:]│┃]*(❯[[:space:]]*)?([0-9]+)\.[[:space:]]*(\[.\][[:space:]]*)?(.*[^[:space:]])[[:space:]]*$ && ${BASH_REMATCH[2]} == "$QFREEN" ]] && { QFTXT=${BASH_REMATCH[4]}; break; }
	done
	[[ $QFTXT =~ ^(.*[^[:space:]])[[:space:]]+✔$ ]] && QFTXT=${BASH_REMATCH[1]}
	return 0
}
# q_fresh -> QL... as question_look and question_free, and QASK: the question as it is now,
# looked at until it holds still (the keys just sent have landed), before keys that can't be
# taken back. A linked computer's screen is asked for there and then.
q_fresh() {
	local i n=0 last="" h=${P_HOST[SEL]:-} id=${P_RID[SEL]:-} f
	local -a AL=()
	if [[ -n $h ]]; then
		f="$RDIR/$h.peek-${id#%}"
		[[ -z $ACH ]] && chan_open "$h" "$id"
		# Keys just sent that brought the screen after them back (QKP): that is the question now.
		if ((QKP)); then
			:
		elif [[ $ACH == on ]]; then
			QSPIN=$h; draw
			chan_ask "$h" "$id" peek
			QSPIN=""
		elif [[ $ACH != dead ]]; then
			QSPIN=$h; draw
			peek_drop "$h" "$id"
			peek_fetch "$h" "$id" 60 "$f" now
			QSPIN="" QSPIN_ST=0
		fi
		QSHOT="" QPSHOT="" QPBASE="" QPL=() # the look reads what just came (and asks again, as answering does after a key)
		question_look
		[[ -f $f ]] && mapfile -t AL < <(tail -n 60 "$f")
		lines_state AL
	else
		for ((i = 0; i < 25; i++)); do
			sleep 0.04
			question_look
			if [[ $QSHOT == "$last" ]]; then ((++n >= 2)) && break; else n=0 last=$QSHOT; fi
		done
		lines_state QRAW
	fi
	QASK=0
	[[ $LSTATE == asking ]] && QASK=1
	question_free
}
# free_answer: E on a dialog with a free-text choice, or Enter on its empty row. The answer is
# written in a box over the panel (edit_box), as long as it needs to be, then put in the
# choice's own box as a paste, newlines and all, and not sent: the question shows it, and you
# move on (Enter picks it, then the next tab or Submit). An answer already in it is in the box
# again to change: the one the panel wrote there (on any tab, since answering began), or else
# what its row says. On Enter, the choice is cleared first.
free_answer() {
	local t="" n f i name=${P_NAME[SEL]:-${P_LOC[SEL]:-}}
	q_fresh
	((QASK && QHAS)) || { flash "no Type something here"; draw; return; }
	# Its row shows the answer's lines run together, or only the first of them. The newest
	# written that starts the same way is the one there.
	n=${#QFTXT}
	((n > 20)) && n=20
	if ((!QEMPTY && n)); then
		t=$QFTXT
		for ((i = ${#QWROTE[@]} - 1; i >= 0; i--)); do
			f=${QWROTE[i]//[$'\n\t']/}
			[[ ${f:0:n} == "${QFTXT:0:n}" ]] && { t=${QWROTE[i]}; break; }
		done
	fi
	if ! EBC=m edit_box "ANSWER · $name" "Enter done · Alt-Enter new line · Esc closes" "$t"; then
		PREV=(); flash "closed; nothing was sent"; draw; return
	fi
	PREV=() t=$REPLY
	[[ -n ${t//[[:space:]]/} ]] || { flash "nothing written; nothing was sent"; draw; return; }
	draw
	# Onto its row, a row at a time (its number would tick it in a multi-select), then empty
	# it: Ctrl-K and Ctrl-U take the line after and before the cursor, or the break they're at.
	q_fresh
	((QASK && QHAS)) || { flash "the question has gone; nothing was sent"; draw; return; }
	for ((n = 0; n < 12 && QASK && QHAS && !QON; n++)); do
		if [[ $QCUR =~ ^[0-9]+$ ]] && ((QCUR < QFREEN)); then send_answer Down || return; else send_answer Up || return; fi
		q_fresh
	done
	for ((n = 0; n < 10 && QON && !QEMPTY; n++)); do
		send_answer C-k C-u C-k C-u C-k C-u C-k C-u C-k C-u C-k C-u C-k C-u C-k C-u || return
		q_fresh
	done
	((QASK && QON && QEMPTY)) || { flash "couldn't get into Type something; nothing more was sent"; draw; return; }
	paste_answer "$t" || { draw; return; }
	QWROTE+=("$t")
	flash "written in; not sent yet"
	# The last look was of the row emptied, before the answer landed: looked at again, so
	# its row (and [E]dit) show the answer, not "Type something". answer() draws afresh from
	# its next look too, as the row may look just as it did before E.
	q_fresh
	draw
}

# answer: keys go to the selected pane's question, as if typed in its own console (but for
# a free-text choice's letters, which wait for E and are written in a box: see free_answer).
# The question is drawn again when the agent's screen changes: looked at every 40 ms for half
# a second after a key is sent, to show it react, and every 0.3 s otherwise. Esc, Ctrl-] (or
# Ctrl-C) leave without sending anything; it ends by itself once the pane stops asking.
# Questions only: a chat with the agent is O, in its own pane.
answer() {
	local h=${P_HOST[SEL]:-} id=${P_ID[SEL]:-} k rest seq txt st got gone=0 why=left pend="" INTR=0 f
	local shot="" spun="" sent=0 skips=0 idle=0 poll=0 tl=0 w to
	local -a TOKS=() AL=()
	[[ ${P_STATE[SEL]:-} == asking ]] || return 0
	[[ -n $h ]] && id=${P_RID[SEL]:-}
	[[ $id =~ ^%[0-9]+$ ]] || return 0
	ANSWERING=1 PEEK_EVERY=0 PREV=() ATOP=() QL=() QRAW=() QSHOT="" PB=0 # the dialog, at the bottom
	QFREE=0 QFREEN="" QON=0 QEMPTY=0 QHAS=0 QWROTE=() FLASH="" # the bar shows only this question's flash
	# A linked computer's: its connection opened at the first look (chan_open), the way there
	# found once (RHOWS), no keys on their way (QSPIN) or choice moved ahead of them (QPSHOT).
	ACH="" RHOWS=() RTRIED="" QSPIN="" QSPIN_ST=0 QKP=0 QPSHOT="" QPBASE="" QPL=()
	rm -f "$RDIR/forget.$$."* 2>/dev/null
	trap 'INTR=1' INT
	while :; do
		# Keys already waiting behind the ones just sent go first, so they reach the agent together
		# and are drawn once; but no more than three times running, so the view can't freeze.
		if ((sent && skips < 3)) && { [[ -n $pend ]] || read -t 0; }; then
			((skips++))
		else
			skips=0
			tl=${EPOCHREALTIME:-} tl=${tl//[.,]/} # in µs: when this look began (bash 5; before it, none)
			question_look
			# Its connection failed: the flash says so, and nothing more is sent (no retries).
			[[ $ACH == dead ]] && { why=failed; break; }
			# Drawn only when there's something new to show (a resize empties PREV), or the
			# spinner has started or stopped.
			if [[ $QSHOT != "$shot" || $QSPIN != "$spun" || ${#PREV[@]} == 0 ]]; then question_free; draw; shot=$QSHOT spun=$QSPIN
			elif [[ -n $FLASH ]] && ((SECONDS - FLASH_T >= 5)); then FLASH=""; draw; fi # its time is up
			if ((idle)); then
				# Still asking? Twice not, in a row, means answered (one look can catch a redraw).
				if [[ -n $h ]]; then
					f="$RDIR/$h.peek-${id#%}" AL=()
					[[ -f $f ]] && mapfile -t AL < <(tail -n 60 "$f")
					lines_state AL
				else
					lines_state QRAW
				fi
				if [[ $LSTATE == asking ]]; then gone=0; else ((++gone >= 2)) && { why=answered; break; }; fi
			fi
		fi
		sent=0 idle=0
		if [[ -n $pend ]]; then
			k=$pend pend=""
		else
			k="" got=1 st=0
			if ((poll)); then
				# 40 ms from the start of the last look, not from its end: a slow look (a busy
				# computer) doesn't stretch the time between them.
				w=${EPOCHREALTIME:-} w=${w//[.,]/} w=$((40000 - (${w:-0} - ${tl:-0}))) # no clock (bash 4): 40 ms from its end
				((w < 1000)) && w=1000
				printf -v to '0.%06d' "$w"
				IFS= read -rsn1 -t "$to" k || { st=$? got=0; }
			else IFS= read -rsn1 -t 0.3 k || { st=$? got=0; }; fi
			if ((!got)); then
				((st > 128 && !INTR)) || break # Ctrl-C, or the input closed
				if ((poll)); then ((poll--)); else idle=1; fi
				continue
			fi
		fi
		TOKS=()
		# A dialog with a free-text choice: j and k move, E opens a box to write its answer in,
		# other letters and BSpace stay here. A digit picks a choice and Space may tick one, but
		# not on the box itself, where they would be typed. Each key alone, so "jj" isn't sent as text.
		if ((QFREE)) && [[ -n $k && ($k != [[:cntrl:]] || $k == $'\x7f' || $k == $'\b') ]]; then
			case $k in
			j) TOKS=(Down) ;;
			k) TOKS=(Up) ;;
			[eE]) FLASH=""; free_answer; shot="" poll=12; continue ;; # see free_answer's end
			[0-9]) ((QON)) || lit_tokens "$k" ;;
			' ') ((QON)) || TOKS=(Space) ;; # it may tick a choice; on the box it would be typed
			*)
				if ((QHAS && !QEMPTY)); then flash "[E]dit your answer"
				elif ((QON)); then flash "[Enter] or [E]dit to type"
				else flash "[E]dit to type"; fi
				draw; continue ;;
			esac
		else case $k in
		$'\x1d') break ;;                    # Ctrl-]
		"" | $'\r' | $'\n')
			# On the free-text choice with nothing in it, Claude Code takes Enter as declining the
			# whole question (the agent is told you declined): there it opens the box instead.
			# Looked at afresh, as the keys just sent may have moved the cursor there.
			# No question in that look (a linked computer's screen didn't come): nothing is sent.
			if ((QFREE)); then
				q_fresh
				((QASK)) || { flash "can't see the question just now; Enter not sent"; draw; continue; }
				((QON && QEMPTY)) && { FLASH=""; free_answer; shot="" poll=12; continue; }
			fi
			TOKS=(Enter) ;;
		$'\t') TOKS=(Tab) ;;
		$'\x7f' | $'\b') TOKS=(BSpace) ;;
		$'\e')
			# A lone Esc is Escape; the arrows and the like arrive as sequences.
			rest="" seq=""
			IFS= read -rsn1 -t 0.03 rest
			case $rest in
			# Esc leaves, like Ctrl-]: sent on, it would cancel the question and the agent
			# would be told you declined. What you ticked stays there, sent only by its Submit.
			# A sequence that came in too slowly to tell from Esc is let go of, not left
			# for the panel to read as keys of its own.
			"") while IFS= read -rsn1 -t 0.05 rest; do :; done; break ;;
			'[') while IFS= read -rsn1 -t 0.03 rest; do seq+=$rest; [[ $rest == [@-~] || ${#seq} -gt 8 ]] && break; done ;;
			O) IFS= read -rsn1 -t 0.03 seq ;;
			esac
			case $seq in
			A) TOKS=(Up) ;; B) TOKS=(Down) ;; C) TOKS=(Right) ;; D) TOKS=(Left) ;;
			H | 1~ | 7~) TOKS=(Home) ;; F | 4~ | 8~) TOKS=(End) ;; Z) TOKS=(BTab) ;;
			2~) TOKS=(IC) ;; 3~) TOKS=(DC) ;; 5~) TOKS=(PPage) ;; 6~) TOKS=(NPage) ;;
			esac ;;
		[$'\x01'-$'\x1a'])
			printf -v st '%d' "'$k"
			printf -v k "\\x$(printf %x $((st + 96)))"
			TOKS=("C-$k") ;;
		[[:cntrl:]]) ;;
		*)
			# Typed text (a custom answer) goes as it is, with whatever else is already waiting. A
			# digit that starts it goes alone: in a menu it picks a choice, and "2x" sent as one
			# could be read as something else.
			txt=$k
			while [[ $k != [0-9] ]] && ((${#txt} < 256)) && IFS= read -rsn1 -t 0.005 rest; do
				if [[ -z $rest ]]; then pend=$'\r'; break
				elif [[ $rest == [[:cntrl:]] ]]; then pend=$rest; break; fi
				txt+=$rest
			done
			clean txt
			lit_tokens "$txt" ;;
		esac; fi
		((${#TOKS[@]})) || continue
		send_answer ${TOKS[@]+"${TOKS[@]}"} || { why=failed; break; }
		[[ -n $h ]] && peek_drop "$h" "$id"
		sent=1 poll=12
	done
	[[ -n $h ]] && chan_close
	ANSWERING=0 PEEK_EVERY=$REFRESH PREV=() ATOP=() QFREE=0 QFREEN="" QON=0 QEMPTY=0 QHAS=0 QWROTE=()
	ACH="" RHOWS=() RTRIED="" QSPIN="" QSPIN_ST=0 QKP=0 QPSHOT="" QPBASE="" QPL=()
	rm -f "$RDIR/forget.$$."* 2>/dev/null
	trap 'exit 0' INT
	case $why in
	left) flash "left the question; nothing more was sent" ;;
	answered)
		flash "${P_NAME[SEL]:-${P_LOC[SEL]:-the pane}} has its answer"
		# Rows from over there asked for before this still say asking: they don't count now.
		[[ -n $h ]] && { : >"$RDIR/$h.answered-${id#%}"; RFETCH_T[$h]=0; } ;;
	esac
}

PREV=()
# user_note install|update USER [HOST]: the command that installs or updates tmux-revive for
# USER, to run in their own pane (on HOST, a linked computer): shown in a box over the panel,
# and put in tmux's paste buffer. Nothing is run for them from here. The install command is
# README.md's.
user_note() {
	local u=$2 cmd="tmux-revive update" who="$2's pane" f l
	[[ $u =~ $USER_RE ]] || return
	[[ -n ${3:-} ]] && who+=" on $3"
	if [[ $1 == install ]]; then
		cmd=""
		for f in "$REVIVE_ROOT/README.md" "$REVIVE_ROOT/install.sh"; do
			while IFS= read -r l; do
				l=${l#\#   }
				[[ $l =~ ^curl\ -fsSL\ https://[A-Za-z0-9./_-]+/install\.sh\ \|\ sh$ ]] && { cmd=$l; break 2; }
			done 2>/dev/null <"$f"
		done
		[[ -n $cmd ]] || return
	fi
	# Into tmux's paste buffer, and the system clipboard too where the terminal allows (-w).
	tm set-buffer -w -- "$cmd" 2>/dev/null || tm set-buffer -- "$cmd" 2>/dev/null
	note "$1 for $u" "Run this in $who:" "" "$cmd" "" "Copied. Paste it there, or press prefix ]."
}
# unlink_host HOST: agent-say unlink. Gone from LINKS, it says nothing more; still there, what
# agent-say said, on the bar. All it said: UNLINK_OUT.
unlink_host() {
	local out
	flash "unlinking $1…"; draw
	UNLINK_OUT=$(timeout 30 "$ASAY" unlink "$1" 2>&1; echo .)
	UNLINK_OUT=${UNLINK_OUT%.}
	out=$(printf '%s' "$UNLINK_OUT" | tail -n 1)
	clean out
	if [[ -d $ASTATE/links/$1 ]]; then flash "${out#agent-say: }"
	else FLASH=""; rm -f "$RDIR/$1.rows"; fi # what it kept of that computer
}
# unlink_all HOST...: B's "Unlink all". Each is unlinked as U does one, once and never tried
# again (a server's fail2ban counts every try); then how many went, and each still linked, or
# unlinked here but not told (it couldn't be reached), with why.
unlink_all() {
	local h k=0 bad="" why l
	for h in "$@"; do
		unlink_host "$h"
		why=""
		while IFS= read -r l; do [[ $l == "agent-say: couldn't tell $h;"* ]] && { why=${l#agent-say: }; break; }; done <<<"$UNLINK_OUT"
		clean why
		if [[ -d $ASTATE/links/$h ]]; then bad+="${bad:+ · }$h: $FLASH"
		else
			k=$((k + 1))
			[[ -n $why ]] && bad+="${bad:+ · }$h: $why"
		fi
	done
	if [[ -z $bad ]]; then flash "Unlinked $# computers"
	elif ((k == $#)); then flash "Unlinked $# computers. $bad"
	else flash "Unlinked $k of $#. $bad"; fi
}

# U: tmux-revive updated everywhere it can be, all at once, in a popup that shows each line
# as it goes: this computer's (yours), and each linked computer's over its link. Each is tried
# once; one that fails says so and is never tried again until you press U again (a server's
# fail2ban counts every try). Another user's install, here or there, is theirs to update:
# nothing runs as them. Its line has [I], and I shows the command to run in their pane.
# UPD_KIND: job (here, or HOST over ssh), skip (a link waiting for you: not tried), or note
# (an [I] line); UPD_ARG: the host, or for a note "install|update USER [HOST]".
UPD_DIR="$RDIR/update"
UPD_N=0 UPD_NAME=() UPD_KIND=() UPD_ARG=() UPD_TEXT=() UPD_PID=() UPD_SEEN=() PITEMS=() PKROWS=" " UPD_BAR=""
upd_add() { # upd_add KIND NAME ARG [TEXT]
	UPD_KIND[UPD_N]=$1 UPD_NAME[UPD_N]=$2 UPD_ARG[UPD_N]=$3 UPD_TEXT[UPD_N]=${4:-} UPD_SEEN[UPD_N]=""
	UPD_N=$((UPD_N + 1))
}
upd_job() { # upd_job N COMMAND...: in the background, its output to UPD_DIR/N.out, how it ended to N.st
	local n=$1 f="$UPD_DIR/$1"
	shift
	# HUP ignored: a popup panel closed mid-install mustn't cut the installer short.
	(
		trap '' HUP
		"$@" </dev/null >"$f.out" 2>&1
		echo $? >"$f.tmp" && mv -f "$f.tmp" "$f.st"
	) &
	UPD_PID[n]=$!
}
upd_running() {
	local p
	for p in ${UPD_PID[@]+"${UPD_PID[@]}"}; do kill -0 "$p" 2>/dev/null && return 0; done
	return 1
}
# upd_last FILE -> LAST: its last line, as text: the installer's colour codes (and any other
# escape sequence) go whole, not just their ESC, and so does its "xx" or "!!" in front.
upd_last() {
	LAST=$(tail -c 4096 "$1" 2>/dev/null | LC_ALL=C sed -E $'s#\e\\[[0-9:;<=>?]*[ -/]*[@-~]##g; s#\e\\][^\a\e]*(\a|\e\\\\)?##g; s#\e.##g' |
		grep -v '^[[:space:]]*$' | tail -n 1)
	clean LAST
	[[ $LAST =~ ^[[:space:]]*(xx|!!|==\>)[[:space:]]+(.*)$ ]] && LAST=${BASH_REMATCH[2]}
}
# upd_users HOST (this computer: ""): an [I] line for each other user there whose tmux-revive
# isn't current (none, or older than the owner's). A computer whose rows don't say whose its
# tmux is (from before users) has none.
upd_users() {
	local i u v own=$ME ref=$VERSION
	[[ -n $1 ]] && own=${ROWNER[$1]:-} ref=${RVER[$1]:-}
	[[ -n $own ]] || return
	for i in "${!P_ID[@]}"; do
		[[ ${P_HOST[i]} == "$1" ]] || continue
		u=${P_USER[i]:-} v=${P_INST[i]:-}
		[[ $u =~ $USER_RE && $u != "$own" && $v != owner && $seen != *" $u@$1 "* ]] || continue
		seen+="$u@$1 "
		if [[ -z $v ]]; then upd_add note "$u${1:+@$1}" "install $u $1" "not installed"
		elif [[ $v =~ $VER_RE && $ref =~ $VER_RE ]] && ver_lt "$v" "$ref"; then upd_add note "$u${1:+@$1}" "update $u $1" "has $v"; fi
	done
}
upd_start() {
	local h d seen=" "
	cache_dir
	rm -rf "$UPD_DIR"; mkdir -p "$UPD_DIR"
	UPD_N=0 UPD_NAME=() UPD_KIND=() UPD_ARG=() UPD_TEXT=() UPD_PID=() UPD_SEEN=()
	upd_add job "this computer" ""
	upd_job 0 timeout 600 "$REVIVE_ROOT/bin/tmux-revive" update
	upd_users ""
	# Each linked computer, once; one waiting for a login or stopped on a failure isn't tried
	# (remote_run wouldn't either): B is where you try it again.
	for d in "$ASTATE"/links/*/; do
		h=$(basename "$d")
		[[ -f $d/on && $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || continue
		if [[ -f $d/login ]]; then upd_add skip "$h" "" "skipped: needs login · B"
		elif [[ -f $d/paused ]]; then upd_add skip "$h" "" "skipped: link stopped · B"
		else
			upd_add job "$h" "$h"
			RTIMEOUT=300 upd_job $((UPD_N - 1)) remote_run "$h" update
		fi
		upd_users "$h"
	done
}
# upd_poll: what finished since last looked at: this computer's tmux-revive read again, a
# linked computer asked for its rows (and so its version) again.
upd_poll() {
	local i st
	for ((i = 0; i < UPD_N; i++)); do
		[[ ${UPD_KIND[i]} == job && -z ${UPD_SEEN[i]} && -s $UPD_DIR/$i.st ]] || continue
		UPD_SEEN[i]=1
		read -r st <"$UPD_DIR/$i.st"
		[[ $st == 0 ]] || continue
		if [[ -z ${UPD_ARG[i]} ]]; then
			VERSION=$(head -n 1 "${REVIVE_VERSION_FILE:-$REVIVE_ROOT/VERSION}" 2>/dev/null | head -c 32)
			[[ $VERSION =~ $VER_RE ]] || VERSION=""
		else
			RFETCH_T[${UPD_ARG[i]}]=0
		fi
	done
}
# upd_lines -> PITEMS: the popup's lines, each as wide as the others; PKROWS: those with [I];
# UPD_BAR: "FINISHED TOTAL" of the updates run, for the progress bar. Returns 1 when none changed.
upd_lines() {
	local i s st h mark l v was="${PITEMS[*]-}" fin=0 tot=0
	PITEMS=() PKROWS=" "
	for ((i = 0; i < UPD_N; i++)); do
		s=${UPD_TEXT[i]} mark="" h=${UPD_ARG[i]}
		case ${UPD_KIND[i]} in
		note) mark=1 ;;
		job)
			tot=$((tot + 1))
			[[ -s $UPD_DIR/$i.st ]] && fin=$((fin + 1))
			if [[ ! -s $UPD_DIR/$i.st ]]; then s="updating…"
			else
				read -r st <"$UPD_DIR/$i.st"
				upd_last "$UPD_DIR/$i.out"
				# Its result, from the installer's "tmux-revive 1.2.19 -> 1.2.20" line (its last line is
				# only the end of its help, cut to a stray letter here).
				if ((st == 0)); then
					s=updated
					v=$(grep -oE 'tmux-revive [0-9]+\.[0-9]+\.[0-9]+ -> [0-9]+\.[0-9]+\.[0-9]+' "$UPD_DIR/$i.out" | tail -n 1)
					[[ $v =~ ([0-9.]+)\ -\>\ ([0-9.]+)$ ]] &&
						if [[ ${BASH_REMATCH[1]} == "${BASH_REMATCH[2]}" ]]; then s="already ${BASH_REMATCH[2]}"; else s="${BASH_REMATCH[1]} → ${BASH_REMATCH[2]}"; fi
				elif [[ -n $h ]] && ((st == 124 || st == 255)); then s="unreachable"
				elif grep -qiE 'permission denied|operation not permitted' "$UPD_DIR/$i.out"; then
					# Not the link's user's to update: [I], with tmux-revive update for its owner's pane
					# (UPD_TEXT holds what user_note is given, as UPD_ARG does for a note).
					s="no permission"
					if [[ -z $h ]]; then UPD_TEXT[i]="update $ME" mark=1
					elif [[ -n ${ROWNER[$h]:-} ]]; then UPD_TEXT[i]="update ${ROWNER[$h]} $h" mark=1; fi
				else s="failed${LAST:+: $LAST}"; fi
			fi ;;
		esac
		fld "${UPD_NAME[i]}" 22
		l="$FLD  "
		fld "$s" 36
		l+=$FLD
		if [[ -n $mark ]]; then l+="  [I]" PKROWS+="$i "; else l+="     "; fi
		PITEMS+=("$l")
	done
	UPD_BAR="$fin $tot"
	[[ ${PITEMS[*]-} != "$was" ]]
}
upd_tick() { upd_poll; upd_lines; }
# U: a new round, or, while the last one still runs, that one shown again (never a second try
# at any of it). Enter or I on an [I] line: its command, copied; Enter elsewhere, or Esc, closes.
upd_show() {
	local sel=0 a
	((UPD_N)) && upd_running || upd_start
	while :; do
		upd_poll; upd_lines
		PTICK=upd_tick PBAR=UPD_BAR PKEYS=i PSEL=$sel PHINT="↑↓ choose · I: command · Esc closes" pick "UPDATE" ${PITEMS[@]+"${PITEMS[@]}"} || break
		sel=$PICKED
		[[ $PKROWS == *" $sel "* ]] || break
		[[ ${UPD_KIND[sel]} == note ]] && a=${UPD_ARG[sel]} || a=${UPD_TEXT[sel]}
		# shellcheck disable=SC2086 # mode, user and host: checked words
		user_note $a
		PREV=(); draw
	done
	upd_running && flash "still updating · U shows it"
}
# note TITLE LINE...: a box over the panel, drawn as pick's, until a key is pressed.
note() {
	box_answered note "$@" && return "$BOX_RC"
	local k INTR=0
	note_box "$1" "press any key to close" "${@:2}"
	trap 'INTR=1' INT
	until IFS= read -rsn1 -t 0.2 k; do (($? <= 128 || INTR)) && break; done
	# The rest of a key sequence (an arrow) goes too.
	read -rsn4 -t 0.02 _ || true
	trap 'exit 0' INT
	box_out 0 ""
}
# note_box TITLE HINT LINE...: note's box, drawn and left there. No TITLE, no title tab. Set
# for one call, NB_ONLY=1: only made (-> NB), at the panel's size, for draw to paint.
note_box() {
	local title=$1 hint=$2 rows cols w top left i l
	shift 2
	local -a ls=("$@")
	if ((${NB_ONLY:-0})); then rows=${TLINES:-40} cols=${TCOLS:-80}
	else rows=$(tput lines 2>/dev/null || echo 40) cols=$(tput cols 2>/dev/null || echo 80); fi
	NB=""
	w=$((${#hint} + 6))
	for l in ${ls[@]+"${ls[@]}"}; do ((${#l} + 6 > w)) && w=$((${#l} + 6)); done
	((${#title} + 12 > w)) && w=$((${#title} + 12))
	((w > cols - 4)) && w=$((cols - 4))
	top=$(((rows - ${#ls[@]} - 5) / 2)) left=$(((cols - w) / 2))
	((top < 1)) && top=1
	((left < 1)) && left=1
	if [[ -n $title ]]; then
		rep ═ $((w - ${#title} - 11))
		NB+="$e[$top;${left}H$BGBLU$BWHT╔═$R$BLU░▒▓$BGBLU$B$BWHT $title $R$BLU▓▒░$BGBLU$BWHT$REP╗$R"
	else
		rep ═ $((w - 2))
		NB+="$e[$top;${left}H$BGBLU$BWHT╔$REP╗$R"
	fi
	rep ' ' $((w - 2))
	NB+="$e[$((top + 1));${left}H$BGBLU$BWHT║$REP║$R$GRY░$R"
	for ((i = 0; i < ${#ls[@]}; i++)); do
		fld "${ls[i]}" $((w - 4))
		NB+="$e[$((top + 2 + i));${left}H$BGBLU$BWHT║ $B$FLD$R$BGBLU$BWHT ║$R$GRY░$R"
	done
	fld "$hint" $((w - 4))
	NB+="$e[$((top + 2 + ${#ls[@]}));${left}H$BGBLU$BWHT║ $BCYN$FLD$BWHT ║$R$GRY░$R"
	rep ═ $((w - 2))
	NB+="$e[$((top + 3 + ${#ls[@]}));${left}H$BGBLU$BWHT╚$REP╝$R$GRY░$R"
	rep ░ "$w"
	NB+="$e[$((top + 4 + ${#ls[@]}));$((left + 1))H$GRY$REP$R"
	((${NB_ONLY:-0})) || printf '%s' "$NB"
}
# notice TEXT: what a key just did, or why it couldn't: on the key bar, as flash says it. No
# box to Esc: the panel's own sections show how things stand.
NOTICES=()
notice() { flash "$1"; }
# notice_up: a notice shows, over the panel drawn as usual under it (draw paints it last): one
# is waiting, and nothing else has the screen (the loading box, a question being answered).
notice_up() { ((${#NOTICES[@]} && !LBOX && !ANSWERING)); }
# notice_box -> NB: the first notice's box, to paint over the frame. Wrapped to fit, at 70
# columns at most, as many lines as the terminal holds; made again only when the notice or
# the terminal's size changes.
notice_box() {
	local key="${TCOLS:-80} ${TLINES:-40} ${NOTICES[0]}" ww
	local -a WRAP=()
	[[ $key == "${NB_KEY:-}" ]] && return
	ww=$((${TCOLS:-80} - 10))
	((ww > 70)) && ww=70
	((ww < 20)) && ww=20
	help_wrap "${NOTICES[0]//\`/"'"}" "$ww" # help_wrap gives a backtick no room; here it takes one
	WRAP=(${WRAP[@]+"${WRAP[@]:0:${TLINES:-40} - 6}"})
	NB_ONLY=1 note_box "" "Esc closes" ${WRAP[@]+"${WRAP[@]}"}
	NB_KEY=$key
}
# notice_key KEY: a key while a notice shows. Only a lone Esc closes it (the next one, if any,
# shows then); any other key, an arrow's sequence too, is ignored. Ctrl-C quits the panel, as
# it does under the box.
notice_key() {
	local rest=""
	[[ $1 == "$e" ]] || return 0
	IFS= read -rsn1 -t 0.05 rest || true
	if [[ -z $rest ]]; then NOTICES=(${NOTICES[@]+"${NOTICES[@]:1}"}) PREV=() # the panel under it, whole again
	else IFS= read -rsn4 -t 0.02 _ || true; fi # the rest of the sequence
}
# G's box (act G). acc_look TTL ME: what it lists, read once when G is pressed: ACC_K, each
# one's kind (w waiting, g approved, d declined), ACC_I its id, ACC_L its words, ACC_E when it
# lapses (approved and declined: given + TTL), ACC_M 1 when it is ME's (NAME@HOST, the session
# selected, or ""): ME on either side, whole; one waiting on a linked computer, ME's name on
# either side and the computer ME's host (its own name for itself isn't the link's).
ACC_K=() ACC_I=() ACC_L=() ACC_E=() ACC_M=() ACC_IDS=() ACC_LABELS=() ACC_HI=0 ACC_HS=0 ACC_NG=0 ACC_ND=0 ACC_ME="" ACC_AT=0 PTSEL=""
acc_look() {
	local ttl=$1 me=$2 d f t ri rh a b g w m
	ACC_K=() ACC_I=() ACC_L=() ACC_E=() ACC_M=()
	for d in "$ASTATE"/intros/*/; do
		[[ -f $d/from ]] || continue
		f=$(head -n 1 "$d/from") t=$(head -n 1 "$d/to")
		clean f t
		m=0
		[[ -n $me && ($f == "$me" || $t == "$me") ]] && m=1
		ACC_K+=(w) ACC_I+=("i $(basename "$d")") ACC_L+=("${f:0:30} → ${t:0:30}") ACC_E+=("") ACC_M+=("$m")
	done
	# Then those waiting on a linked computer whose link works, by its name.
	remote_intros
	for ri in ${RINTROS[@]+"${RINTROS[@]}"}; do
		read -r rh a f t <<<"$ri"
		f=${f%@*} t=${t%@*}
		m=0
		[[ -n $me && $rh == "${me#*@}" && ($f == "${me%@*}" || $t == "${me%@*}") ]] && m=1
		ACC_K+=(w) ACC_I+=("r $a $rh") ACC_L+=("${f:0:30} → ${t:0:30}  on $rh") ACC_E+=("") ACC_M+=("$m")
	done
	while read -r g a b f t w _; do
		[[ $g =~ ^(allow|deny)$ && $w =~ ^[0-9]{1,12}$ ]] || continue
		clean f t
		m=0
		[[ -n $me && ($f == "$me" || $t == "$me") ]] && m=1
		[[ $g == allow ]] && g=g || g=d
		ACC_K+=("$g") ACC_I+=("$g $a $b") ACC_L+=("${f:0:30} → ${t:0:30}") ACC_E+=($((w + ttl))) ACC_M+=("$m")
	done < <(cat "$ASTATE/grants" 2>/dev/null)
}
# acc_build NOW -> ACC_IDS, ACC_LABELS: G's list at NOW. All that waits first, here and on linked
# computers, under WAITING whichever session is selected (ME's first); then approved and
# declined, with the time each has left; one with under a minute left isn't (it would read 0h
# 0m). ME's approved and declined first, their headings naming it, when it has any (ACC_HI lines
# from ACC_HS: pick's PHI and PHS); the others' after, as others. Two or more approved, or any
# declined (ACC_NG, ACC_ND), a last line removes them all.
acc_build() {
	local now=$1 i k p s l grp=0
	local -a on=()
	ACC_IDS=() ACC_LABELS=() ACC_HI=0 ACC_HS=0 ACC_NG=0 ACC_ND=0
	for i in "${!ACC_K[@]}"; do
		[[ -n ${ACC_E[i]} ]] && ((ACC_E[i] - now < 60)) && continue
		on+=("$i")
		[[ ${ACC_K[i]} != w ]] && ((ACC_M[i])) && grp=1
	done
	for p in 1 0; do
		for i in ${on[@]+"${on[@]}"}; do
			[[ ${ACC_K[i]} == w ]] && ((ACC_M[i] == p)) || continue
			((${#ACC_IDS[@]})) || ACC_IDS+=("") ACC_LABELS+=("${NOTE}WAITING")
			ACC_IDS+=("${ACC_I[i]}") ACC_LABELS+=("${ACC_L[i]}")
		done
	done
	ACC_HS=${#ACC_IDS[@]}
	for p in 1 0; do
		for k in g d; do
			s=""
			for i in ${on[@]+"${on[@]}"}; do
				[[ ${ACC_K[i]} == "$k" ]] || continue
				((!grp || ACC_M[i] == p)) || continue
				if [[ -z $s ]]; then
					[[ $k == g ]] && s=APPROVED || s=DECLINED
					if ((grp && p)); then s+=" · $ACC_ME, the session you selected"
					elif ((grp)); then s+=" · others"; fi
					ACC_IDS+=("") ACC_LABELS+=("$NOTE$s")
				fi
				l="${ACC_L[i]} · $(((ACC_E[i] - now) / 3600))h $(((ACC_E[i] - now) % 3600 / 60))m left"
				[[ $k == g ]] && ACC_NG=$((ACC_NG + 1)) || ACC_ND=$((ACC_ND + 1))
				ACC_IDS+=("${ACC_I[i]}") ACC_LABELS+=("$l")
			done
		done
		((grp)) || break
		((p)) && ACC_HI=$((${#ACC_IDS[@]} - ACC_HS))
	done
	((ACC_HI)) || ACC_HS=0
	if ((ACC_NG > 1 || ACC_ND)); then
		ACC_IDS+=("all")
		if ((ACC_ND)); then ACC_LABELS+=("Remove all grants and denies"); else ACC_LABELS+=("Remove all grants"); fi
	fi
}
# acc_tick: G's box's PTICK. Once a second, the list then: read otherwise, PITEMS, PHI, PHS, and
# PTSEL, where the line highlighted (pick_box's sel) is now, if it's still there.
acc_tick() {
	local was=${ACC_IDS[sel]:-} old="${ACC_LABELS[*]-}" i
	now_s
	((NOW != ACC_AT)) || return 1
	ACC_AT=$NOW
	acc_build "$NOW"
	[[ ${ACC_LABELS[*]-} != "$old" ]] || return 1
	PITEMS=(${ACC_LABELS[@]+"${ACC_LABELS[@]}"}) PHI=$ACC_HI PHS=$ACC_HS
	for i in "${!ACC_IDS[@]}"; do [[ -n $was && ${ACC_IDS[i]} == "$was" ]] && PTSEL=$i; done
	return 0
}
act() {
	# A key may draw over the panel (popup, prompt) and return early: repaint it whole. Keys
	# that only move the selection don't, so they keep the line-by-line redraw.
	case $1 in up | down | pgup | pgdn | home | end | J | K | [0-9]) ;; *) PREV=() ;; esac
	local id=${P_ID[SEL]:-} name=${P_NAME[SEL]:-${P_LOC[SEL]:-}} out
	# A heading selected: the keys for a pane wait for one.
	if [[ -n $HSEL ]]; then
		case $1 in o | O | m | M | n | N) notice "select one of ${HSEL}'s panes for that"; return ;; esac
	fi
	case $1 in
	o | O)
		# Panes on this computer only. On a linked computer's row O does nothing but say so:
		# focus moves only where you press O, never in tmux over there.
		[[ -n ${P_HOST[SEL]:-} ]] && { notice "O opens panes on this computer only"; return; }
		[[ -n $id ]] || return
		if [[ -n ${TMUX:-} ]]; then
			tm switch-client -t "$id" 2>/dev/null
			tm select-window -t "$id" 2>/dev/null
			tm select-pane -t "$id" 2>/dev/null
			[[ -n ${REVIVE_PANEL_POPUP:-} ]] && exit 0
		else
			tm select-window -t "$id" 2>/dev/null
			tm select-pane -t "$id" 2>/dev/null
			restore_term
			exec tmux attach -t "${P_LOC[SEL]%%:*}" 2>&1 # its messages on the screen again
		fi ;;
	m | M)
		[[ -n $id ]] || { [[ -n ${P_HOST[SEL]:-} ]] && notice "that pane has no name; name it on ${P_HOST[SEL]} to message it"; return; }
		# Written in a box, as long as it needs to be: several lines go as one message.
		edit_box "MESSAGE TO $name" "Enter sends · Alt-Enter new line · Esc closes" &&
			[[ -n ${REPLY//[[:space:]]/} ]] || { notice "message cancelled"; draw; return; }
		draw # the box goes at once: sending can take a while
		out=$("$ASAY" --from panel "$id" "$REPLY" 2>&1 | tail -n 1)
		notice "${out#agent-say: }" ;;
	n | N)
		if [[ -n ${P_HOST[SEL]:-} ]]; then
			# A pane on a linked computer: agent-say name runs there, over the link's ssh.
			local h=${P_HOST[SEL]} rid=${P_RID[SEL]:-} st
			[[ $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return
			[[ $rid =~ ^%[0-9]+$ ]] || { notice "on $h: can't tell which pane that is (update tmux-revive there)"; return; }
			ask "New name for $name on $h:" || { notice "rename cancelled"; return; }
			# The same letters a name may have there, so no quote or shell character gets through.
			[[ $REPLY =~ ^[A-Za-z0-9][A-Za-z0-9_.:+=-]*$ ]] || { notice "that can't be a name: use letters, digits and . _ - : + ="; return; }
			flash "naming it on $h…"; draw
			out=$(remote_run "$h" name "$rid" "$REPLY" | tail -c 4096)
			st=$?
			out=$(grep -v '^[[:space:]]*$' <<<"$out" | head -n 1)
			clean out
			out=${out#agent-say: } out=${out:0:120}
			if ((st == 124 || st == 255)); then notice "on $h: couldn't be reached to rename"
			else notice "on $h: ${out:-rename failed}"; fi
			((st == 0)) && SEL_ID="$REPLY@$h" # the row goes by its new name
			RFETCH_T[$h]=0 # and ask it for its rows again, to show it
			return
		fi
		[[ -n $id ]] || return
		ask "New name for $name:" || { notice "rename cancelled"; return; }
		out=$(AGENT_SAY_PANE=$id "$ASAY" name "$REPLY" 2>&1 | head -n 1)
		notice "${out#agent-say: }" ;;
	b | B)
		# Every step of this B (its key shown, the link, a login) shares one ssh-keyscan of the
		# host: each scan is a connection that never logs in, which servers count against you.
		export AGENT_SAY_SCAN_ID="b$$$RANDOM$SECONDS"
		# What needs you first, under NEEDS YOU: links waiting for their login, then those paused
		# or failing, the selected server's first. Then the selected server's line, in green
		# under a heading naming it (PHI lines from PHS): its heading's host, else its pane's
		# linked computer, else where that pane has ssh open. Then the rest, under OTHERS when a
		# section is above them: every ssh host not linked yet (the selected pane's first), then
		# the working links. Then, apart (a blank line when there are sections), "Unlink all"
		# when two or more are linked (all: them) and "other host...". With no section above
		# the rest, no headings. U on a link's line unlinks it (kr: those lines).
		local hosts=() labels=() seen=" " h i j d why pass l kr=" " hint="" all=() srv=${HSEL:-${P_HOST[SEL]:-${P_SSH[SEL]:-}}} p mine phs=0 phi=0
		local -a eh=() el=() ek=() en=() # each line's host, words, 1 when a link (U), 1 when it needs you
		for d in "$ASTATE"/links/*/; do
			[[ -f $d/on && -f $d/login ]] || continue
			h=$(basename "$d")
			[[ $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || continue
			seen+="$h " eh+=("$h") el+=("$h  · needs login: type its password") ek+=(1) en+=(1)
		done
		for j in -1 "${!P_SSH[@]}"; do
			((j < 0)) && i=$SEL || i=$j
			h=${P_SSH[i]:-}
			[[ -n $h && $seen != *" $h "* ]] && ! linked "$h" || continue
			seen+="$h " eh+=("$h") el+=("$h  · ssh in ${P_NAME[i]:-${P_LOC[i]}}") ek+=(0) en+=(0)
		done
		for i in "${!X_SSH[@]}"; do
			h=${X_SSH[i]}
			[[ $seen != *" $h "* ]] && ! linked "$h" || continue
			seen+="$h " eh+=("$h") el+=("$h  · ssh in ${X_WHERE[i]}") ek+=(0) en+=(0)
		done
		for pass in error ok; do
			for d in "$ASTATE"/links/*/; do
				h=$(basename "$d")
				[[ -f $d/on && $seen != *" $h "* && $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || continue
				why=$(head -n 1 "$d/error" 2>/dev/null)
				why=${why% · [LB] to try again} # L: what agent-say wrote before B
				clean why
				l=""
				if [[ $pass == error && -f $d/paused ]]; then l="$h  · ${why:0:40} · try again"
				elif [[ $pass == error && -n $why ]]; then l="$h  · ${why:0:40} · link again"
				elif [[ $pass == ok && -z $why ]]; then l="$h  · linked · link again"; fi
				[[ -n $l ]] || continue
				seen+="$h " eh+=("$h") el+=("$l") ek+=(1)
				[[ $pass == error ]] && en+=(1) || en+=(0)
			done
		done
		for p in 1 0; do
			for i in "${!eh[@]}"; do
				mine=0; [[ ${eh[i]} == "$srv" ]] && mine=1
				((en[i] && mine == p)) || continue
				((${#hosts[@]})) || hosts+=("") labels+=("${NOTE}NEEDS YOU")
				((ek[i])) && kr+="${#hosts[@]} "
				hosts+=("${eh[i]}") labels+=("${el[i]}")
			done
		done
		for i in "${!eh[@]}"; do
			((!en[i])) && [[ ${eh[i]} == "$srv" ]] || continue
			phs=${#hosts[@]} phi=2
			hosts+=("") labels+=("$NOTE$srv, the server you selected")
			((ek[i])) && kr+="${#hosts[@]} "
			hosts+=("${eh[i]}") labels+=("${el[i]}")
		done
		p=${#hosts[@]}
		for i in "${!eh[@]}"; do
			((!en[i])) && [[ ${eh[i]} != "$srv" ]] || continue
			((p && ${#hosts[@]} == p)) && hosts+=("") labels+=("${NOTE}OTHERS")
			((ek[i])) && kr+="${#hosts[@]} "
			hosts+=("${eh[i]}") labels+=("${el[i]}")
		done
		((p)) && hosts+=("") labels+=("$NOTE") # the last two apart from any section
		for d in "$ASTATE"/links/*/; do
			h=$(basename "$d")
			[[ -f $d/on && $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] && all+=("$h")
		done
		((${#all[@]} > 1)) && hosts+=("*") labels+=("Unlink all") # "*": no host is named that
		hosts+=("") labels+=("other host… (type its name)")
		[[ $kr != " " ]] && hint="↑↓ choose · Enter picks · U unlinks · Esc closes"
		PHI=$phi PHS=$phs PKEYS=u PKROWS=$kr PHINT=$hint pick "ATTACH SERVERS" ${labels[@]+"${labels[@]}"} || return
		h=${hosts[PICKED]}
		[[ $PKEY == u ]] && { unlink_host "$h"; return; }
		if [[ $h == "*" ]]; then
			pick "UNLINK ALL ${#all[@]} COMPUTERS?" "${NOTE}Each computer is unlinked in turn." \
				"${NOTE}Any that can't be reached are listed." "No, keep them" "Yes, unlink all ${#all[@]}" && ((PICKED == 3)) || return
			unlink_all ${all[@]+"${all[@]}"}
			return
		fi
		if [[ -z $h ]]; then
			ask "Host to link (as you'd type after ssh):" || return
			h=$REPLY
			[[ $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { flash "not a host name: $h"; return; }
		fi
		# A link whose login dropped: its key was confirmed when it was linked (and the link
		# checks it still), so only the login is asked for. LINKS then shows how it went.
		if linked "$h" && [[ -f $ASTATE/links/$h/login ]]; then
			flash "logging in to $h…"; draw
			login_window "$h"
			FLASH=""
			return
		fi
		# A link there already (working or not): link it again, fresh, with the key ssh uses for it
		# now, or unlink it. Nothing changes until you say which.
		# A link stopped on a failure is tried again, once, with the key it has (should another key
		# answer, you are shown that one, as below).
		# A link not on the link key yet can move to it: linked again as it is, with no unlink,
		# which puts the key's line there over the login it links with (agent-say's key_setup).
		local again="" was="" usekey="" kl kline
		local -a lopts=()
		if linked "$h" && [[ -f $ASTATE/links/$h/paused ]]; then
			flash "trying $h again…"; draw
		elif linked "$h"; then
			lopts=("No, leave it as is" "Yes, link $h again" "Unlink $h")
			[[ -f $ASTATE/links/$h/linkkey ]] || lopts+=("Use the link key for $h")
			pick "LINK $h AGAIN?" "${NOTE}It unlinks, then links again with the key ssh uses now." ${lopts[@]+"${lopts[@]}"} &&
				((PICKED > 1)) || return
			((PICKED == 3)) && { unlink_host "$h"; return; }
			if ((PICKED == 4)); then usekey=1; flash "moving $h to the link key…"; draw
			else again=1 was=$(cat "$ASTATE/links/$h/fingerprint" 2>/dev/null); fi
		fi
		# Its host key, found the way ssh itself has it: the one in your known_hosts, else the one
		# your open ssh connection to it uses, else (a host never connected to) the one ssh-keyscan
		# shows first, of the type ssh would pick. You only say yes or no to linking, Yes first; a
		# key that changed since you linked it has No first, so Enter alone doesn't take it.
		flash "reading $h's host key…"; draw
		# What link is told: the keys shown here (--fingerprint), so it is bound to exactly those,
		# never to what it might scan a moment later; or, linking with no key found, that none is
		# to be taken (--no-key). A relink gives none: it keeps the one recorded, and refuses another.
		local -a keys=() largs=() yn=() notes=()
		local k linked_msg="" note title first
		read_host_keys "$h" ${again:+--fresh}
		keys=(${KEYS[@]+"${KEYS[@]}"})
		PREV=()
		if [[ $KEY_STATE == recorded ]]; then
			linked_msg="relinked $h with the key you confirmed"
		else
			# Yes first, but for a key that changed (it could be someone in between). One read through
			# your open connection, or shown by ssh-keyscan, is whatever answers there says: seen for
			# the first time, to check.
			title="LINK $h?" yn=("Yes, link $h" "No, don't link $h") first=""
			case $KEY_STATE in
				trusted) note="key from your known_hosts" ;;
				live) note="key read through your open ssh connection" first=1 ;;
				changed) note="its key now" title="WARNING: $h's HOST KEY CHANGED since you linked it" yn=("${yn[1]}" "${yn[0]}") ;;
				*) note="new host: first key seen" first=1 ;;
			esac
			# Linked before, and none of the keys you confirmed then is among these: say so, whatever
			# vouches for them now (your known_hosts too may have changed).
			if [[ -n $was ]] && ((${#keys[@]})) && ! grep -qxF -f <(printf '%s\n' ${keys[@]+"${keys[@]}"}) <<<"$was"; then
				title="WARNING: $h's HOST KEY CHANGED since you linked it" yn=("No, don't link $h" "Yes, link $h")
			fi
			if ((${#keys[@]})); then note+=": ${keys[0]}"; else note="no key found (not in known_hosts, no answer to ssh-keyscan)" first=""; fi
			notes=("$NOTE$note")
			[[ -n $first ]] && notes+=("${NOTE}First time we see this key, so check it matches your server.")
			pick "$title" ${notes[@]+"${notes[@]}"} ${yn[@]+"${yn[@]}"} || { FLASH=""; return; }
			PICKED=$((PICKED - ${#notes[@]} + 1))
			[[ ${yn[PICKED - 1]} == Yes* ]] || { FLASH=""; return; }
			if [[ $KEY_STATE == trusted ]]; then
				for k in ${keys[@]+"${keys[@]}"}; do largs+=(--fingerprint "$k"); done
				linked_msg="linked to $h with the key from your known_hosts: ${keys[0]}"
			elif ((${#keys[@]})); then
				keys=("${keys[0]}")
				largs=(--yes --fingerprint "${keys[0]}")
				[[ $KEY_STATE == live ]] && linked_msg="linked to $h with the key its open ssh connection uses: ${keys[0]}"
			else
				largs=(--yes --no-key)
			fi
			KEY_STATE=given
		fi
		if [[ -n $again ]]; then
			flash "unlinking $h…"; draw
			timeout 30 "$ASAY" unlink "$h" >/dev/null 2>&1
			rm -f "$RDIR/$h.rows"
		fi
		flash "linking $h…"; draw
		link_out() { # what link said: all of it (LOUT), and the line to show (out)
			LOUT=$(timeout 30 "$ASAY" link "$h" "$@" </dev/null 2>&1)
			out=$(grep -E '^(linked to|agent-say:)' <<<"$LOUT" | grep -v '^agent-say: WARNING' | head -n 1)
		}
		link_out ${largs[@]+"${largs[@]}"}
		# Relinked, and turned away for its key: another key answers to it now. You see that one,
		# warned, and the link is bound to it only if you pick it here (by its fingerprint).
		if [[ $LOUT == *"check it, then link again and confirm the new key"* ]]; then
			read_host_keys "$h" --new
			keys=(${KEYS[@]+"${KEYS[@]}"})
			((${#keys[@]})) || { flash "$h's host key isn't the one you confirmed, and ssh-keyscan shows no other, so it's not linked"; return; }
			pick "WARNING: $h's HOST KEY CHANGED since you linked it" "${NOTE}its key now: ${keys[0]}" "No, don't link $h" "Yes, link $h" &&
				((PICKED == 2)) || { FLASH=""; return; }
			keys=("${keys[0]}") KEY_STATE=changed linked_msg=""
			largs=(--yes --fingerprint "${keys[0]}")
			flash "linking $h…"; draw
			link_out ${largs[@]+"${largs[@]}"}
		fi
		# A host that wants a password: you log in once, in a popup, and the link is made over
		# that login. The password can only go to a computer holding a key you just confirmed
		# (agent-say's login checks it strictly before ssh asks), so none confirmed, no login.
		# Relinked, it is the key the link recorded (login_window with none given takes that).
		if [[ $out == *"$h needs a login"* ]]; then
			((${#keys[@]})) || { flash "no host key of $h to confirm, so no password is sent to it; not linked"; return; }
			[[ $KEY_STATE == recorded ]] && keys=()
			flash "logging in to $h…"; draw
			login_window "$h" ${keys[@]+"${keys[@]}"} || { flash "not logged in to $h; not linked"; return; }
			flash "linking $h…"; draw
			link_out ${largs[@]+"${largs[@]}"}
		fi
		clean out
		[[ -n $linked_msg && $out == "linked to "* ]] && out=$linked_msg
		# What came of the link key (key_setup): said instead, when moving to it was what you
		# asked; and a line it couldn't put there itself, shown whole for you to place.
		kl=$(grep -m 1 '^link key: ' <<<"$LOUT") kline=$(grep -m 1 '^link key line, ' <<<"$LOUT")
		clean kl kline
		if [[ -n $usekey && -n $kl ]] && [[ $out == "linked to "* || ( -n $linked_msg && $out == "$linked_msg" ) ]]; then
			out=${kl#link key: }
		fi
		if [[ -n $kline ]]; then
			local -a kn=("${NOTE}${kl#link key: }" "$NOTE")
			while [[ -n $kline ]]; do kn+=("$NOTE${kline:0:70}"); kline=${kline:70}; done
			pick "LINK KEY FOR $h" ${kn[@]+"${kn[@]}"} "OK" || true
		fi
		# Linked, LINKS shows it; tried once and failed, LINKS shows why. Anything else (a link
		# that never got made, what came of the link key) is said on the bar.
		if [[ $out == "linked to "* || ( -n $linked_msg && $out == "$linked_msg" ) || -f $ASTATE/links/$h/paused ]]; then FLASH=""
		else flash "${out#agent-say: }"; fi ;;
	u | U) upd_show ;;
	g | G | i | I) # I: the key it had before, kept so it still works
		# Access: agents on two linked computers asking to talk through this one (waiting), those
		# you let (approved) and those you turned away (declined). Only here, by a key you press,
		# can two of them be let talk. An approval or a decline lasts SESSION_TTL (a day) from
		# when it was given (or refreshed); agent-say clears what has lapsed first. A decline
		# cleared here, the pair's next message asks you again.
		# The selected session's (its row's NAME@HOST, as draw_panes says grant) first, drawn apart;
		# a linked computer's heading selected is no session. The times count down while it's open.
		local d f t txt g a b ttl ng nd ad="" ri
		ttl=$(timeout 10 "$ASAY" _cull 2>/dev/null)
		[[ $ttl =~ ^[1-9][0-9]{0,9}$ ]] || ttl=86400
		ACC_ME=""
		[[ -z $HSEL && -n ${P_NAME[SEL]:-} ]] && ACC_ME="${P_NAME[SEL]}@${P_HOST[SEL]:-${AGENT_SAY_HOST:-$HOST}}"
		acc_look "$ttl" "$ACC_ME"
		now_s
		ACC_AT=$NOW
		acc_build "$NOW"
		((${#ACC_IDS[@]})) || return
		PTICK=acc_tick PHI=$ACC_HI PHS=$ACC_HS pick "LINK AGENTS TOGETHER" ${ACC_LABELS[@]+"${ACC_LABELS[@]}"} || return
		# What the box showed when it was picked from (PTICK keeps them so).
		local -a ids=(${ACC_IDS[@]+"${ACC_IDS[@]}"}) labels=(${ACC_LABELS[@]+"${ACC_LABELS[@]}"})
		ng=$ACC_NG nd=$ACC_ND
		((nd)) && ad=" and denies"
		read -r g a b <<<"${ids[PICKED]}"
		if [[ $g == all ]]; then
			# No first, so a bare Enter takes nothing away. Each pair once: revoke takes it both ways.
			local -a an=()
			((ng)) && an+=("${NOTE}Approved agents can't message until you approve them again.")
			((nd)) && an+=("${NOTE}Declined agents can ask again.")
			an+=("${NOTE}Pending ones stay pending.")
			local yes="Yes, remove all $((ng + nd))"
			((ng + nd > 1)) || yes="Yes, remove it"
			pick "REMOVE ALL GRANTS${ad^^}?" ${an[@]+"${an[@]}"} "No, keep them" "$yes" && ((PICKED == ${#an[@]} + 1)) || { PREV=(); return; }
			local x bad=""
			local -A gone=()
			for x in ${ids[@]+"${ids[@]}"}; do
				read -r g a b <<<"$x"
				[[ $g =~ ^[gd]$ && -z ${gone["$a $b"]:-} && -z ${gone["$b $a"]:-} ]] || continue
				gone["$a $b"]=1
				out=$("$ASAY" revoke "$a" "$b" 2>&1) || [[ -n $bad ]] || bad=${out##*$'\n'}
			done
			out="Removed $ng grants"
			((nd)) && out="Removed all grants and denies"
			out=${bad:-$out}
		elif [[ $g == r ]]; then
			# Waiting on a linked computer (a is its id, b the computer): the same box, and the
			# same code popup to approve; agent-say answers it there, over the link.
			f="" t=""
			remote_intros
			for ri in ${RINTROS[@]+"${RINTROS[@]}"}; do [[ $ri == "$b $a "* ]] && read -r _ _ f t <<<"$ri"; done
			[[ -n $f ]] || return
			pick "${f:0:24} → ${t:0:24}" "${NOTE}on $b" "Approve" "Deny" || { PREV=(); return; }
			if ((PICKED == 1)); then
				code_popup "Allow $f to talk with $t?" allow remote_approve "$b" "$a" || return
				out=$CP_OUT
				PREV=()
				[[ -n $out ]] || out="not approved: the code didn't match, so it's still waiting"
			else
				out=$("$ASAY" _remote-answer "$b" "$a" deny 2>&1 | tail -n 1)
			fi
		elif [[ $g == i ]]; then
			d="$ASTATE/intros/$a"
			[[ $a =~ ^[0-9a-f]{32}$ && -f $d/from ]] || return
			f=$(head -n 1 "$d/from") t=$(head -n 1 "$d/to") txt=$(head -c 180 "$d/intro")
			clean f t txt
			# Its words (three lines at most), then the two choices. Approving takes a code typed
			# back in a popup, so agents on other computers can't approve it (one running as you
			# here could), and neither can a stray Enter here.
			labels=()
			# First, why it asks: one short line agent-say kept (its --why, or how its message
			# opens). When both wrote first, the other way's too (by its names, as agent-say's
			# intros_between finds it), the earlier one first.
			local wd wy wf wt wc wl=()
			for wd in "$d" "$ASTATE"/intros/*/; do
				((${#wl[@]} < 2)) || break
				wy="" wf="" wt="" wc=0
				{ read -r wf <"$wd/from"; read -r wt <"$wd/to"; read -r wc <"$wd/created"; } 2>/dev/null || true
				clean wf wt
				[[ $wd == "$d" ]] || [[ $wf == "$t" && $wt == "$f" ]] || continue
				{ read -r wy <"$wd/why"; } 2>/dev/null || wy=$(head -c 60 "$wd/intro" 2>/dev/null)
				clean wy
				((${#wy} > 80)) && wy="${wy:0:79}…"
				[[ $wc =~ ^[0-9]+$ ]] || wc=0
				wl+=("$wc${NOTE}${wf%@*}${NOTE}$wy")
			done
			if ((${#wl[@]} == 1)); then labels+=("${NOTE}why: ${wl[0]##*"$NOTE"}")
			elif ((${#wl[@]} == 2)); then
				((${wl[1]%%"$NOTE"*} < ${wl[0]%%"$NOTE"*})) && wl=("${wl[1]}" "${wl[0]}")
				for wd in ${wl[@]+"${wl[@]}"}; do wd=${wd#*"$NOTE"}; labels+=("${NOTE}why (${wd%%"$NOTE"*}): ${wd#*"$NOTE"}"); done
			fi
			wc=${#labels[@]}
			while [[ -n $txt ]] && ((${#labels[@]} < wc + 3)); do labels+=("$NOTE${txt:0:60}"); txt=${txt:60}; done
			# Not the tab that asked (its computer reports another one by that name, or no agent
			# in it): what it sent is from a conversation that's over.
			local fs="" cur=""
			{ read -r fs <"$d/from-session"; } 2>/dev/null || true
			if [[ $fs == s:* && ${f#*@} =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
				cur=$(awk -v n="${f%@*}" '$1 == n {print $2; exit}' "$ASTATE/links/${f#*@}/sessions" 2>/dev/null)
				[[ "s:$cur@${f#*@}" == "$fs" ]] || labels+=("$NOTE${f%@*} has changed since asking")
			fi
			local nt=${#labels[@]}
			pick "${f:0:24} → ${t:0:24}" ${labels[@]+"${labels[@]}"} "Approve" "Deny" || { PREV=(); return; } # PREV: all of it drawn again over the box
			if ((PICKED == nt)); then
				code_popup "Allow $f to talk with $t?" allow approve "$a" || return
				out=$CP_OUT
				PREV=()
				[[ -n $out ]] || out="not approved: the code didn't match, so it's still waiting"
			else
				out=$("$ASAY" _intro deny "$a" 2>&1 | tail -n 1)
			fi
		elif [[ $g == d ]]; then
			# Keep first, so a bare Enter takes nothing away. No code: clearing a decline only
			# lets the pair ask again.
			local l=${labels[PICKED]%% · *}
			pick "${labels[PICKED]:0:60}" "Keep" "Clear" && ((PICKED == 1)) || { PREV=(); return; }
			out=$("$ASAY" revoke "$a" "$b" 2>&1) && out="cleared: $l"
			out=${out##*$'\n'}
		else
			# Refresh first, so a bare Enter takes nothing away.
			local l=${labels[PICKED]%% · *} lt=${labels[PICKED]:0:60}
			pick "$lt" "Refresh" "Remove" || { PREV=(); return; }
			if ((PICKED == 0)); then
				# The same code popup as Approve: no agent can refresh its own access.
				code_popup "Refresh $l for another day?" refresh grant_refresh "$a" "$b" || return
				out=$CP_OUT
				PREV=()
				if [[ $out == refreshed:* ]]; then out="refreshed: $l · $((ttl / 3600))h left"
				elif [[ -z $out ]]; then out="not refreshed: the code didn't match"; fi
			else
				out=$("$ASAY" revoke "$a" "$b" 2>&1) && out="removed: $l"
			fi
			out=${out##*$'\n'}
		fi
		PREV=() # the boxes drawn over, all of it again
		flash "${out#agent-say: }" ;;
	p | P) PEEK=$((!PEEK)) PEEK_SEL=${P_ID[SEL]:-} PEEK_ALL=0 ;;
	# Enter: on a linked computer's heading, fold it to that line (or open it again); on a pane
	# asking a question, answer it.
	enter)
		if [[ -n $HSEL ]]; then fold_toggle "$HSEL"; [[ -n ${FOLD[$HSEL]:-} ]] || PO=$((1 << 30)) # opened: its panes into view, under its heading
		elif [[ ${P_STATE[SEL]:-} == asking ]]; then answer; fi ;;
	# f: fold the selected pane's linked computer to its heading, which the selection moves to
	# (on a folded heading, open it again, as Enter does).
	f)
		if [[ -n $HSEL ]]; then act enter; return
		elif [[ -z ${P_HOST[SEL]:-} ]]; then return; fi
		fold_toggle "${P_HOST[SEL]}" && HSEL=${P_HOST[SEL]} ;;
	# F, a shortcut the help page tells of, not the bar: fold every linked computer (never
	# this one), or, with all of them folded already, open them all. A selection inside one folded moves to its heading.
	F)
		local -A seen=()
		local h all=1
		for h in ${P_HOST[@]+"${P_HOST[@]}"}; do [[ -n $h ]] && seen[$h]=1; done
		((${#seen[@]})) || return
		for h in "${!seen[@]}"; do [[ -n ${FOLD[$h]:-} ]] || all=0; done
		for h in "${!seen[@]}"; do ((all)) || [[ -z ${FOLD[$h]:-} ]] && fold_toggle "$h"; done
		if ((all)); then HSEL=""
		elif [[ -n ${P_HOST[SEL]:-} ]]; then HSEL=${P_HOST[SEL]}; fi ;;
	a | A)
		SCENE=$(((SCENE + 1) % ${#SCENES[@]})) ;; # ART's title names it
	s | S)
		if "$BASH" "$REVIVE_ROOT/scripts/save.sh" manual >/dev/null 2>&1; then notice "saved"; else notice "save failed (see: tmux-revive log)"; fi ;;
	# D: detach this tmux (the client looking at the panel), once you've said yes. Everything
	# keeps running, and a snapshot is taken on detach, so it comes back after a reboot too.
	d | D)
		PREV=(); draw
		pick "DETACH TMUX?" "${NOTE}This session will restore even after reboot." "No, stay" "Yes, detach" &&
			((PICKED == 2)) || { PREV=(); notice "detach cancelled"; return; }
		PREV=()
		tm detach-client 2>/dev/null || notice "couldn't detach" ;;
	q | Q) exit 0 ;;
	'?') help_view ;; # quoted: a bare ? would match every key
	# A digit N goes to window N, as the # column and tmux's status bar number it: the first pane
	# on this computer, top of the list down, whose window is N (with several sessions, the
	# first session listed that has one). None there: the selection stays. 0 is window 10 when
	# there's no window 0 (windows numbered from 1, as on a keyboard's row). Windows 11 and up,
	# and linked computers' panes, are reached with the arrows (or j and k).
	[0-9])
		local w n=$1
		if [[ $n == 0 ]]; then
			n=10
			for w in "${!P_ID[@]}"; do [[ -z ${P_HOST[w]} && ${P_WP[w]%%.*} == 0 ]] && { n=0; break; }; done
		fi
		for w in "${!P_ID[@]}"; do
			[[ -z ${P_HOST[w]} && ${P_WP[w]%%.*} == "$n" ]] && { SEL=$w HSEL=""; break; }
		done ;;
	up | down | pgup | pgdn | home | end) scroll "$1" ;;
	# J: the focus to the next window drawn, round to the first (K: the one before).
	J) tab_next; FOCUS=$NEXTW ;;
	K) tab_next 3; FOCUS=$NEXTW ;;
	esac
	SEL_ID=${P_ID[SEL]:-}
}
# scroll KEY: up, down, pgup, pgdn, home or end in the focused window. In PANES they move the
# selection, a folded computer's heading included, and the view follows it; the arrows go
# round (up from the first row is the last). Elsewhere they scroll; draw keeps each view in
# range.
scroll() {
	local pg=$((WH[FOCUS] > 1 ? WH[FOCUS] - 1 : 1)) d k i j
	case $1 in up) d=-1 ;; down) d=1 ;; pgup) d=-pg ;; pgdn) d=pg ;; home) d=-100000 ;; end) d=100000 ;; esac
	case $FOCUS in
	0)
		panes_rows
		nav_at
		k=${#NAV[@]}
		((k)) || return
		if [[ $1 == up || $1 == down ]]; then
			i=$NAT
			for ((j = 0; j < k; j++)); do i=$(((i + d + k) % k)); nav_stop "$i" && break; done # an open heading isn't a stop
			nav_go "$i" "$d"
		else
			nav_go $((NAT + d)) $((d > 0 ? 1 : -1))
		fi ;;
	1) PB=$((PB - d)) ;; # up is further back
	2) MO=$((MO + d)) MMAN=1; [[ $1 == end ]] && MMAN=0 ;; # End: the newest again, and kept there
	3) SO=$((SO + d)) ;;
	esac
}

restore_term() {
	[[ -n ${STTY_SAVED:-} ]] && stty "$STTY_SAVED" 2>/dev/null
	printf '%s' "$e[?25h$e[?1049l"
}

# Dial-up welcome, the first time the panel opens on a tmux server (REVIVE_PANEL_SPLASH=1
# always shows it, 0 never). Any key skips it. Returns 1 once skipped.
splash() {
	local rows cols top left i c t
	rows=$(tput lines 2>/dev/null || echo 30) cols=$(tput cols 2>/dev/null || echo 80)
	top=$(((rows - 13) / 2)) left=$(((cols - 44) / 2))
	((top < 1)) && top=1
	((left < 1)) && left=1
	printf '%s' "$e[2J"
	for i in 0 1 2 3 4 5; do printf '%s' "$e[$((top + i));${left}H${BIG_ROWS[i]}"; done
	pause() { ! IFS= read -rsn1 -t "$1" _; }
	typed() { # typed ROW COLOUR TEXT: one character at a time, like a slow modem
		printf '%s' "$e[$1;${left}H$2"
		for ((c = 0; c < ${#3}; c++)); do printf '%s' "${3:c:1}"; pause 0.02 || return 1; done
		printf '%s' "$R"
	}
	t=$((top + 8))
	typed $t "$GRY" "ATDT 1-800-REVIVE" && pause 0.3 &&
		typed $((t + 1)) "$GRY" "RINGING..." && pause 0.4 &&
		typed $((t + 2)) "$B$BGRN" "CONNECT 33600/ARQ/V.42bis" && pause 0.25 &&
		typed $((t + 4)) "$B$BCYN" "Welcome to the tmux-revive BBS, ${USER:-friend}!" && pause 0.9
	printf '%s' "$e[2J"
}

# lbox_spin: while the loading box is up, a step of the first look moves its spinner on, so the
# box stays alive through a slow look.
lbox_spin() {
	((LBOX)) && [[ -n $LBOX_AT ]] || return 0
	printf '%s' "$e[${LBOX_AT% *};${LBOX_AT#* }H$BGBLU$BCYN${SPIN[++LBOX_SPIN % 4]}$R"
}

# The loading box: right after tmux starts, agents still starting show --- for a while, and a
# look at every pane is slow on a machine that busy. A box over the panel says it is loading,
# with a bar of what is ready, until it all is: the restore tmux starts with is done, each
# Claude Code here has written its record (one that hasn't 2 minutes after it started, or that
# this user can't look into, never will), and each linked computer has sent its rows (or a
# minute has gone). No key closes it; q still quits the panel. Once per panel, never again
# after it closes. REVIVE_PANEL_LOADBOX=1 shows it however long tmux has run, 0 never.
LBOX=0 LBOX_ARMED=0 LBOX_T0=0 LBOX_AT="" LBOX_SPIN=0 LB_DONE=0 LB_TOT=0 LB_UP="" LB_RS="" LB_DN=""
declare -a A_LOAD=()
# lbox_marks: when tmux started, and the restore's marks (@revive-restoring while it works,
# @revive-done once it is over), at the start of each look while the box may still open: read
# before the panes, so a restore that ends during the look can't pass for done with its last
# panes not in it.
lbox_marks() {
	((ONCE || ROWS || PEEKMODE || KEYSMODE || PASTEMODE || SHOWMODE || ASKMODE || RUNMODE)) || [[ ${REVIVE_PANEL_LOADBOX:-} == 0 ]] && return 0
	((LBOX_ARMED && !LBOX)) && return 0
	IFS=: read -r LB_UP LB_RS LB_DN < <(tm display-message -p '#{start_time}:#{@revive-restoring}:#{@revive-done}' 2>/dev/null)
	return 0
}
# lbox_young PID: started under 2 minutes ago, and this user can look into it.
lbox_young() {
	local st up
	[[ $1 =~ ^[0-9]+$ && -r /proc/$1/environ && -r /proc/$1/stat ]] || return 1
	read -r st </proc/"$1"/stat 2>/dev/null || return 1
	st=${st##*) } # the fields after its name, which may hold spaces
	read -ra st <<<"$st"
	read -r up _ </proc/uptime 2>/dev/null || return 1
	up=${up%.*}
	((up - ${st[19]:-0} / ${CLK:-100} < 120))
}
lbox_count() { # -> LB_TOT: agents here and linked computers, LB_DONE: those ready
	local i h
	local -A hs=()
	LB_TOT=0 LB_DONE=0
	# The restore still under way: marked so, or not begun in tmux's first 15 s (it starts as the
	# config loads); never past 3 minutes, as tmux-revive start waits for it.
	now_s
	if [[ $LB_UP =~ ^[0-9]+$ ]] && ((NOW - LB_UP <= 180)); then
		[[ $LB_RS == 1 ]] || { [[ $LB_DN != 1 ]] && ((NOW - LB_UP < 15)); } && ((++LB_TOT))
	fi
	for i in "${!P_ID[@]}"; do
		h=${P_HOST[i]:-}
		if [[ -n $h ]]; then
			[[ -n ${hs[$h]:-} ]] || { hs[$h]=1; ((++LB_TOT, ++LB_DONE)); }
			# Names only, its rows not in yet: still asking it, for a minute at most. Not while its
			# link isn't working (LUP): nothing is coming.
			[[ ${P_STATE[i]} == linked && ${LUP[$h]:-} == 1 && ${hs[$h]} == 1 ]] && ((SECONDS - LBOX_T0 < 60)) && { hs[$h]=2; ((--LB_DONE)); }
			continue
		fi
		((${P_AGENT[i]:-0})) || continue
		((++LB_TOT))
		[[ -n ${A_LOAD[i]:-} ]] && lbox_young "${A_LOAD[i]}" || ((++LB_DONE))
	done
}
lbox_off() { ((LBOX)) || return 0; LBOX=0 LBOX_AT="" PREV=(); }
# lbox_check: after each look. Arms the box at the first, then closes it once all is ready.
lbox_check() {
	if ((!LBOX_ARMED)); then
		LBOX_ARMED=1 LBOX_T0=$SECONDS
		case ${REVIVE_PANEL_LOADBOX:-} in
		0) return 0 ;;
		1) ;;
		*)
			now_s
			[[ $LB_UP =~ ^[0-9]+$ ]] && ((NOW - LB_UP <= 180)) || return 0 ;;
		esac
		lbox_count
		((LB_DONE < LB_TOT)) && LBOX=1
		return 0
	fi
	((LBOX)) || return 0
	lbox_count
	((LB_DONE >= LB_TOT)) && lbox_off
	return 0
}
# lbox_draw: the box, over what draw just put on the screen, framed as pick's.
lbox_draw() {
	local w=40 rows=${TLINES:-40} cols=${TCOLS:-80} top left title=LOADING d pl pw pf on
	((w > cols - 4)) && w=$((cols - 4))
	top=$(((rows - 6) / 2)) left=$(((cols - w) / 2))
	((top < 1)) && top=1
	((left < 1)) && left=1
	rep ═ $((w - ${#title} - 11))
	printf '%s' "$e[$top;${left}H$BGBLU$BWHT╔═$R$BLU░▒▓$BGBLU$B$BWHT $title $R$BLU▓▒░$BGBLU$BWHT$REP╗$R"
	rep ' ' $((w - 2))
	local blank=$REP
	printf '%s' "$e[$((top + 1));${left}H$BGBLU$BWHT║$blank║$R$GRY░$R"
	fld "Loading…" $((w - 8))
	printf '%s' "$e[$((top + 2));${left}H$BGBLU$BWHT║  $BCYN${SPIN[LBOX_SPIN % 4]}$BWHT $B$FLD$R$BGBLU$BWHT  ║$R$GRY░$R"
	LBOX_AT="$((top + 2)) $((left + 3))"
	printf '%s' "$e[$((top + 3));${left}H$BGBLU$BWHT║$blank║$R$GRY░$R"
	d=$LB_DONE
	((d > LB_TOT)) && d=$LB_TOT
	pl=" $d/$LB_TOT" pw=$((w - 6 - ${#pl}))
	pf=$((LB_TOT ? pw * d / LB_TOT : 0))
	rep █ "$pf"; on=$REP
	rep ░ $((pw - pf))
	printf '%s' "$e[$((top + 4));${left}H$BGBLU$BWHT║  $BCYN$on$CYN$REP$BWHT$pl  ║$R$GRY░$R"
	printf '%s' "$e[$((top + 5));${left}H$BGBLU$BWHT║$blank║$R$GRY░$R"
	rep ═ $((w - 2))
	printf '%s' "$e[$((top + 6));${left}H$BGBLU$BWHT╚$REP╝$R$GRY░$R"
	rep ░ "$w"
	printf '%s' "$e[$((top + 7));$((left + 1))H$GRY$REP$R"
}

# ------------------------------------------------------------------ snapshots (tests)
# REVIVE_PANEL_SNAP=save:FILE, with --once: after its two looks, FILE gets what draw reads that
# something else wrote (SNAP_VARS), and what draw would read from outside, read then
# (snap_look): the selected pane's screen, plain and coloured, or a linked one's peek, the
# messages, links and saves, and who waits for access. Its frame is drawn from those too.
# REVIVE_PANEL_SNAP=load:FILE draws from FILE alone, with no look at panes, files or other
# computers: the same snapshot is the same frame every time (test/panel-golden.sh, and the
# Rust panel's tests, which read the same file). The size is COLUMNS and LINES (100x40 without
# them); REVIVE_PANEL_SIZES="80x24 100x40" draws it at each of those instead, each after a line
# "--- 80x24".
# FILE is NUL-separated records, NAME INDEX VALUE, so any bytes survive: a variable's INDEX is
# empty, and an array has a record for each element. SNAP_VARS says which names are read back,
# and which are arrays (a) or associative (A), never the file; an array with no records is
# empty. SECONDS is draw's (SNAP_SECS, the tip and the flash's age), not the shell's.
SNAP=${REVIVE_PANEL_SNAP:-} SNAP_SECS="" MSG_INTRO=0
((ONCE)) && [[ $SNAP =~ ^(save|load):. ]] || SNAP=""
SNAP_VARS=(
	# What the looks gathered.
	a:P_ID a:P_LOC a:P_NAME a:P_APP a:P_STATE a:P_DIR a:P_GIT a:P_CPU a:P_MEM a:P_CTX a:P_AGENT
	a:P_SSH a:P_HOST a:P_RID a:P_WP a:P_USER a:P_INST a:P_ACCT a:P_SRV a:P_LIM a:P_LWHY s:P_GROUPS
	a:W_SINCE a:W_FROM a:W_REPLY a:X_SSH a:X_WHERE A:RVER A:ROWNER A:LUP A:FOLD a:CPU_HIST
	s:VERSION s:HOST s:SCENE s:TICK s:SECONDS
	# What draw reads from outside (snap_look).
	a:MSG s:MOLD s:MWAIT s:MSG_INTRO s:INTRO_ON a:SIDE a:INTROS
	s:SCREEN_ID a:SCREEN a:SCREEN_E s:RPEEK_FOR s:RPEEK_AT a:RPEEK
	# Where you are: the selection, the windows, the peek, the ? page, a flash, a question.
	s:SEL s:SEL_ID s:HSEL s:FOCUS a:WON s:PO s:PB s:PB_FOR s:MO s:SO s:MMAN
	s:PEEK s:PEEK_SEL s:PEEK_ALL s:HELP s:HELP_TOP s:FLASH s:FLASH_T
	# The notices waiting (the first in a box over the frame), and the loading box, which holds
	# them back (notice_up). Their box (NB, NB_KEY) is made from these and the size, never kept.
	a:NOTICES s:LBOX
	s:ANSWERING a:ATOP s:ATOP_BH a:QL s:QFREE s:QFREEN s:QON s:QEMPTY s:QHAS s:QSPIN
)
declare -A SNAP_T=()
for v in ${SNAP_VARS[@]+"${SNAP_VARS[@]}"}; do SNAP_T[${v#?:}]=${v%%:*}; done
snap_look() { # what draw would read from outside, read now (see above)
	local id=${P_ID[SEL]:-} h=${P_HOST[SEL]:-} rid=${P_RID[SEL]:-}
	SCREEN_ID="" SCREEN=() SCREEN_E=() RPEEK_FOR="" RPEEK_AT="" RPEEK=()
	if [[ -n $HSEL ]]; then
		: # a heading: no peek
	elif [[ -n $h ]]; then
		[[ $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && $rid =~ ^%[0-9]+$ ]] && { RPEEK_FOR="$h $rid"; peek_look "$h" "$rid" 60; }
	elif [[ -n $id ]]; then
		SCREEN_ID=$id
		mapfile -t SCREEN < <(tm capture-pane -p -t "$id" 2>/dev/null)
		mapfile -t SCREEN_E < <(tm capture-pane -e -p -t "$id" 2>/dev/null)
	fi
	intros_look
	# INTRO_ON (G on the key bar) is messages's when draw looks at the messages; while a
	# question hides them it is what it was, so it's kept as it was, and messages's as MSG_INTRO.
	local on=${INTRO_ON:-}
	messages
	links_saves
	MSG_INTRO=$INTRO_ON INTRO_ON=$on
}
snap_save() { # snap_save FILE: SNAP_VARS as they are now
	local v n
	for v in ${SNAP_VARS[@]+"${SNAP_VARS[@]}"}; do
		n=${v#?:}
		case $v in
		s:SECONDS) printf '%s\0\0%s\0' "$n" "$SNAP_SECS" ;;
		s:*) printf '%s\0\0%s\0' "$n" "${!n-}" ;;
		*) snap_put "$n" ;;
		esac
	done >"$1"
}
snap_put() { # snap_put ARRAY: a record for each element
	local _sp_k _sp_v _sp_ks
	eval "_sp_ks=(\"\${!$1[@]}\")"
	for _sp_k in ${_sp_ks[@]+"${_sp_ks[@]}"}; do
		eval "_sp_v=\${$1[\$_sp_k]}"
		printf '%s\0%s\0%s\0' "$1" "$_sp_k" "$_sp_v"
	done
}
snap_read() { # snap_read FILE -> SNAP_N, SNAP_K, SNAP_V: its records, for snap_apply
	local n k v
	SNAP_N=() SNAP_K=() SNAP_V=()
	[[ -f $1 && -r $1 ]] || return 1
	while IFS= read -r -d '' n && IFS= read -r -d '' k && IFS= read -r -d '' v; do
		SNAP_N+=("$n") SNAP_K+=("$k") SNAP_V+=("$v")
	done <"$1"
}
# snap_apply: SNAP_VARS as snap_read read them, every array emptied first. Before each frame:
# draw changes some of them (CPU_HIST, PO, PB_FOR, WON, ATOP...). A record that isn't in
# SNAP_VARS, or whose INDEX can't be that variable's, is passed over.
snap_apply() {
	local i n k t
	for n in ${SNAP_VARS[@]+"${SNAP_VARS[@]}"}; do [[ $n == s:* ]] || snap_set "${n#?:}"; done
	NB_KEY="" # the notice box is made again, from what's loaded
	for i in "${!SNAP_N[@]}"; do
		n=${SNAP_N[i]} k=${SNAP_K[i]}
		[[ $n =~ ^[A-Z][A-Z0-9_]*$ ]] || continue
		t=${SNAP_T[$n]:-}
		case $t in
		s) [[ -z $k ]] || continue
			if [[ $n == SECONDS ]]; then SNAP_SECS=${SNAP_V[i]}; else snap_set "$n" "" "${SNAP_V[i]}"; fi ;;
		a) [[ $k =~ ^[0-9]{1,9}$ ]] && snap_set "$n" "$k" "${SNAP_V[i]}" ;;
		A) [[ -n $k ]] && snap_set "$n" "$k" "${SNAP_V[i]}" ;;
		esac
	done
}
snap_set() { # snap_set ARRAY: empty it. snap_set NAME KEY VALUE: one element (KEY "": the variable)
	if (($# == 1)); then eval "$1=()"; elif [[ -z $2 ]]; then printf -v "$1" %s "$3"; else eval "$1[\$2]=\$3"; fi
}

# ------------------------------------------------------------------ main
if ((SHOWMODE)); then
	# Once asked for by another computer's J, to select a pane here and switch the client used
	# last to it. That moved focus away from whoever was working here, so it changes nothing
	# now; an older computer's J that asks says it couldn't show it.
	echo "panel.sh --show is no longer supported; nothing was changed" >&2
	exit 1
fi
if ((ASKMODE)); then
	# For daemon.sh's question alerts: the agent panes whose screen reads as asking, by the
	# same look the panel takes (screen_state), without the panel's git and CPU work.
	while read -r pid ppid args; do PCHILD[$ppid]+="$pid " PARGS[$pid]=$args; done < <(ps -ww -eo pid=,ppid=,args= 2>/dev/null)
	while IFS=$'\t' read -r id loc ppid0 name; do
		q=("$ppid0") kind=""
		while ((${#q[@]})) && [[ -z $kind ]]; do
			p=${q[0]} q=(${q[@]+"${q[@]:1}"})
			agent_kind "${PARGS[$p]:-}"
			kind=$AKIND
			# shellcheck disable=SC2206
			[[ -n ${PCHILD[$p]:-} ]] && q+=(${PCHILD[$p]})
		done
		[[ -n $kind ]] || continue
		screen_state "$id"
		[[ $LSTATE == asking ]] || continue
		clean loc name
		printf '%s\t%s\t%s\n' "$id" "$loc" "$name" # place before name: a name may be empty
	done < <(tm list-panes -a -F $'#{pane_id}\t#{session_name}:#{window_index}.#{pane_index}\t#{pane_pid}\t#{@agent}' 2>/dev/null)
	exit 0
fi
if ((RUNMODE)); then
	# For daemon.sh's finished alerts: each pane's shell, back at its prompt, or the program in
	# front of it, the panel's "running" (gather), left out when that program is an agent. The
	# process list every time: a shell running a script (bash backup.sh) is a program too.
	panes=$(tm list-panes -a -F $'#{pane_id}\t#{session_name}:#{window_index}.#{pane_index}\t#{pane_pid}\t#{pane_current_command}\t#{@agent}' 2>/dev/null)
	while read -r pid ppid args; do PCHILD[$ppid]+="$pid " PARGS[$pid]=$args; done < <(ps -ww -eo pid=,ppid=,args= 2>/dev/null)
	while IFS=$'\t' read -r id loc ppid0 cmd name; do
		[[ -n $id ]] || continue
		st=shell
		[[ $SHELLS == *" ${cmd#-} "* ]] && shell_job "$ppid0" && [[ -n $SJOB ]] && cmd=$SJOB
		if [[ $SHELLS != *" ${cmd#-} "* ]]; then
			st=program q=("$ppid0") kind=""
			while ((${#q[@]})) && [[ -z $kind ]]; do
				p=${q[0]} q=(${q[@]+"${q[@]:1}"})
				agent_kind "${PARGS[$p]:-}"
				kind=$AKIND
				# shellcheck disable=SC2206
				[[ -n ${PCHILD[$p]:-} ]] && q+=(${PCHILD[$p]})
			done
			[[ -n $kind ]] && continue
		fi
		clean loc cmd name
		printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$loc" "$st" "${cmd#-}" "$name" # name last: it may be empty
	done <<<"$panes"
	exit 0
fi
if ((ROWS)); then
	# CPU is measured between two looks. The look the last ask took, kept here, is the first
	# when it's from 1 to 60 s ago: then the CPU is over the time since (a panel asks every
	# 10 s), as this computer's own panel measures it between frames. Otherwise two looks 0.3 s
	# apart, in which an agent waiting at 1 or 2% rounds to nothing.
	rows_ticks_load "$RDIR/ticks"
	[[ -n $T_PREV ]] || { gather; sleep 0.3; }
	gather
	rows_ticks_save "$RDIR/ticks"
	NOW_S=${EPOCHSECONDS:-$(date +%s)}
	# First, its version on a line of its own: a panel that doesn't know the line skips it,
	# since a row must start with a pane id.
	[[ -n $VERSION ]] && printf '#version %s\n' "$VERSION"
	[[ $ME =~ $USER_RE ]] && printf '#owner %s\n' "$ME"
	for i in "${!P_ID[@]}"; do
		[[ ${P_STATE[i]} == self ]] && continue
		folder=${P_DIR[i]##*/}
		# The account its Claude Code or Codex is signed in to, on a line of its own as well, and
		# first, so the lines rows had before keep their places next to the row.
		[[ ${P_ACCT[i]:-} =~ ^[A-Za-z0-9._+-]{1,12}$ ]] && printf '#acct %s %s\n' "${P_ID[i]}" "${P_ACCT[i]}"
		# Whose pane it is, and whether that user has tmux-revive here, likewise.
		[[ ${P_USER[i]} =~ $USER_RE ]] && printf '#user %s %s %s\n' "${P_ID[i]}" "${P_USER[i]}" "${P_INST[i]:--}"
		# Context left goes on a line of its own: a panel from before it skips the line, where a
		# field added to the row would make it drop the row.
		[[ -n ${P_CTX[i]} ]] && printf '#ctx %s %s\n' "${P_ID[i]}" "${P_CTX[i]}"
		# Work going on in the background: the row says working, as a panel from before this
		# shows it, and a line before it says it takes input.
		st=${P_STATE[i]}
		[[ $st == agents ]] && { printf '#agents %s\n' "${P_ID[i]}"; st=working; }
		# Stopped at its usage limit: the row says waiting, as a panel from before this shows
		# it, and a line before it the seconds until the limit lifts (- not known; 0 lifted) and
		# whether its plan has changed since (1).
		if [[ $st == limit || $st == ready ]]; then
			v=- w=0
			[[ ${P_LIM[i]:-} =~ ^[0-9]+$ ]] && v=$((P_LIM[i] > NOW_S ? P_LIM[i] - NOW_S : 0))
			[[ ${P_LWHY[i]:-} == plan ]] && w=1
			printf '#limit %s %s %s\n' "${P_ID[i]}" "$v" "$w"
			st=waiting
		fi
		[[ -n ${P_SRV[i]:-} ]] && printf '#serving %s\n' "${P_ID[i]}"
		[[ $st == waiting && -n ${W_SINCE[i]:-} && ${W_FROM[i]:-} =~ ^[au]$ ]] &&
			printf '#wait %s %s %s\n' "${P_ID[i]}" $((W_SINCE[i] > NOW_S ? 0 : NOW_S - W_SINCE[i])) "${W_FROM[i]}"
		# Waiting on another session's answer, likewise (a panel from before this shows the #wait).
		[[ $st == waiting && -n ${W_SINCE[i]:-} && ${W_FROM[i]:-} =~ ^[au]$ && -n ${W_REPLY[i]:-} ]] &&
			printf '#reply %s\n' "${P_ID[i]}"
		printf '%s\x1f' "${P_ID[i]}" "${P_LOC[i]}" "${P_NAME[i]}" "${P_APP[i]}" "$st" "$folder" "${P_GIT[i]}" "${P_CPU[i]}" "${P_MEM[i]}"
		printf '%s\n' "${P_AGENT[i]}"
	done
	exit 0
fi
if ((ONCE)); then
	TICK=${REVIVE_PANEL_TICK:-0} # tests draw particular frames of the artwork
	if [[ $SNAP == load:* ]]; then
		snap_read "${SNAP#load:}" || { echo "panel.sh: no snapshot to read at ${SNAP#load:}" >&2; exit 1; }
		read -ra sizes <<<"${REVIVE_PANEL_SIZES:-}"
		for s in ${sizes[@]+"${sizes[@]}"}; do
			[[ $s =~ ^[1-9][0-9]{0,3}x[1-9][0-9]{0,3}$ ]] || { echo "panel.sh: REVIVE_PANEL_SIZES: $s isn't COLSxLINES" >&2; exit 2; }
		done
		((${#sizes[@]})) || sizes=("")
		for s in ${sizes[@]+"${sizes[@]}"}; do
			[[ -n $s ]] && { COLUMNS=${s%x*} LINES=${s#*x}; printf -- '--- %s\n' "$s"; }
			snap_apply
			TCOLS=${COLUMNS:-100} TLINES=${LINES:-40} # never tput: no look at the terminal either
			draw
		done
		exit 0
	fi
	gather
	sleep 0.5 # CPU is measured between two looks
	gather
	# Tests pick the selected pane by its id (name@host for a linked computer's).
	for i in "${!P_ID[@]}"; do [[ -n ${REVIVE_PANEL_SEL:-} && ${P_ID[i]} == "$REVIVE_PANEL_SEL" ]] && SEL=$i; done
	fold_load
	sel_fix
	# Tests draw a notice's box: REVIVE_PANEL_NOTICE=TEXT, as though a key had just said it.
	[[ -n ${REVIVE_PANEL_NOTICE:-} ]] && notice "$REVIVE_PANEL_NOTICE"
	if [[ $SNAP == save:* ]]; then
		snap_look
		SNAP_SECS=$SECONDS
		snap_save "${SNAP#save:}" || exit 1
	fi
	draw
	exit 0
fi
[[ -t 0 && -t 1 ]] || { echo "tmux-revive panel needs a terminal" >&2; exit 1; }
# Only the frames may reach the screen. A stray message from bash or a command lands where the
# last frame left the cursor, often the bottom row, and scrolls the whole panel up; only the
# rows that change are drawn again, so the rest stayed out of place until it was restarted.
# Messages go to a file of yours alone instead, emptied once it passes 64 KB.
cache_dir
PANEL_ERR=$RDIR/panel.err
[[ -n $(find "$PANEL_ERR" -size +64k 2>/dev/null) ]] && rm -f "$PANEL_ERR"
(umask 077; : >>"$PANEL_ERR") 2>/dev/null
exec 2>>"$PANEL_ERR" || exec 2>/dev/null
printf '%s' "$e[?1049h$e[?25l$e[2J"
# Keys pressed while the panel is busy gathering must not be echoed: an arrow's ^[[A printed at
# the bottom line scrolls the whole screen. Echo stays off for the panel's whole run (keys are
# read one at a time anyway) and the terminal's own settings come back on exit.
STTY_SAVED=$(stty -g 2>/dev/null)
stty -echo -icanon 2>/dev/null
on_exit restore_term
# Other computers' screens it fetched go when it closes.
on_exit 'for f in "${!PEEK_FILES[@]}"; do rm -f "$f" "$f.fail"; done'
trap 'exit 0' INT TERM
trap 'printf "%s" "$e[2J"; PREV=() TCOLS="" ATOP=()' WINCH
case ${REVIVE_PANEL_SPLASH:-} in
1) splash ;;
0) ;;
*) [[ $(opt @revive-panel-splashed '') == 1 ]] || { splash; tm set-option -g @revive-panel-splashed 1 2>/dev/null; } ;;
esac
PREV=() # after the splash: paint the whole panel

rm -rf "$DIR/panel/login-said" # (what an older panel kept here)
fold_load
# keys KEY: act on KEY and on any keys already waiting behind it (a held arrow), so that they
# are drawn once. Keys that only move the selection set nav.
keys() {
	key=$1
	# While the loading box is up keys wait for nothing: they go, all but q (quit).
	if ((LBOX)); then
		[[ $key == [qQ] ]] && exit 0
		while read -t 0 && IFS= read -rsn1 _; do :; done
		return 0
	fi
	# While a notice shows, keys are its: Esc closes it, the rest are ignored. Nothing to look
	# at again for that, only to draw.
	notice_up && { notice_key "$key"; nav=1; return 0; }
	while :; do
		[[ -z $key || $key == $'\r' ]] && key=enter # read stops at the newline Enter sends
		if [[ $key == "$e" ]]; then
			# A sequence: ESC [ or ESC O, then up to its final character (PgUp is ESC [ 5 ~).
			rest="" seq=""
			IFS= read -rsn1 -t 0.05 rest || true
			if [[ $rest == '[' || $rest == O ]]; then
				while IFS= read -rsn1 -t 0.05 rest; do seq+=$rest; [[ $rest == [@-~] || ${#seq} -gt 8 ]] && break; done
			fi
			case $seq in
			A) key=up ;; B) key=down ;; 5~) key=pgup ;; 6~) key=pgdn ;;
			H | 1~ | 7~) key=home ;; F | 4~ | 8~) key=end ;; *) key="" ;; # Left, Right, Shift-Tab: nothing
			esac
		fi
		[[ $key == $'\t' ]] && key="" # Tab does nothing: J and K move between windows
		# j and k move in the focused window, as Down and Up do; J and K (in act) between windows.
		case $key in j) key=down ;; k) key=up ;; esac
		case $key in
		# Moving the selection, scrolling and moving the focus only redraw.
		up | down | pgup | pgdn | home | end | J | K | [0-9]) act "$key"; nav=1 ;;
		# Keys that only change the view (peek, art) are drawn at once from
		# what was gathered last, then looked at again like any other key: on a busy machine
		# the look at every pane is what takes the time.
		p | P | a | A) act "$key"; nav=1; draw; nav=0; break ;;
		"") ;;
		*) box_flow act "$key"; nav=0; break ;;
		esac
		key=""
		read -t 0 && IFS= read -rsn1 key || break
	done
}
held=0 FULL_T=$SECONDS
while :; do
	# Moving the selection only redraws from what was gathered last; everything is looked at
	# again on the next refresh or any other key, so the arrows stay quick.
	if ((!nav)); then
		gather
		TCOLS="" MSG_OLD=1 # looked at again along with the panes
		lbox_check
		((UPD_N)) && upd_poll # what U started, finished since
	fi
	# Keep the same pane selected when panes come and go.
	if [[ -n $SEL_ID ]]; then
		for i in "${!P_ID[@]}"; do [[ ${P_ID[i]} == "$SEL_ID" ]] && SEL=$i; done
	fi
	((SEL >= ${#P_ID[@]})) && SEL=$((${#P_ID[@]} ? ${#P_ID[@]} - 1 : 0))
	sel_fix
	# A key pressed while it gathered is taken first, so one draw shows both. Not twice running,
	# so keys arriving all the time can't keep the panel from drawing.
	# A notice waiting is drawn first, so the key goes to its box once it's seen.
	if ((!nav && !held && ${#PREV[@]} && !${#NOTICES[@]})) && read -t 0; then
		held=1 key=""
		IFS= read -rsn1 key
		keys "$key"
		continue
	fi
	held=0
	# All of it drawn again every 15 s, not only what changed: anything else that reached the
	# screen (a program writing to the terminal itself) is gone within that.
	((SECONDS - FULL_T >= 15)) && PREV=() FULL_T=$SECONDS
	draw
	((LBOX)) && lbox_draw
	nav=0
	key=""
	if ! IFS= read -rsn1 -t "$REFRESH" key; then
		((TICK++)) # the animation moves on with the clock, not with keys
		continue
	fi
	keys "$key"
done

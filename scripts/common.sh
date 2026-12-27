# shellcheck shell=bash
# Shared helpers for tmux-revive. Sourced, never executed. Needs bash >= 4.2
# (revive.tmux and bin/tmux-revive find one; macOS ships 3.2). It must run on 4.2 (CentOS 7):
# no mapfile -d, no namerefs, and an array that may be empty is expanded ${a[@]+"${a[@]}"},
# since 4.2 and 4.3 call an empty "${a[@]}" unbound under set -u. test/e2e.sh checks for these.

REVIVE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Private tools the installer may drop here (a static jq, for instance).
[[ -d $REVIVE_ROOT/vendor/bin ]] && PATH="$REVIVE_ROOT/vendor/bin:$PATH"
OS=$(uname -s)

# Snapshots hold scrollback (pasted secrets, tokens) and agent session ids:
# everything we write is for this user only. tmux gets the user's own umask
# back, since a server it starts hands its umask to every shell it runs.
REVIVE_UMASK=$(umask)
umask 077

# Talk to the right tmux server. Tests point REVIVE_SOCKET at a private socket.
tm() {
	if [[ -n ${REVIVE_SOCKET:-} ]]; then
		(umask "$REVIVE_UMASK" && exec tmux -S "$REVIVE_SOCKET" "$@")
	else
		(umask "$REVIVE_UMASK" && exec tmux "$@")
	fi
}

# opt NAME DEFAULT: read a global tmux user option.
opt() {
	local v
	v=$(tm show-option -gqv "$1" 2>/dev/null)
	printf '%s' "${v:-$2}"
}

revive_dir() {
	local d=${REVIVE_DIR:-}
	[[ -z $d ]] && d=$(opt @revive-dir "${XDG_DATA_HOME:-$HOME/.local/share}/tmux-revive")
	d=${d/#\~/$HOME}
	mkdir -p "$d/snapshots" "$d/panes"
	# Older versions left it world-readable: close it up, once.
	if [[ -n $(find "$d" -maxdepth 0 ! -perm 700 2>/dev/null) ]]; then
		chmod 700 "$d" && chmod -R go-rwx "$d" 2>/dev/null
	fi
	printf '%s' "$d"
}

log() {
	printf '%s [%s] %s\n' "$(date +%Y-%m-%dT%H:%M:%S)" "${0##*/}" "$*" >>"$(revive_dir)/revive.log"
}

msg() {
	tm display-message "tmux-revive: ${*//\#/##}" 2>/dev/null || true # no formats
	log "$*"
}

# heal_conf: the installer put tmux-revive's block in your tmux config and wrote down where
# (CONF: the file, then the block). Something that rewrote that file since without it (Omarchy's
# Refresh tmux puts its own default in) leaves every tmux started after it without tmux-revive,
# so nothing comes back: the block goes back at the end, through a symlink as tmux reads it,
# and the file's name is printed. A file gone, or one that loads revive.tmux anywhere, is left
# alone; an install with --no-config wrote no CONF.
heal_conf() {
	local conf block
	[[ -s $REVIVE_ROOT/CONF ]] || return 0
	{ IFS= read -r conf; block=$(cat); } <"$REVIVE_ROOT/CONF"
	[[ -n $conf && -f $conf && -n $block ]] || return 0
	grep -qF revive.tmux "$conf" 2>/dev/null && return 0
	{ [[ -z $(tail -n 1 "$conf") ]] || printf '\n'; printf '%s\n' "$block"; } >>"$conf" || return 0
	printf '%s' "$conf"
}

server_alive() { tm display-message -p '#{pid}' >/dev/null 2>&1; }

now_iso() { date +%Y-%m-%dT%H:%M:%S%z; }

# One EXIT trap for everything a script wants cleaned up.
CLEANUP=()
on_exit() { CLEANUP+=("$1"); }
_run_cleanup() {
	local c
	for c in ${CLEANUP[@]+"${CLEANUP[@]}"}; do eval "$c"; done
}
trap _run_cleanup EXIT

# take_lock FILE [WAIT_SECONDS]: flock where it exists (Linux), shlock on
# macOS. Held until the script exits or drop_lock. Fails when someone else
# holds it.
declare -A LOCK_FDS=()
take_lock() {
	local f=$1 w=${2:-0} fd i
	if command -v flock >/dev/null; then
		exec {fd}>"$f"
		LOCK_FDS[$f]=$fd
		if ((w)); then flock -w "$w" "$fd"; else flock -n "$fd"; fi
		return
	fi
	for ((i = 0; i <= w * 10; i++)); do
		if shlock -f "$f" -p $$ 2>/dev/null; then
			on_exit "rm -f $(printf '%q' "$f")"
			return 0
		fi
		((w)) || return 1
		sleep 0.1
	done
	return 1
}

drop_lock() {
	local fd=${LOCK_FDS[$1]:-}
	if [[ -n $fd ]]; then
		exec {fd}>&-
		unset 'LOCK_FDS[$1]'
	else
		rm -f "$1"
	fi
}

# read_argv PID -> global ARGV array. Exact on Linux; on macOS argument
# boundaries come from `ps`, which is good enough for flag matching.
read_argv() {
	local a
	ARGV=()
	if [[ -r /proc/$1/cmdline ]]; then
		# Not mapfile -d '': bash 4.4 and on only (CentOS 7 has 4.2). A last argument a
		# process rewrote without its NUL is kept, as mapfile kept it. `a` is emptied before
		# each read: a read that fails (the process ended mid-way: "No such process") leaves
		# it as it was, and the last argument read again and again never ended (14.5 GB).
		# A process gone by the end reads as nothing, never as a cut-short command line.
		while a=; IFS= read -r -d '' a || [[ -n $a ]]; do ARGV+=("$a"); done <"/proc/$1/cmdline"
		[[ -e /proc/$1 ]] || ARGV=()
	else
		# shellcheck disable=SC2207
		ARGV=($(ps -ww -o args= -p "$1" 2>/dev/null))
	fi
}

# open_files PID: paths the process holds open.
open_files() {
	local l
	if [[ -d /proc/$1/fd ]]; then
		for l in /proc/"$1"/fd/*; do readlink "$l" 2>/dev/null; done
	elif command -v lsof >/dev/null; then
		lsof -p "$1" -Fn 2>/dev/null | sed -n 's/^n//p'
	fi
}

# Context left in a Claude Code transcript, for the panel and for the hook that reports it
# (scripts/claude-hook.sh ctx). Claude Code doesn't write its window down: REVIVE_CLAUDE_WINDOW
# when set, else a million for a model or setting that has one (the Claude 5 family, Opus and
# Sonnet 4.6 on, an [1m] model, or a session already past 200k), else 200k.
ctx_pct() { # ctx_pct USED WINDOW -> percent left, or nothing
	[[ $1 =~ ^[0-9]+$ && $2 =~ ^[0-9]+$ ]] && (($2 > 0)) || return 0
	local l=$((100 - ($1 * 100 + $2 / 2) / $2))
	((l < 0)) && l=0
	printf '%s' "$l"
}
claude_ctx_file() { # a transcript -> percent left
	local u m p w=${REVIVE_CLAUDE_WINDOW:-} dir=${1%/projects/*}
	# The last turn of the main conversation (not a subagent's, not a placeholder): the end of
	# the file is enough, and a line cut in half there is skipped. A compaction after that turn
	# leaves what it kept (postTokens) as the context used; the model, and the turn's own count
	# for telling a million-token session, still come from the turn.
	read -r u m p < <(tail -c 4000000 "$1" 2>/dev/null | grep -e '"usage"' -e '"compact_boundary"' |
		jq -Rr 'fromjson? | select(.isSidechain | not)
			| if .type == "assistant" and .message.usage and .message.model != "<synthetic>" then .message
				| "a \((.usage.input_tokens // 0) + (.usage.cache_read_input_tokens // 0)
					+ (.usage.cache_creation_input_tokens // 0)) \(.model)"
			elif .type == "system" and .subtype == "compact_boundary"
				and (.compactMetadata.postTokens | type) == "number" then "c \(.compactMetadata.postTokens)"
			else empty end' 2>/dev/null |
		awk '$1 == "a" { u = $2; p = $2; m = $3 } $1 == "c" { u = $2 } END { if (u != "") print u, m, p }')
	[[ -n ${u:-} ]] || return 0
	if [[ -z $w ]]; then
		w=200000
		if ((u > 200000 || ${p:-0} > 200000)) || [[ $m =~ ^claude-[a-z]+-5 || $m =~ ^claude-(opus|sonnet)-4-[6-9] || $m == *'[1m]'* ]] ||
			grep -qs '"model": *"[^"]*\[1m\]' "$dir/settings.json"; then w=1000000; fi
	fi
	ctx_pct "$u" "$w"
}

# ---------------------------------------------------------------- pi
# Pi keeps its agent config and sessions under ~/.pi/agent by default (PI_CODING_AGENT_DIR,
# PI_CODING_AGENT_SESSION_DIR, --agent-dir, --session-dir, or sessionDir in settings.json change
# them). Sessions are JSONL files under <sessions>/--<cwd>--/, each named <time>_<id>.jsonl and
# headed by {"type":"session","id","cwd","timestamp"}. pi_session_locate reads the running Pi's
# own arguments and environment to find the file for PID; save.sh, panel.sh and the Rust panel
# share the rule.
pi_proc_env() { # pi_proc_env PID NAME -> REPLY: that process's environment variable
	REPLY=""
	local e
	[[ $1 =~ ^[0-9]+$ && -r /proc/$1/environ ]] || return 1
	while IFS= read -r -d '' e; do
		case $e in
		"$2="*) REPLY=${e#*=}; return 0 ;;
		esac
	done 2>/dev/null <"/proc/$1/environ"
	return 1
}
pi_abs() { # pi_abs BASE PATH -> REPLY: PATH made absolute against BASE, ~ expanded
	local p=$2
	case $p in
	'~') REPLY=$HOME ;;
	'~/'*) REPLY=$HOME/${p#'~/'} ;;
	/*) REPLY=$p ;;
	*) if [[ -n $1 ]]; then REPLY=${1%/}/$p; else REPLY=$p; fi ;;
	esac
}
pi_iso_epoch() { # pi_iso_epoch ISO-TIME -> ISO_S: seconds since 1970, or nothing
	local t=${1%Z}
	t=${t%.*}
	ISO_S=""
	[[ -n $t ]] || return 0
	ISO_S=$(date -u -d "${t}Z" +%s 2>/dev/null) || ISO_S=$(date -u -j -f '%Y-%m-%dT%H:%M:%S' "$t" +%s 2>/dev/null) || ISO_S=""
}
pi_stat_mtime() { # pi_stat_mtime FILE -> REPLY: mtime in seconds, 0 if gone
	local m
	m=$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null) || m=0
	REPLY=${m:-0}
}
pi_header_field() { # pi_header_field FILE FIELD -> REPLY from the session header (line 1)
	local l
	REPLY=""
	IFS= read -r l <"$1" 2>/dev/null || [[ -n $l ]] || return 0
	[[ -n $l ]] || return 0
	REPLY=$(printf '%s' "$l" | jq -r --arg f "$2" '.[$f] // empty | strings' 2>/dev/null) || REPLY=""
}
pi_last_name() { # pi_last_name FILE -> REPLY: the session's latest display name, or nothing
	local l
	REPLY=""
	[[ -f $1 ]] || return 0
	l=$(grep -E '^\{"type":"session_info"' "$1" 2>/dev/null | tail -n 1) || l=""
	[[ -n $l ]] && REPLY=$(printf '%s' "$l" | jq -r '.name // empty | strings' 2>/dev/null) || REPLY=""
}
pi_file_cwd_ok() { # pi_file_cwd_ok FILE CWD: the session header's cwd is CWD (or CWD is empty)
	[[ -z ${2:-} ]] && return 0
	pi_header_field "$1" cwd
	[[ -z $REPLY || $REPLY == "$2" ]]
}
pi_find_name() { # pi_find_name DIR NAME [CWD] -> REPLY: the one *.jsonl there named NAME; PI_NMATCH count
	local d=$1 want=$2 cwd=${3:-} f mt best="" bt=-1
	PI_NMATCH=0
	REPLY=""
	for f in "$d"/*.jsonl; do
		[[ -f $f ]] || continue
		pi_file_cwd_ok "$f" "$cwd" || continue
		pi_last_name "$f"
		[[ $REPLY == "$want" ]] || continue
		PI_NMATCH=$((PI_NMATCH + 1))
		pi_stat_mtime "$f"
		mt=$REPLY
		if [[ -z $best ]] || ((mt > bt)); then best=$f bt=$mt; fi
	done
	if ((PI_NMATCH == 1)); then REPLY=$best; else REPLY=""; fi
	return 0
}
pi_find_id() { # pi_find_id DIR ID [CWD] -> REPLY: the exact id, else a sole prefix match, in DIR
	local d=$1 id=$2 cwd=${3:-} f hid mt best="" bt=-1 n=0 exact=""
	REPLY=""
	[[ $id =~ ^[A-Za-z0-9._-]+$ ]] || return 0
	for f in "$d"/*.jsonl; do
		[[ -f $f ]] || continue
		pi_file_cwd_ok "$f" "$cwd" || continue
		pi_header_field "$f" id
		hid=$REPLY
		[[ -n $hid && ( $hid == "$id" || $hid == "$id"* ) ]] || continue
		if [[ $hid == "$id" ]]; then exact=$f; break; fi
		n=$((n + 1))
		pi_stat_mtime "$f"
		mt=$REPLY
		if [[ -z $best ]] || ((mt > bt)); then best=$f bt=$mt; fi
	done
	if [[ -n $exact ]]; then REPLY=$exact
	elif ((n == 1)); then REPLY=$best
	else REPLY=""
	fi
	return 0
}
pi_newest_file() { # pi_newest_file DIR [CWD] -> REPLY: newest *.jsonl in DIR by mtime
	local d=$1 cwd=${2:-} f mt best="" bt=-1
	REPLY=""
	for f in "$d"/*.jsonl; do
		[[ -f $f ]] || continue
		pi_file_cwd_ok "$f" "$cwd" || continue
		pi_stat_mtime "$f"
		mt=$REPLY
		if [[ -z $best ]] || ((mt > bt)); then best=$f bt=$mt; fi
	done
	REPLY=$best
	return 0
}
pi_recent_file() { # pi_recent_file DIR START [CWD] -> REPLY: newest session headed at/after START-2
	local d=$1 start=$2 cwd=${3:-} f ht best="" bt=-99
	REPLY=""
	[[ -n $start ]] || return 1
	for f in "$d"/*.jsonl; do
		[[ -f $f ]] || continue
		pi_file_cwd_ok "$f" "$cwd" || continue
		pi_header_field "$f" timestamp
		pi_iso_epoch "$REPLY"
		ht=${ISO_S:-0}
		((ht >= start - 2)) || continue
		if [[ -z $best ]] || ((ht > bt)); then best=$f bt=$ht; fi
	done
	REPLY=$best
	[[ -n $best ]]
}
pi_take_file() { # pi_take_file FILE HOW EXACT -> PI_FILE PI_SID PI_HOW PI_EXACT
	local hid
	PI_FILE=$1 PI_HOW=$2 PI_EXACT=$3
	pi_header_field "$1" id
	hid=$REPLY
	if [[ -n $hid && $hid =~ ^[A-Za-z0-9._-]+$ ]]; then
		PI_SID=$hid
	else
		hid=${1##*/}
		hid=${hid#*_}
		hid=${hid%.jsonl}
		[[ $hid =~ ^[A-Za-z0-9._-]+$ ]] && PI_SID=$hid
	fi
}
pi_session_locate() { # pi_session_locate PID CWD TITLE [START] -> PI_FILE PI_SID PI_SDIR PI_ADIR PI_HOW PI_EXACT PI_NO_SESSION
	local pid=$1 cwd=${2:-} title=${3:-} start=${4:-} i a adir="" sroot="" sessarg="" sessid="" forkarg="" cont=0 resume=0 nosess=0 explicit=0
	local phome=${HOME:-} env_adir="" env_sdir="" r="" r2="" slug dir base tname="" f=""
	local -a gl=()
	PI_FILE="" PI_SID="" PI_SDIR="" PI_ADIR="" PI_HOW="" PI_EXACT=false PI_NO_SESSION=0
	[[ $pid =~ ^[0-9]+$ && -n $cwd ]] || return 0
	pi_proc_env "$pid" HOME && phome=$REPLY
	pi_proc_env "$pid" PI_CODING_AGENT_DIR && env_adir=$REPLY
	pi_proc_env "$pid" PI_CODING_AGENT_SESSION_DIR && env_sdir=$REPLY
	read_argv "$pid"
	for ((i = 1; i < ${#ARGV[@]}; i++)); do
		a=${ARGV[i]}
		case $a in
		--) break ;;
		--agent-dir) adir=${ARGV[i + 1]:-}; ((i++)) ;;
		--agent-dir=*) adir=${a#*=} ;;
		--session-dir) sroot=${ARGV[i + 1]:-}; ((i++)) ;;
		--session-dir=*) sroot=${a#*=} ;;
		--session) sessarg=${ARGV[i + 1]:-}; ((i++)) ;;
		--session=*) sessarg=${a#*=} ;;
		--session-id) sessid=${ARGV[i + 1]:-}; ((i++)) ;;
		--session-id=*) sessid=${a#*=} ;;
		--fork) forkarg=${ARGV[i + 1]:-}; ((i++)) ;;
		--fork=*) forkarg=${a#*=} ;;
		-c | --continue) cont=1 ;;
		-r | --resume) resume=1 ;;
		--no-session) nosess=1 ;;
		esac
	done
	[[ -n $adir ]] || adir=${env_adir:-$phome/.pi/agent}
	pi_abs "$cwd" "$adir"
	adir=$REPLY
	if [[ -n $sroot ]]; then
		pi_abs "$cwd" "$sroot"
		sroot=$REPLY explicit=1
	elif [[ -n $env_sdir ]]; then
		pi_abs "$cwd" "$env_sdir"
		sroot=$REPLY explicit=1
	else
		if [[ -f $adir/settings.json ]]; then r=$(jq -r '.sessionDir // empty | strings' "$adir/settings.json" 2>/dev/null) || r=""; fi
		if [[ -f $cwd/.pi/settings.json ]]; then r2=$(jq -r '.sessionDir // empty | strings' "$cwd/.pi/settings.json" 2>/dev/null) || r2=""; fi
		[[ -n $r2 ]] && r=$r2
		if [[ -n $r ]]; then pi_abs "$cwd" "$r"; sroot=$REPLY explicit=1; else sroot=$adir/sessions; fi
	fi
	PI_ADIR=$adir PI_SDIR=$sroot
	if ((nosess)); then PI_NO_SESSION=1; return 0; fi
	slug=${cwd#/}
	slug=${slug//\//-}
	slug=${slug//\\/-}
	slug=${slug//:/-}
	if ((explicit)); then dir=$sroot; else dir=$sroot/--$slug--; fi
	base=${cwd%/}
	base=${base##*/}
	if [[ -n $title && $title == "π - "* && $title != "π - $base" && $title == *" - $base" ]]; then
		tname=${title#"π - "}
		tname=${tname%" - $base"}
	fi
	# explicit --session PATH|ID first: it names the session even before Pi has loaded it
	if [[ -n $sessarg ]]; then
		if [[ $sessarg == /* ]]; then
			[[ -f $sessarg ]] && f=$sessarg
		elif [[ $sessarg == */* || -f $cwd/$sessarg ]]; then
			[[ -f $cwd/$sessarg ]] && f=$cwd/$sessarg
		elif [[ $sessarg =~ ^[A-Za-z0-9._-]+$ ]]; then
			pi_find_id "$dir" "$sessarg" "$cwd"
			f=$REPLY
			if [[ -z $f && -d $sroot ]]; then
				for gl in "$sroot"/*/*.jsonl; do
					[[ -f $gl ]] || continue
					pi_find_id "${gl%/*}" "$sessarg"
					[[ -n $REPLY ]] && { f=$REPLY; break; }
				done
			fi
		fi
		if [[ -n $f ]]; then pi_take_file "$f" argv true
		elif [[ $sessarg =~ ^[A-Za-z0-9._-]+$ ]]; then PI_SID=$sessarg PI_HOW=argv PI_EXACT=true
		fi
	elif [[ -n $sessid && $sessid =~ ^[A-Za-z0-9._-]+$ ]]; then
		pi_find_id "$dir" "$sessid" "$cwd"
		f=$REPLY
		if [[ -n $f ]]; then pi_take_file "$f" argv true
		else PI_SID=$sessid PI_HOW=argv PI_EXACT=true
		fi
	fi
	# A named session shows its name in the pane title (π - NAME - folder).
	if [[ -z $PI_FILE && -z $PI_SID && -n $tname ]]; then
		pi_find_name "$dir" "$tname" "$cwd"
		[[ -n $REPLY ]] && pi_take_file "$REPLY" title true
	fi
	if [[ -z $PI_FILE && -z $PI_SID ]]; then
		if [[ -n $forkarg ]]; then
			if pi_recent_file "$dir" "$start" "$cwd"; then f=$REPLY; pi_take_file "$f" fork true
			else
				pi_newest_file "$dir" "$cwd"; f=$REPLY
				[[ -n $f ]] && pi_take_file "$f" fork false
			fi
		elif ((cont)); then
			pi_newest_file "$dir" "$cwd"
			[[ -n $REPLY ]] && pi_take_file "$REPLY" continue true
		elif ((resume)); then
			if [[ -n $start ]] && pi_recent_file "$dir" "$start" "$cwd"; then
				pi_take_file "$REPLY" resume true
			else
				pi_newest_file "$dir" "$cwd"
				[[ -n $REPLY ]] && pi_take_file "$REPLY" resume false
			fi
		elif [[ -n $start ]]; then
			if pi_recent_file "$dir" "$start" "$cwd"; then pi_take_file "$REPLY" new true
			else
				pi_newest_file "$dir" "$cwd"
				[[ -n $REPLY ]] && pi_take_file "$REPLY" recent false
			fi
		else
			pi_newest_file "$dir" "$cwd"
			[[ -n $REPLY ]] && pi_take_file "$REPLY" recent false
		fi
	fi
	[[ -n $PI_FILE && -f $PI_FILE ]] && return 0
	PI_FILE=""
	return 0
}

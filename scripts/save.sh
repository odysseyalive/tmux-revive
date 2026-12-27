#!/usr/bin/env bash
# Snapshot every tmux session, window, pane, and the exact AI-agent session
# running in each pane, so restore.sh can bring it all back after a reboot.
#
# usage: save.sh [manual|auto|detach|close|shutdown|sleep] [--quiet]
#   close: a pane, window or session was closed on purpose. Closing the last
#   one records an empty snapshot, so the next start restores nothing, then
#   ends the server (revive.tmux keeps it alive for this).
set -uo pipefail
# shellcheck source=common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

reason=${1:-manual}
quiet=0
[[ ${2:-} == --quiet ]] && quiet=1

# The server this save is about. A save waiting its turn (below) can outlast it, and another
# server started on its socket since is not this one: it is neither recorded nor ended.
spid=$(tm display-message -p '#{pid}' 2>/dev/null) || exit 0
same_server() { [[ $(tm display-message -p '#{pid}' 2>/dev/null) == "$spid" ]]; }
DIR=$(revive_dir)

# A periodic save while the machine is going down would capture panes whose
# programs have already been killed, and overwrite the good snapshot with a
# hollow one. The logind hook (reason=shutdown) saves before that point.
if [[ $reason == auto || $reason == detach || $reason == close ]] && command -v systemctl >/dev/null; then
	case $(systemctl is-system-running 2>/dev/null) in
	stopping) exit 0 ;;
	esac
fi
# Panes dying because the machine is going down are not closes either. The
# shutdown save leaves a marker; the next startup restore clears it.
if [[ $reason == close && -n $(find "$DIR/.shutdown" -mmin -10 2>/dev/null) ]]; then
	exit 0
fi
# A restore moves windows and drops its placeholder session: not closes.
[[ $reason == close && $(opt @revive-restoring '') == 1 ]] && exit 0
[[ $reason == shutdown ]] && touch "$DIR/.shutdown"

if [[ $reason == close ]]; then
	# Closing panes one after another fires a save for each. One save waiting
	# behind the running one covers them all, since it reads tmux only after
	# it stops waiting; the rest leave. Waiting longer than usual matters
	# here: the save after the last close is the one that counts.
	take_lock "$DIR/.close.lock" || exit 0
	take_lock "$DIR/.save.lock" 30 || exit 0
	drop_lock "$DIR/.close.lock"
else
	take_lock "$DIR/.save.lock" 10 || exit 0
fi
same_server || exit 0

# ---------------------------------------------------------------- processes
declare -A CHILDREN COMM
while read -r pid ppid comm; do
	CHILDREN[$ppid]+="$pid "
	COMM[$pid]=${comm##*/}
done < <(ps -eo pid=,ppid=,comm=)

descendants() { # breadth-first, the pane's shell first
	local queue=("$1") p
	while ((${#queue[@]})); do
		p=${queue[0]}
		queue=(${queue[@]+"${queue[@]:1}"})
		printf '%s\n' "$p"
		# shellcheck disable=SC2206
		[[ -n ${CHILDREN[$p]:-} ]] && queue+=(${CHILDREN[$p]})
	done
}

starttime() { # field 22 of /proc/PID/stat, robust to spaces in comm
	local s
	[[ -r /proc/$1/stat ]] || return 1
	s=$(<"/proc/$1/stat")
	s=${s##*) }
	# shellcheck disable=SC2086
	set -- $s
	printf '%s' "${20}"
}

quote_argv() { printf '%q ' "$@" | sed 's/ $//'; }

UUID='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'

# ------------------------------------------------------------ claude code
# Every live Claude Code process writes <config>/sessions/<pid>.json holding
# its sessionId, cwd, name and Remote Control bridge. Map pid -> that record.
declare -A CLAUDE
shopt -s nullglob
claude_files=("$HOME"/.claude*/sessions/*.json)
[[ -n ${CLAUDE_CONFIG_DIR:-} ]] && claude_files+=("$CLAUDE_CONFIG_DIR"/sessions/*.json)
for extra in $(opt @revive-claude-dirs ""); do
	extra=${extra/#\~/$HOME}
	claude_files+=("$extra"/sessions/*.json)
done
shopt -u nullglob
if ((${#claude_files[@]})); then
	while IFS=$'\t' read -r pid rec; do
		CLAUDE[$pid]=$rec
	done < <(jq -r '. + {file: input_filename} | select(.pid and .sessionId) | "\(.pid)\t\(tojson)"' ${claude_files[@]+"${claude_files[@]}"} 2>/dev/null)
fi

# Flags worth carrying over to the resumed process. Anything else (a prompt,
# -p, --continue, an old --resume) is dropped so nothing is re-sent or forked.
# With an argument, so is what krull-claude put before yours, as it does each time it runs: its
# --settings, when you gave none, and with -p a first --permission-mode.
KRULL_SETTINGS='{"permissions":{"disableAutoMode":"disable"}}'
claude_keep_args() { # claude_keep_args [KRULL]
	local -a out=()
	local a i=1 mode=""
	[[ -n ${1:-} ]] && argv_has -p --print && mode=acceptEdits
	while ((i < ${#ARGV[@]})); do
		a=${ARGV[i]}
		if [[ -n ${1:-} && $a == --settings && ${ARGV[i + 1]:-} == "$KRULL_SETTINGS" ]]; then
			((i += 2))
			continue
		fi
		if [[ -n $mode && $a == --permission-mode && ${ARGV[i + 1]:-} == "$mode" ]]; then
			mode="" # the first only: another is yours
			((i += 2))
			continue
		fi
		case $a in
		--model | --permission-mode | --effort | --agent | --add-dir | --settings | --mcp-config | --plugin-dir | --fallback-model | --append-system-prompt)
			out+=("$a" "${ARGV[i + 1]:-}")
			((i += 2))
			continue
			;;
		--model=* | --permission-mode=* | --effort=* | --agent=* | --add-dir=* | --settings=* | --mcp-config=* | --plugin-dir=* | --fallback-model=*)
			out+=("$a")
			;;
		--dangerously-skip-permissions | --allow-dangerously-skip-permissions | --chrome | --no-chrome | --ide | --verbose | --strict-mcp-config)
			out+=("$a")
			;;
		esac
		((i++))
	done
	((${#out[@]})) && quote_argv ${out[@]+"${out[@]}"}
}

# One krull-claude started (a launcher for local models: it becomes claude, the local address and
# model only in its environment) comes back through it, or its conversation would go on with your
# own account. Known as krull-opencode's is, below: by its own pid in KRULL_SESSION_OWNER_PID.
detect_claude() { # detect_claude PID -> prints JSON detail + sets CMD
	local pid=$1 rec start want cfg bin args name rc sid krull=""
	rec=${CLAUDE[$pid]:-}
	[[ -z $rec ]] && return 1
	# The id goes into a command line that restore runs through a shell: a
	# record that is not a plain UUID is not Claude's, and is ignored.
	sid=$(jq -r '.sessionId' <<<"$rec")
	[[ $sid =~ ^$UUID$ ]] || return 1
	# A stale file from before a crash can name a pid that was later reused,
	# and anyone can drop a file naming any pid: the start time must match.
	if start=$(starttime "$pid"); then
		want=$(jq -r '.procStart // empty' <<<"$rec")
		[[ $want == "$start" ]] || return 1
	else # no /proc (macOS): at least require a claude process
		read_argv "$pid"
		[[ ${COMM[$pid]:-} == claude* || ${ARGV[*]:-} == *claude* ]] || return 1
	fi

	read_argv "$pid"
	# argv[0] is `claude` for the native build but `node` (npm install) or
	# an interpreter for wrappers; then the PATH name is the right thing.
	bin=${ARGV[0]:-claude}
	[[ ${bin##*/} == claude* ]] || bin=claude
	[[ $bin == */* && ! -x $bin ]] && bin=claude
	# A versioned install path (mise .../2.1.317/claude) would pin an old
	# release after an upgrade; prefer whatever `claude` resolves to then.
	[[ $bin == */installs/claude/[0-9]*/claude ]] && bin=claude
	[[ $(proc_env "$pid" KRULL_SESSION_OWNER_PID) == "$pid" ]] && krull=1 bin=krull-claude

	cfg=$(jq -r '.file | sub("/sessions/[^/]+$"; "")' <<<"$rec")
	args=$(claude_keep_args "$krull")

	CMD=""
	[[ $cfg != "$HOME/.claude" ]] && CMD="CLAUDE_CONFIG_DIR=$(printf '%q' "$cfg") "
	CMD+="$(printf '%q' "$bin") --resume $(printf '%q' "$sid")"
	[[ -n $args ]] && CMD+=" $args"

	# Bring the Remote Control bridge back too, so the session is reachable
	# from claude.ai and the phone app again under the same name.
	if [[ $(opt @revive-claude-remote-control on) == on ]] && jq -e '.bridgeSessionId' <<<"$rec" >/dev/null; then
		name=$(jq -r '.name // empty' <<<"$rec")
		rc="--remote-control"
		[[ -n $name ]] && rc+=" $(printf '%q' "$name")"
		CMD+=" $rc"
	fi
	DETAIL=$(jq -c '{sessionId, name, cwd, configDir: (.file | sub("/sessions/[^/]+$"; "")), remoteControl: (.bridgeSessionId != null), status}' <<<"$rec")
	CWD_OVERRIDE=$(jq -r '.cwd // empty' <<<"$rec")
}

# ------------------------------------------------- other agents, shared
# Each agent below is resolved by the same ladder, most certain first:
#   1. a session id the process itself exposes (an open file, its own log)
#   2. the one session in its project touched since the process started,
#      used only when it is the sole process of that agent in the project
#   3. an id on its command line (it may have switched session since)
#   4. the agent's own picker, or its "most recent", marked exact:false

proc_start_epoch() { # seconds since the epoch; Linux only
	local st btime
	st=$(starttime "$1") || return 1
	btime=$(awk '/^btime/ { print $2 }' /proc/stat)
	printf '%s' $((btime + st / $(getconf CLK_TCK)))
}

proc_cwd() {
	if [[ -e /proc/$1/cwd ]]; then
		readlink "/proc/$1/cwd"
	else
		lsof -a -d cwd -p "$1" -Fn 2>/dev/null | sed -n 's/^n//p'
	fi
}

proc_env() { # proc_env PID NAME: the process's own environment variable
	[[ -r /proc/$1/environ ]] || return 1
	tr '\0' '\n' <"/proc/$1/environ" | sed -n "s/^$2=//p" | head -1
}

argv_value() { # argv_value FLAG...: what follows the flag in ARGV
	local i a f
	for ((i = 1; i < ${#ARGV[@]}; i++)); do
		a=${ARGV[i]}
		for f in "$@"; do
			[[ $a == "$f" ]] && { printf '%s' "${ARGV[i + 1]:-}"; return 0; }
			[[ $a == "$f="* ]] && { printf '%s' "${a#*=}"; return 0; }
		done
	done
	return 1
}

argv_has() {
	local a f
	for a in ${ARGV[@]+"${ARGV[@]:1}"}; do for f in "$@"; do [[ $a == "$f" ]] && return 0; done; done
	return 1
}

# sq DB SQL: read-only query; fails quietly without sqlite3 or the file.
sq() {
	[[ -f $1 ]] && command -v sqlite3 >/dev/null || return 1
	timeout 3 sqlite3 -readonly "file:$1?mode=ro" "$2" 2>/dev/null
}
sql_str() { printf "'%s'" "${1//\'/\'\'}"; }

# newest FILE-GLOB: the highest-versioned match (state_5.sqlite over state_4)
newest() {
	local f
	f=$(ls -1 $1 2>/dev/null | sort -V | tail -1)
	[[ -n $f ]] && printf '%s' "$f"
}

# alone_in_cwd PID CWD MATCHER: no other top-level process of this agent
# runs in the same directory. MATCHER is a function taking a pid.
alone_in_cwd() {
	local me=$1 cwd=$2 match=$3 p pp
	for p in "${!COMM[@]}"; do
		[[ $p == "$me" ]] && continue
		"$match" "$p" || continue
		pp=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
		"$match" "$pp" && continue # a worker of another instance
		[[ $(proc_cwd "$p") == "$cwd" ]] && return 1
	done
	return 0
}

# A resolved session: set CMD and DETAIL.
agent_result() { # agent_result ID HOW RESUME_CMD FALLBACK_CMD [CWD]
	local id=$1 how=$2
	if [[ -n $id ]]; then
		CMD=$3
		DETAIL=$(jq -cn --arg id "$id" --arg how "$how" '{sessionId: $id, exact: true, how: $how}')
	else
		CMD=$4
		DETAIL='{"sessionId": null, "exact": false, "how": "fallback"}'
	fi
	[[ -n ${5:-} ]] && CWD_OVERRIDE=$5
	return 0
}

# ------------------------------------------------------------------ codex
codex_argv() { # ARGV for PID with any interpreter (a wrapper script's bash) dropped
	read_argv "$1"
	local a0=${ARGV[0]:-}
	[[ ${a0##*/} != codex && ${ARGV[1]:-} == */codex ]] && ARGV=(${ARGV[@]+"${ARGV[@]:1}"})
	return 0
}

is_codex() {
	codex_argv "$1"
	local a0=${ARGV[0]:-}
	[[ ${COMM[$1]:-} == codex* || ${a0##*/} == codex ]] || return 1
	[[ ${ARGV[1]:-} != app-server ]] # the shared daemon is not a pane's agent
}

detect_codex() {
	local pid=$1 id="" how="" home start cwd f bin
	is_codex "$pid" || return 1
	home=$(proc_env "$pid" CODEX_HOME)
	home=${home:-$HOME/.codex}
	cwd=$(proc_cwd "$pid")
	start=$(proc_start_epoch "$pid")

	while read -r f; do # older Codex keeps its rollout file open
		[[ $f =~ /rollout-.*($UUID)\.jsonl$ ]] && { id=${BASH_REMATCH[1]}; how=open-file; break; }
	done < <(open_files "$pid")
	if [[ -z $id && -n $start ]]; then # its log tags rows pid:<pid>:<uuid>
		id=$(sq "$(newest "$home/logs_*.sqlite")" "select thread_id from logs where process_uuid like 'pid:$pid:%' and thread_id is not null and ts >= $start order by ts desc, ts_nanos desc limit 1") && how=process-log
	fi
	# A terminal thread is source 'cli', or 'vscode' since Codex's TUI went through its shared
	# app-server (0.16x); not 'exec' (one-shot) or a subagent's JSON.
	if [[ -z $id && -n $start && -n $cwd ]] && alone_in_cwd "$pid" "$cwd" is_codex; then
		id=$(sq "$(newest "$home/state_*.sqlite")" "select id from threads where cwd = $(sql_str "$cwd") and source in ('cli', 'vscode') and archived = 0 and updated_at >= $start order by updated_at desc limit 1") && how=recent-in-project
	fi
	codex_argv "$pid"
	if [[ -z $id && ${ARGV[1]:-} == resume && ${ARGV[2]:-} =~ ^$UUID$ ]]; then
		id=${ARGV[2]} how=argv
	fi
	[[ $id =~ ^$UUID$ ]] || id=""
	bin=${ARGV[0]:-codex}
	[[ ${bin##*/} == codex && $bin != */installs/codex/[0-9]*/* ]] || bin=codex
	bin=$(printf '%q' "$bin")
	[[ $home != "$HOME/.codex" ]] && bin="CODEX_HOME=$(printf '%q' "$home") $bin"
	agent_result "$id" "$how" "$bin resume $id" "$bin resume" "$cwd"
}

# ----------------------------------------------------------- cursor agent
is_cursor() {
	read_argv "$1"
	# Its node process is named MainThread; argv[0] is .../bin/cursor-agent
	# (argv[1] when it is launched through a wrapper script).
	[[ ${ARGV[0]:-} == *cursor-agent* || ${ARGV[1]:-} == */cursor-agent ]]
}

detect_cursor() {
	local pid=$1 id="" how="" cfg start cwd f hash d newest_t=0 t keep=()
	is_cursor "$pid" || return 1
	cfg=$(proc_env "$pid" CURSOR_CONFIG_DIR)
	cfg=${cfg:-$HOME/.cursor}
	cwd=$(proc_cwd "$pid")
	start=$(proc_start_epoch "$pid")

	while read -r f; do # <config>/chats/<md5 of project>/<chat id>/store.db
		[[ $f =~ /chats/[0-9a-f]{32}/([^/]+)/store\.db ]] && { id=${BASH_REMATCH[1]}; how=open-file; break; }
	done < <(open_files "$pid")
	if [[ -z $id && -n $start && -n $cwd ]] && alone_in_cwd "$pid" "$cwd" is_cursor; then
		if command -v md5sum >/dev/null; then hash=$(printf '%s' "$cwd" | md5sum | cut -c1-32); else hash=$(printf '%s' "$cwd" | md5 -q); fi
		for d in "$cfg/chats/$hash"/*/; do
			[[ -f $d/store.db ]] || continue
			t=$(stat -c %Y "$d/store.db" 2>/dev/null || stat -f %m "$d/store.db")
			((t >= start && t > newest_t)) && { newest_t=$t; id=$(basename "$d"); how=recent-in-project; }
		done
	fi
	read_argv "$pid"
	if [[ -z $id ]] && id=$(argv_value --resume) && [[ -n $id && $id != -* ]]; then how=argv; else [[ $how ]] || id=""; fi
	f=$(argv_value --model) && keep+=(--model "$f")
	argv_has --force -f && keep+=(--force)
	f=$( ((${#keep[@]})) && quote_argv ${keep[@]+"${keep[@]}"})
	agent_result "$id" "$how" "cursor-agent --resume $(printf '%q' "$id")${f:+ $f}" "cursor-agent ls" "$cwd"
}

# ------------------------------------------------------------------ crush
is_crush() {
	read_argv "$1"
	local a0=${ARGV[0]:-}
	[[ ${a0##*/} == crush && ${ARGV[1]:-} != run ]] # `crush run` is one-shot
}

detect_crush() {
	local pid=$1 id="" how="" start cwd data db keep=() f
	is_crush "$pid" || return 1
	cwd=$(argv_value --cwd -c) || cwd=$(proc_cwd "$pid")
	data=$(argv_value --data-dir -D) || data=$cwd/.crush
	db=$data/crush.db
	start=$(proc_start_epoch "$pid")

	if [[ -n $start ]] && alone_in_cwd "$pid" "$cwd" is_crush; then
		id=$(sq "$db" "select id from sessions where parent_session_id is null and updated_at >= $start order by updated_at desc limit 1") && how=recent-in-project
	fi
	read_argv "$pid"
	if [[ -z $id ]] && id=$(argv_value --session -s) && [[ -n $id ]]; then how=argv; else [[ $how ]] || id=""; fi
	[[ $data != "$cwd/.crush" ]] && keep+=(--data-dir "$data")
	argv_has -yy && keep+=(-yy)
	argv_has -y --yolo && keep+=(-y)
	f=$( ((${#keep[@]})) && quote_argv ${keep[@]+"${keep[@]}"})
	agent_result "$id" "$how" "crush --session $(printf '%q' "$id")${f:+ $f}" "crush --continue${f:+ $f}" "$cwd"
}

# ----------------------------------------------------------------- gemini
detect_gemini() {
	local pid=$1
	read_argv "$pid"
	[[ ${ARGV[*]:-} =~ (^|/|[[:space:]])gemini([[:space:]]|$) ]] || return 1
	# Gemini resumes by project and index, never by id: the newest is the
	# best available, so it is marked inexact.
	CMD="gemini --resume latest"
	DETAIL='{"sessionId": null, "exact": false, "how": "latest-in-project"}'
	CWD_OVERRIDE=$(proc_cwd "$pid")
}

# --------------------------------------------------------------- opencode
# The TUI only: `opencode`, a path to it, or with a flag, a path or `.` first. Never a
# subcommand (`opencode serve` is its shared service, `opencode run` one-shot), nor opencode-pty.
is_opencode() {
	read_argv "$1"
	local a0=${ARGV[0]:-}
	[[ ${a0##*/} == opencode ]] || return 1
	[[ -z ${ARGV[1]:-} || ${ARGV[1]} == [-/.~]* ]]
}

# The TUI titles its pane "OC | <session title>". Its session: --session from argv; else the one
# session in its directory with that title, asked of `opencode session list` with the pane's own
# HOME and XDG dirs; else the newest there since it started, when it is alone in that directory,
# marked inexact. A pane of another user, or with an environment that can't be read, is not asked.
# One krull-opencode started (a launcher for local models: it becomes opencode, the model only in
# its environment) comes back through it, or its model would be gone. It has its own pid in
# KRULL_SESSION_OWNER_PID; one that only inherited that from a krull session's shell has another's.
detect_opencode() {
	local pid=$1 id="" how="" exact=true cwd start want list uid v data cfg prefix="" keep=() f bin=opencode
	local -a envs=()
	is_opencode "$pid" || return 1
	cwd=$(proc_cwd "$pid")
	start=$(proc_start_epoch "$pid")
	data=$(proc_env "$pid" XDG_DATA_HOME) || data=""
	cfg=$(proc_env "$pid" XDG_CONFIG_HOME) || cfg=""
	if id=$(argv_value --session -s) && [[ -n $id ]]; then
		how=argv
	else
		id=""
		uid=$(stat -c %u "/proc/$pid" 2>/dev/null || ps -o uid= -p "$pid" 2>/dev/null | tr -d ' ')
		if [[ -n $cwd && -r /proc/$pid/environ && $uid == "$(id -u)" ]]; then
			for v in HOME XDG_DATA_HOME XDG_CONFIG_HOME XDG_STATE_HOME XDG_CACHE_HOME; do
				f=$(proc_env "$pid" "$v") && [[ -n $f ]] && envs+=("$v=$f")
			done
			list=$(cd "$cwd" 2>/dev/null && env -u XDG_DATA_HOME -u XDG_CONFIG_HOME -u XDG_STATE_HOME -u XDG_CACHE_HOME \
				${envs[@]+"${envs[@]}"} timeout 5 opencode session list --format json </dev/null 2>/dev/null) || list=""
			want=${PANE_TITLE:-}
			if [[ $want == "OC | "* ]]; then
				id=$(jq -r --arg d "$cwd" --arg t "${want#OC | }" '[.[]? | select(.directory == $d and .title == $t) | .id] | if length == 1 then .[0] else empty end' <<<"$list" 2>/dev/null) && [[ -n $id ]] && how=title
			fi
			if [[ -z $id && -n $start ]] && alone_in_cwd "$pid" "$cwd" is_opencode; then
				id=$(jq -r --arg d "$cwd" --argjson s "$((start * 1000))" '[.[]? | select(.directory == $d and (.updated // 0) >= $s)] | sort_by(-.updated) | .[0].id // empty' <<<"$list" 2>/dev/null) &&
					[[ -n $id ]] && how=recent-in-project exact=false
			fi
		fi
	fi
	read_argv "$pid"
	# The id goes into a command line that restore runs through a shell.
	[[ $id =~ ^ses_[A-Za-z0-9]+$ ]] || id=""
	[[ -n $data && $data != "$HOME/.local/share" ]] && prefix+="XDG_DATA_HOME=$(printf '%q' "$data") "
	[[ -n $cfg && $cfg != "$HOME/.config" ]] && prefix+="XDG_CONFIG_HOME=$(printf '%q' "$cfg") "
	[[ $(proc_env "$pid" KRULL_SESSION_OWNER_PID) == "$pid" ]] && bin=krull-opencode
	argv_has --auto && keep+=(--auto)
	[[ $bin == opencode ]] && argv_has --standalone && keep+=(--standalone) # krull-opencode adds its own
	f=$( ((${#keep[@]})) && quote_argv ${keep[@]+"${keep[@]}"})
	agent_result "$id" "$how" "${prefix}$bin --session $id${f:+ $f}" "${prefix}$bin --continue${f:+ $f}" "$cwd"
	# Where its sessions are kept, for restore to tell whether a turn was cut short.
	DETAIL=$(jq -c --argjson e "$exact" --arg d "${data:-$HOME/.local/share}/opencode" '.exact = (.exact and $e) | . + {dataDir: $d}' <<<"$DETAIL")
}

# -------------------------------------------------------------------- pi
# The TUI only: `pi`, or its path, with none of the one-shot/subcommand modes. A positional
# prompt is fine (pi starts its TUI with it); `-p`, `--mode`, subcommands and opencode-style
# helpers are not.
is_pi() {
	read_argv "$1"
	local a0=${ARGV[0]:-} a i=1
	[[ ${a0##*/} == pi ]] || return 1
	a=${ARGV[1]:-}
	case " install remove uninstall update list config auth mcp help " in *" $a "*) return 1 ;; esac
	while ((i < ${#ARGV[@]})); do
		a=${ARGV[i]}
		case $a in
		--) break ;;
		-p | --print | --print=* | --mode | --mode=* | --export | --export=* | --list-models | --list-models=* | --help | -h | --version | -v) return 1 ;;
		esac
		((i++))
	done
	return 0
}

# Flags worth carrying over to the resumed TUI. The session/prompt flags are dropped and the
# exact session is put back below; secrets (--api-key) are never copied into a snapshot.
pi_keep_args() {
	local -a out=()
	local i=1 a
	while ((i < ${#ARGV[@]})); do
		a=${ARGV[i]}
		case $a in
		--) break ;;
		--provider | --model | --models | --thinking | --tools | --exclude-tools | --extension | -e | --skill | --prompt-template | --theme | --use-theme | --tui-mode | --append-system-prompt)
			out+=("$a" "${ARGV[i + 1]:-}")
			((i += 2))
			continue ;;
		--provider=* | --model=* | --models=* | --thinking=* | --tools=* | --exclude-tools=* | --extension=* | --skill=* | --prompt-template=* | --theme=* | --use-theme=* | --tui-mode=* | --append-system-prompt=*)
			out+=("$a") ;;
		-t | -xt)
			out+=("$a" "${ARGV[i + 1]:-}")
			((i += 2))
			continue ;;
		--approve | -a | --no-approve | -na | --offline | --no-extensions | -ne | --no-mcp | --no-skills | -ns | --no-prompt-templates | -np | --no-themes | --no-context-files | -nc | --verbose | --no-builtin-tools | -nbt | --no-tools | -nt)
			out+=("$a") ;;
		esac
		((i++))
	done
	((${#out[@]})) && quote_argv ${out[@]+"${out[@]}"}
}

# The running Pi's session, from its own arguments, environment and pane title (common.sh's
# pi_session_locate). Its session ID or file path on --session/--session-id is exact; a title
# name is exact; a new session or --continue is matched in its sessions folder; anything less
# sure is marked inexact and falls back to --continue. The agent/session directories, when
# away from the defaults, are carried in the environment so restore opens the same store.
detect_pi() {
	local pid=$1 id="" how="" exact=true cwd start file adir sdir args prefix="" f
	is_pi "$pid" || return 1
	cwd=$(proc_cwd "$pid")
	start=$(proc_start_epoch "$pid")
	pi_session_locate "$pid" "$cwd" "${PANE_TITLE:-}" "$start"
	file=$PI_FILE id=$PI_SID adir=$PI_ADIR sdir=$PI_SDIR how=$PI_HOW exact=$PI_EXACT
	[[ $PI_NO_SESSION == 1 ]] && exact=false
	[[ $id =~ ^[A-Za-z0-9._-]+$ ]] || id=""
	read_argv "$pid"
	args=$(pi_keep_args)
	[[ -n $adir && $adir != "$HOME/.pi/agent" ]] && prefix+="PI_CODING_AGENT_DIR=$(printf '%q' "$adir") "
	[[ -n $sdir && $sdir != "$adir/sessions" ]] && prefix+="PI_CODING_AGENT_SESSION_DIR=$(printf '%q' "$sdir") "
	if [[ -n $id ]]; then
		CMD="${prefix}pi --session $(printf '%q' "$id")${args:+ $args}"
		DETAIL=$(jq -cn --arg id "$id" --arg how "$how" --argjson exact "$exact" --arg f "$file" --arg sd "$sdir" --arg ad "$adir" \
			'{sessionId: $id, exact: $exact, how: $how, sessionFile: (if $f == "" then null else $f end), sessionDir: $sd, agentDir: $ad}')
	else
		if [[ $PI_NO_SESSION == 1 ]]; then
			CMD="${prefix}pi${args:+ $args}" how=no-session
		else
			CMD="${prefix}pi --continue${args:+ $args}"
		fi
		DETAIL=$(jq -cn --arg how "${how:-fallback}" --arg sd "$sdir" --arg ad "$adir" \
			'{sessionId: null, exact: false, how: $how, sessionFile: null, sessionDir: $sd, agentDir: $ad}')
	fi
	CWD_OVERRIDE=$cwd
	return 0
}

# Ordinary programs worth relaunching. ":all:" relaunches anything.
PROGRAMS=" $(opt @revive-programs 'vim nvim vi man less more tail top htop btop watch ssh mosh journalctl lazygit lazydocker yazi ranger k9s tmux-revive') "
INTERPRETERS=" sh bash zsh dash ksh python python3 node perl ruby "

# restored_program PID: the program pane-init.sh (PID) runs, through `SHELL -i +m -c CMD` or as
# that shell once it has exec'd the command -> its ARGV, and fg (detect_program's) set to it.
# Only what is in pane-init's own process group: not something the shell's rc files left behind.
restored_program() {
	local p i
	for p in $(descendants "$1"); do
		[[ $p == "$1" ]] && continue
		[[ $(ps -o pgid= -p "$p" 2>/dev/null | tr -d ' ') == "$1" ]] || continue
		read_argv "$p"
		((${#ARGV[@]})) || continue
		# the shell pane-init runs it through, `SHELL [-f] -i +m -c CMD`, unless that exec'd it
		for ((i = 1; i + 1 < ${#ARGV[@]}; i++)); do
			[[ ${ARGV[i]} == +m && ${ARGV[i + 1]} == -c ]] && continue 2
		done
		fg=$p
		return 0
	done
	ARGV=()
	return 1
}

detect_program() { # foreground job of the pane's tty
	local shell_pid=$1 fg name
	fg=$(ps -o tpgid= -p "$shell_pid" 2>/dev/null | tr -d ' ')
	[[ -z $fg || $fg -le 0 ]] && return 1
	# The pane's own process is the foreground job: idle if it is a shell,
	# the program itself if the pane was started as `tmux new-window less`.
	# A shell running a script (`bash .../panel.sh`) is not idle.
	read_argv "$fg"
	((${#ARGV[@]})) || return 1
	[[ $fg == "$shell_pid" && " sh bash zsh fish dash ksh tcsh nu " == *" ${COMM[$shell_pid]#-} "* &&
		(-z ${ARGV[1]:-} || ${ARGV[1]} == -*) ]] && return 1
	# A pane a restore brought back: pane-init.sh runs its command with no job control, so it
	# stays the foreground job, and the program is the one it runs.
	if [[ $INTERPRETERS == *" ${ARGV[0]##*/} "* && ${ARGV[1]:-} == */scripts/pane-init.sh ]]; then
		restored_program "$fg" || return 1
	fi
	name=${ARGV[0]##*/}
	# A script run through its interpreter goes by the script's name, the way
	# `tmux-revive panel` runs as `bash .../scripts/panel.sh`.
	[[ $INTERPRETERS == *" $name "* && -n ${ARGV[1]:-} && ${ARGV[1]} != -* ]] && name=${ARGV[1]##*/}
	# The panel comes back as `tmux-revive panel` from the install it ran
	# from, whatever its scripts are called inside.
	if [[ $name == panel.sh && ${ARGV[1]} == */scripts/panel.sh && -x ${ARGV[1]%/scripts/panel.sh}/bin/tmux-revive ]]; then
		[[ ${ARGV[2]:-} == --* ]] && return 1 # --once, --rows...: not the live panel
		name=tmux-revive
		ARGV=("${ARGV[1]%/scripts/panel.sh}/bin/tmux-revive" panel)
	fi
	# The Rust panel runs as its own binary: installed (vendor/bin) or a checkout's build.
	if [[ $name == tmux-revive-panel ]]; then
		local r=${ARGV[0]%/vendor/bin/tmux-revive-panel}
		[[ $r == "${ARGV[0]}" ]] && r=${ARGV[0]%/panel-rs/target/release/tmux-revive-panel}
		[[ $r != "${ARGV[0]}" && -x $r/bin/tmux-revive ]] || return 1
		[[ ${ARGV[1]:-} == --* ]] && return 1 # --once: not the live panel
		name=tmux-revive
		ARGV=("$r/bin/tmux-revive" panel)
	fi
	[[ $PROGRAMS == *" :all: "* || $PROGRAMS == *" $name "* ]] || return 1
	[[ $name == nvim ]] && nvim_strip_revive
	# The argv as it ran, -S included if vim had one. Adding -S for a
	# Session.vim that merely sits in the directory would source a file vim
	# never trusted (a cloned repo can ship one).
	CMD=$(quote_argv ${ARGV[@]+"${ARGV[@]}"})
	DETAIL=$(jq -cn --arg n "$name" '{program: $n}')
	[[ $name == nvim ]] && nvim_capture "$fg"
	return 0
}

# A restored nvim runs with the flags restore gave it (--cmd ...restore(), -S <snapshot>/...):
# its plain command drops them, since that snapshot is pruned in time.
nvim_strip_revive() {
	local -a out=()
	local i=0
	while ((i < ${#ARGV[@]})); do
		if [[ ${ARGV[i]} == --cmd && ${ARGV[i + 1]:-} == *REVIVE_NVIM_LUA* ]] ||
			[[ ${ARGV[i]} == -S && ${ARGV[i + 1]:-} == "$DIR"/* ]]; then
			((i += 2))
			continue
		fi
		out+=("${ARGV[i]}")
		((i++))
	done
	ARGV=(${out[@]+"${out[@]}"})
}

# nvim_capture PID: ask the running nvim, over its socket, for its own session (tabs, splits,
# cursors, folds) and the text of every buffer not yet written, into $work/nvim-TAG.{vim,json}.
# Its socket is the one its --embed server listens on (nvim.<pid>.0), or its --listen address.
# An nvim waiting at a prompt is not asked (the request would wait for you); this pane's files
# from the last snapshot stand in, when they are this same nvim's.
nvim_capture() {
	local fg=$1 p sock="" listen tag client f uid
	# Only an nvim this user runs. A pane can hold another user's shell (su), and what runs
	# there is theirs to choose: never talked to, and its binary never run, from here.
	uid=$(stat -c %u "/proc/$fg" 2>/dev/null || ps -o uid= -p "$fg" 2>/dev/null | tr -d ' ')
	[[ -n $uid && $uid == "$(id -u)" ]] || return 0
	listen=$(argv_value --listen) && [[ -S $listen && -O $listen ]] && sock=$listen
	if [[ -z $sock ]]; then
		for p in $(descendants "$fg"); do
			for f in "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/nvim.$p.0" "${TMPDIR:-/tmp}"/nvim."${USER:-}"/*/nvim."$p".0; do
				[[ -S $f && -O $f ]] && { sock=$f; break 2; }
			done
		done
	fi
	[[ -n $sock ]] || return 0
	p=${sock##*/nvim.} p=${p%.0}
	[[ $p =~ ^[0-9]+$ ]] || p=0
	tag=${PANE_TAG}-$p
	# The client is that nvim's own binary, which the daemon's PATH may not reach, when it is
	# a file only this user or root can change; else the nvim on PATH.
	client=$(readlink "/proc/$fg/exe" 2>/dev/null) || client=""
	if [[ -z $client || ! -f $client || ! -x $client ]] ||
		[[ -n $(find "$client" -maxdepth 0 \( -perm -020 -o -perm -002 \) 2>/dev/null) ]] ||
		! uid=$(stat -c %u "$client" 2>/dev/null) || [[ $uid != 0 && $uid != "$(id -u)" ]]; then
		client=nvim
	fi
	if ! timeout 3 "$client" -l "$REVIVE_ROOT/scripts/nvim-revive.lua" save "$sock" "$work" "$tag" </dev/null >/dev/null 2>&1; then
		rm -f "$work/nvim-$tag.vim" "$work/nvim-$tag.json"
		cp -p "$DIR/last/nvim-$tag.vim" "$DIR/last/nvim-$tag.json" "$work/" 2>/dev/null || return 0
	fi
	[[ -f $work/nvim-$tag.vim && -f $work/nvim-$tag.json ]] || return 0
	DETAIL=$(jq -c --arg s "nvim-$tag.vim" --arg u "nvim-$tag.json" '. + {session: $s, unsaved: $u}' <<<"$DETAIL")
}

# ------------------------------------------------------------------- panes
stamp=$(date +%Y%m%dT%H%M%S)
work=$(mktemp -d "$DIR/.save.XXXXXX")
on_exit "rm -rf $(printf '%q' "$work")"
: >"$work/panes.jsonl"
lines=$(opt @revive-scrollback 2000)
S=$'\x1f'
fmt="#{session_name}${S}#{session_attached}${S}#{window_index}${S}#{window_name}${S}#{window_layout}${S}#{window_active}${S}#{automatic-rename}${S}#{window_zoomed_flag}${S}#{pane_index}${S}#{pane_id}${S}#{pane_pid}${S}#{pane_current_path}${S}#{pane_active}${S}#{pane_title}${S}#{session_last_attached}${S}#{@agent}${S}#{@agent-at}${S}#{@agent-key}"

count=0 agents=0
while IFS=$S read -r sess attached widx wname layout wactive autoren zoomed pidx pid ppid cwd pactive title lastatt agent agentat agentkey; do
	kind=shell CMD="" DETAIL='{}' CWD_OVERRIDE="" PANE_TITLE=$title
	for p in $(descendants "$ppid"); do
		if detect_claude "$p"; then kind=claude; break; fi
		if detect_codex "$p"; then kind=codex; break; fi
		if detect_cursor "$p"; then kind=cursor; break; fi
		if detect_crush "$p"; then kind=crush; break; fi
		if detect_gemini "$p"; then kind=gemini; break; fi
		if detect_opencode "$p"; then kind=opencode; break; fi
		if detect_pi "$p"; then kind=pi; break; fi
	done
	PANE_TAG=${pid#%}
	if [[ $kind == shell ]] && detect_program "$ppid"; then kind=program; fi
	[[ $kind =~ ^(claude|codex|cursor|crush|gemini|opencode|pi)$ ]] && ((agents++))
	# Agents resume by project directory: start each where its session lives.
	[[ -n $CWD_OVERRIDE ]] && cwd=$CWD_OVERRIDE

	scroll=""
	if [[ $kind == shell && $lines -gt 0 ]]; then
		scroll="scroll-${pid#%}.txt"
		tm capture-pane -t "$pid" -p -e -S "-$lines" 2>/dev/null |
			awk '{ l[NR] = $0 } NF { last = NR } END { for (i = 1; i <= last; i++) print l[i] }' >"$work/$scroll" # drop trailing blank lines
	fi

	jq -cn \
		--arg session "$sess" --arg attached "$attached" --arg lastatt "$lastatt" \
		--arg widx "$widx" --arg wname "$wname" --arg layout "$layout" \
		--arg wactive "$wactive" --arg autoren "$autoren" --arg zoomed "$zoomed" \
		--arg pidx "$pidx" --arg cwd "$cwd" --arg pactive "$pactive" --arg title "$title" \
		--arg agent "$agent" --arg agentat "$agentat" --arg agentkey "$agentkey" \
		--arg kind "$kind" --arg cmd "$CMD" --argjson detail "$DETAIL" --arg scroll "$scroll" \
		'{session: $session, attached: ($attached | tonumber > 0), last_attached: ($lastatt | tonumber? // 0),
		  window: ($widx | tonumber), window_name: $wname, layout: $layout,
		  window_active: ($wactive == "1"), auto_rename: ($autoren == "on"), zoomed: ($zoomed == "1"),
		  pane: ($pidx | tonumber), cwd: $cwd, active: ($pactive == "1"), title: $title,
		  agent: (if $agent == "" then null else $agent end), agent_at: (if $agentat == "" then null else $agentat end),
		  agent_key: (if $agentkey == "" then null else $agentkey end),
		  kind: $kind, cmd: (if $cmd == "" then null else $cmd end), detail: $detail,
		  scrollback: (if $scroll == "" then null else $scroll end)}' >>"$work/panes.jsonl"
	((count++))
done < <(tm list-panes -a -F "$fmt")

# No panes left after a close means you shut everything down yourself: keep
# that as an empty snapshot. Any other empty save is a server on its way out.
if ((count == 0)) && [[ $reason != close ]]; then
	log "nothing to save ($reason)"
	exit 0
fi

jq -s --arg at "$(now_iso)" --arg host "$(hostname 2>/dev/null || uname -n)" --arg reason "$reason" '
  {version: 1, saved_at: $at, host: $host, reason: $reason,
   sessions: (group_by(.session) | map({
     name: .[0].session, attached: .[0].attached, last_attached: .[0].last_attached,
     windows: (group_by(.window) | map({
       index: .[0].window, name: .[0].window_name, layout: .[0].layout,
       active: .[0].window_active, auto_rename: .[0].auto_rename, zoomed: .[0].zoomed,
       panes: (sort_by(.pane) | map({index: .pane, cwd, active, title, agent, agent_at, agent_key, kind, cmd, detail, scrollback}))
     }))
   }))}' "$work/panes.jsonl" >"$work/state.json"

# Unchanged layout and processes: refresh the latest snapshot in place rather
# than piling up identical copies every interval.
last="$DIR/last"
same() { cmp -s <(jq -S 'del(.saved_at, .reason)' "$1") <(jq -S 'del(.saved_at, .reason)' "$2"); }
if [[ -f $last/state.json ]] && same "$last/state.json" "$work/state.json"; then
	target=$(cd -P "$last" && pwd)
	rm -f "$target"/scroll-*.txt "$target"/nvim-*.vim "$target"/nvim-*.json
else
	target="$DIR/snapshots/$stamp"
	[[ -e $target ]] && target+="-$$"
	mkdir -p "$target"
fi
mv "$work"/scroll-*.txt "$work"/nvim-*.vim "$work"/nvim-*.json "$target"/ 2>/dev/null
mv "$work/state.json" "$target/state.json"
ln -sfn "$target" "$last"

# Prune old snapshots.
keep=$(opt @revive-keep 30)
mapfile -t old < <(find "$DIR/snapshots" -mindepth 1 -maxdepth 1 -type d | sort -r | tail -n +"$((keep + 1))")
((${#old[@]})) && rm -rf ${old[@]+"${old[@]}"}

log "saved $count panes, $agents agent sessions ($reason) -> ${target##*/}"
# Everything is closed: end the server the way tmux would have.
if ((count == 0)) && same_server && [[ $(opt @revive-exit-empty on) == on && -z $(tm list-sessions -F x 2>/dev/null) ]]; then
	tm kill-server 2>/dev/null
fi
if [[ $reason == manual && $quiet == 0 ]]; then
	tm display-message "tmux-revive: saved $count panes, $agents agent sessions" 2>/dev/null
fi
exit 0

#!/usr/bin/env bash
# End-to-end test on a private tmux server (never touches yours):
# build sessions with a fake Claude Code process, save, kill the server,
# start a fresh one the way `tmux` does after a reboot, auto-restore, check.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/revive-e2e.XXXXXX")
# bash --norc everywhere: your rc files must not change PATH under the test,
# or a typed `claude` could reach the real CLI.
export REVIVE_SOCKET=$T/sock REVIVE_DIR=$T/data SHELL=/bin/bash
# Run from inside tmux, $TMUX would point plain `tmux` at your server.
unset TMUX TMUX_PANE XDG_STATE_HOME # and never your state dir (agents run with it set)
mkdir -p "$T/sh"
printf '#!/bin/sh\nexec /bin/bash --norc --noprofile "$@"\n' >"$T/sh/bash"
chmod +x "$T/sh/bash"
export REVIVE_SHELL=$T/sh/bash
FAKEHOME=$T/home
mkdir -p "$FAKEHOME/.claude/sessions" "$T/bin" "$T/proj"
PATH="$T/bin:$PATH"
# Nor your home or XDG dirs, for anything this test starts: its panel once read your agent-say
# links there and ran ssh to your servers. An ssh is refused and written down (checked at the end).
export HOME=$FAKEHOME XDG_CONFIG_HOME=$FAKEHOME/.config XDG_DATA_HOME=$FAKEHOME/.local/share XDG_CACHE_HOME=$FAKEHOME/.cache
printf '#!/bin/sh\necho "$*" >>%q\necho "e2e: ssh refused" >&2\nexit 255\n' "$T/ssh-attempts" >"$T/bin/ssh"
chmod +x "$T/bin/ssh"
export AGENT_SAY_SSH=$T/bin/ssh
t() { tmux -S "$REVIVE_SOCKET" -f /dev/null "$@"; }
pass=0 fail=0
check() {
	if eval "$2"; then
		printf '  \033[32mpass\033[0m %s\n' "$1"; ((pass++))
	else
		printf '  \033[31mFAIL\033[0m %s\n' "$1"; ((fail++))
	fi
}
# gone SOCKET: end the tmux server on SOCKET and wait until it has exited. kill-server returns
# before it has, and a client started on that socket meanwhile joins the dying server and goes
# with it ("server exited unexpectedly"), so every check after it fails.
REAL_TMUX=$(command -v tmux)
gone() {
	local pid
	pid=$("$REAL_TMUX" -S "$1" -f /dev/null display-message -p '#{pid}' 2>/dev/null)
	"$REAL_TMUX" -S "$1" -f /dev/null kill-server 2>/dev/null
	[[ -n $pid ]] || return 0
	for _ in $(seq 100); do kill -0 "$pid" 2>/dev/null || return 0; sleep 0.05; done
	echo "tmux server $pid on $1 still running 5 s after kill-server" >&2
}
# still_ours: the processes of this run, by command line, or by environment for what its tmux servers
# started from $ROOT (revive.tmux, daemon.sh, save.sh, restore.sh, agent-say), whose command
# lines hold no $T. Read from /proc in bash, so the scan never finds itself.
still_ours() {
	local d p a e
	STILL=()
	for d in /proc/[0-9]*; do
		p=${d#/proc/}
		[[ $p == "$$" || $p == "$BASHPID" ]] && continue
		a=() e=()
		mapfile -d '' a 2>/dev/null <"$d/cmdline" || continue
		mapfile -d '' e 2>/dev/null <"$d/environ"
		[[ "${a[*]} ${e[*]}" == *"$T/"* ]] && STILL+=("$p")
	done
	((${#STILL[@]}))
}
cleanup() {
	[[ $T == */revive-e2e.* ]] || return # never an empty $T: "/" would match everything
	for k in sock sock2 sock3 sock4 sock5 sock6 sock7 sock8 sock9; do gone "$T/$k"; done
	# A revive.tmux still running as its server is killed starts that server again with its
	# next tmux call (list-keys), and a daemon.sh lives as long as its server: round again
	# until nothing of this run is left.
	for i in $(seq 20); do
		still_ours || break
		kill $( ((i > 10)) && echo -KILL) "${STILL[@]}" 2>/dev/null
		sleep 0.2
	done
	((${#STILL[@]})) && echo "e2e: still running after cleanup: ${STILL[*]}" >&2
	[[ -n ${KEEP:-} ]] || rm -rf "$T"
}
trap cleanup EXIT

# A stand-in `claude` that records how it was launched and stays running.
cat >"$T/bin/claude" <<EOF
#!/usr/bin/env bash
echo "\$PWD \$*" >>"$T/claude-launches"
while :; do sleep 1; done
EOF
chmod +x "$T/bin/claude"

t new-session -d -s work -x 200 -y 50 -c "$T/proj" "$REVIVE_SHELL"
t set-option -g default-shell "$REVIVE_SHELL"
t split-window -h -t work:1 -c /tmp 2>/dev/null || t split-window -h -t work -c /tmp
t send-keys -t work:0.1 'echo marker-from-before-reboot' Enter
t new-window -t work -n pager -c "$T/proj" "less /etc/hostname"
t new-session -d -s agent -c "$T/proj"
# The panel, the way `tmux-revive panel` runs it: the Rust panel's binary (vendor/bin, or a
# build in panel-rs/target/release that answers --probe with this tree's VERSION), or with
# none, or REVIVE_PANEL_BASH=1 in the environment, bash .../scripts/panel.sh.
export AGENT_SAY_MAILBOX=$T/mail/mailbox.md AGENT_SAY_KNOWN_HOSTS=$T/known_hosts AGENT_SAY_KEYSCAN=false REVIVE_PANEL_SPLASH=0 REVIVE_PANEL_LOADBOX=0 AGENT_SAY_REVIVE_GAP=0
t new-window -d -t agent -n panel -c "$T/proj" "$ROOT/bin/tmux-revive panel"
t send-keys -t agent "$T/bin/claude --model opus 'do not resend this prompt'" Enter
sleep 1
# Its pane is one a plain click on a link opens the link in (revive.tmux's MouseUp1Pane): the Rust
# panel by its name, the bash one by the pid it marks its pane with.
check "the live panel's pane is the one link clicks open in ($(t display -p -t agent:panel '#{pane_current_command} #{@revive-panel}'))" "[[ \$(t display -p -t agent:panel '#{||:#{==:#{pane_current_command},tmux-revive-panel},#{@revive-panel}}') == 1 && \$(t show -pqv -t agent:panel @revive-panel) =~ ^[0-9]+\$ ]]"

# Register it the way Claude Code does: <config>/sessions/<pid>.json
cpid=$(pgrep -f "$T/bin/claude" | head -1)
start=$(awk '{print $22}' /proc/"$cpid"/stat 2>/dev/null)
printf '{"pid":%s,"sessionId":"11111111-2222-3333-4444-555555555555","cwd":"%s","procStart":"%s","name":"demo","bridgeSessionId":"session_x"}' \
	"$cpid" "$T/proj" "$start" >"$FAKEHOME/.claude/sessions/$cpid.json"

# Stand-ins for Codex and Cursor that expose sessions the way the real ones
# do (needs sqlite3): Codex through its logs/state databases, Cursor through
# the chat store.db it holds open.
AGENTS=0
if command -v sqlite3 >/dev/null; then
	AGENTS=1
	export CODEX_HOME=$T/codex CURSOR_CONFIG_DIR=$T/cursor
	mkdir -p "$CODEX_HOME" "$T/codexA" "$T/codexB" "$T/cur"
	sqlite3 "$CODEX_HOME/logs_2.sqlite" "create table logs(id integer primary key, ts integer, ts_nanos integer, thread_id text, process_uuid text)"
	sqlite3 "$CODEX_HOME/state_5.sqlite" "create table threads(id text primary key, cwd text, source text, archived integer, updated_at integer)"
	for tool in codex; do
		printf '#!/usr/bin/env bash\necho "$PWD $*" >>"%s/%s-launches"\nwhile :; do sleep 1; done\n' "$T" "$tool" >"$T/bin/$tool"
		chmod +x "$T/bin/$tool"
	done
	CHASH=$(printf '%s' "$T/cur" | md5sum | cut -c1-32)
	STORE=$CURSOR_CONFIG_DIR/chats/$CHASH/chat-abc123/store.db
	mkdir -p "$(dirname "$STORE")" && : >"$STORE"
	printf '#!/usr/bin/env bash\necho "$PWD $*" >>"%s/cursor-launches"\nexec 3<"%s"\nwhile :; do sleep 1; done\n' "$T" "$STORE" >"$T/bin/cursor-agent"
	chmod +x "$T/bin/cursor-agent"

	t new-session -d -s cx -c "$T/codexA" "$REVIVE_SHELL"
	t send-keys -t cx "CODEX_HOME=$CODEX_HOME $T/bin/codex" Enter
	t new-window -t cx -c "$T/codexB" "$REVIVE_SHELL"
	t send-keys -t cx:1 "CODEX_HOME=$CODEX_HOME $T/bin/codex resume 01aaaaaa-0000-7000-8000-000000000000" Enter
	t new-session -d -s cu -c "$T/cur" "$REVIVE_SHELL"
	t send-keys -t cu "CURSOR_CONFIG_DIR=$CURSOR_CONFIG_DIR $T/bin/cursor-agent --model gpt-9 'old prompt'" Enter
	sleep 1.5
	now=$(date +%s)
	pidA=$(pgrep -f "^bash $T/bin/codex\$")
	# A: the log ties its pid to a thread. B: only the state table knows, as a newer Codex writes
	# it (its TUI's threads are source 'vscode'), beside a newer one-shot `codex exec` thread.
	sqlite3 "$CODEX_HOME/logs_2.sqlite" "insert into logs(ts, ts_nanos, thread_id, process_uuid) values ($now, 0, '01aaaaaa-1111-7000-8000-000000000001', 'pid:$pidA:x')"
	sqlite3 "$CODEX_HOME/state_5.sqlite" "insert into threads values ('01aaaaaa-2222-7000-8000-000000000002', '$T/codexB', 'vscode', 0, $now), ('01aaaaaa-3333-7000-8000-000000000003', '$T/codexB', 'cli', 0, $((now - 86400))), ('01aaaaaa-4444-7000-8000-000000000004', '$T/codexB', 'exec', 0, $((now + 5)))"
fi

# A real nvim with an edit not yet written and a split, its swap files kept in the test.
NVIM=0
nvsock() { # the socket of the test's nvim (its --embed server)
	local p f
	for p in $(pgrep -f -- "--embed.*$T/nvswap"); do
		for f in "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/nvim.$p.0" "${TMPDIR:-/tmp}"/nvim."${USER:-}"/*/nvim."$p".0; do
			[[ -S $f ]] && { echo "$f"; return; }
		done
	done
}
nvx() { timeout 3 nvim --server "$(nvsock)" --remote-expr "$1" </dev/null 2>/dev/null; }
if command -v nvim >/dev/null; then
	NVIM=1
	mkdir -p "$T/ed" "$T/nvswap"
	printf 'one\ntwo\nthree\n' >"$T/ed/notes.txt"
	t new-session -d -s ed -x 120 -y 30 -c "$T/ed" "$REVIVE_SHELL"
	t send-keys -t ed "nvim --clean --cmd 'set directory=$T/nvswap//' notes.txt" Enter
	sleep 1.5
	t send-keys -t ed 'jAUNSAVED' Escape ':vsplit' Enter
	sleep 0.5
	nv_before=$(nvx 'json_encode([getline(1, "$"), getcurpos()[1:2], winnr("$")])')
fi

# Hostile input, all in one session dropped again after the restore: names
# that are tmux formats, forged Claude records, a planted Session.vim.
# #() jobs run with the server's environment; '##' makes a literal '#'.
export REVIVE_PWNED=$T/pwned
EVIL='x#(touch $REVIVE_PWNED)' EVILW='w#(touch $REVIVE_PWNED)'
t new-session -d -s "${EVIL//#/##}" -n "${EVILW//#/##}" -c "$T/proj" "$REVIVE_SHELL"
t new-window -t "=$EVIL" -c "$T/proj" "$REVIVE_SHELL"
t send-keys -t "=$EVIL:1" "$T/bin/claude forged-a" Enter
t new-window -t "=$EVIL" -c "$T/proj" "$REVIVE_SHELL"
t send-keys -t "=$EVIL:2" "$T/bin/claude forged-b" Enter
mkdir -p "$T/vimproj" && : >"$T/vimproj/Session.vim"
ln -s "$(command -v sleep)" "$T/bin/vim"
t new-window -t "=$EVIL" -c "$T/vimproj" "$REVIVE_SHELL"
t send-keys -t "=$EVIL:3" "$T/bin/vim 300" Enter
sleep 1
fa=$(pgrep -f "$T/bin/claude forged-a") fb=$(pgrep -f "$T/bin/claude forged-b")
# a: a shell command for an id, start time right. b: a real UUID, no procStart.
printf '{"pid":%s,"sessionId":"x; touch %s/pwned2","procStart":"%s"}' "$fa" "$T" "$(awk '{print $22}' /proc/"$fa"/stat)" >"$FAKEHOME/.claude/sessions/$fa.json"
printf '{"pid":%s,"sessionId":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"}' "$fb" >"$FAKEHOME/.claude/sessions/$fb.json"

# A revive dir older versions left readable by everyone gets closed up.
mkdir -p "$REVIVE_DIR/snapshots" && chmod 755 "$REVIVE_DIR" && : >"$REVIVE_DIR/revive.log" && chmod 644 "$REVIVE_DIR/revive.log"

# A pane named with agent-say: a pane option, gone with the server unless saved.
t set-option -p -t work:0.1 @agent scribe
t set-option -p -t work:0.1 @agent-at 2026-01-02T03:04:05Z
# The key agent-say's permissions go by (one per tab): kept for a pane with a name or none.
# The pager's will be held by a pane already there when restore runs: it gets none.
t set-option -p -t work:0.1 @agent-key tab-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
t set-option -p -t work:0.0 @agent-key tab-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
t set-option -p -t work:1 @agent-key tab-cccccccccccccccccccccccccccccccc

# The Rust panel runs as its own binary, no interpreter: installed in vendor/bin, or a checkout's
# build. Stand-ins whose argv is just that path (a -- argument: not the live panel), in a tree
# with a bin/tmux-revive, which restore relaunches (here it only sleeps).
mkdir -p "$T/inst/bin" "$T/inst/vendor/bin" "$T/inst/panel-rs/target/release"
printf '#!/bin/sh\nexec sleep 600\n' >"$T/inst/bin/tmux-revive" && chmod +x "$T/inst/bin/tmux-revive"
t new-window -d -t agent -n rp1 "bash -c 'exec -a \"\$0\" cat' $T/inst/vendor/bin/tmux-revive-panel"
t new-window -d -t agent -n rp2 "bash -c 'exec -a \"\$0\" cat' $T/inst/panel-rs/target/release/tmux-revive-panel"
t new-window -d -t agent -n rp3 "bash -c 'exec -a \"\$0\" cat --' $T/inst/vendor/bin/tmux-revive-panel"
sleep 0.5

# A stand-in OpenCode TUI: it answers `opencode session list --format json` from the data dir in
# its environment, as the real one does from its database, and otherwise records how it was
# launched and stays running, as `opencode ARGS` (a flag first). Each pane is titled as the real
# TUI titles its own: "OC | <session title>".
cat >"$T/bin/opencode" <<EOF
#!/usr/bin/env bash
[[ \$1 == session && \$2 == list ]] && exec cat "\${XDG_DATA_HOME:-\$HOME/.local/share}/opencode/list.json"
[[ -n \${1:-} && \$1 != [-/.~]* ]] && exit 0 # any other subcommand (api, serve, run): done at once, never a TUI
echo "\$PWD \$*" >>"$T/opencode-launches"
exec -a "\$0" bash -c 'while :; do sleep 1; done' "\$0" "\$@"
EOF
chmod +x "$T/bin/opencode"
# A stand-in krull-opencode, the launcher that runs OpenCode on a local model: as the real one, it
# becomes opencode (exec) with --standalone first, its model and a key in the environment alone,
# and leaves a watcher behind. Always found before a real one further down the PATH.
cat >"$T/bin/krull-opencode" <<EOF
#!/bin/bash
echo "\$PWD \$*" >>"$T/krull-launches"
echo "\$\$" >>"$T/krull-pids"
export KRULL_SESSION_OWNER_PID=\$\$ OPENCODE_CONFIG_CONTENT='{"providers": {"krull": {"settings": {"apiKey": "sk-e2e-krull"}}}}'
(while kill -0 \$\$ 2>/dev/null; do sleep 1; done) </dev/null >/dev/null 2>&1 &
exec opencode --standalone "\$@"
EOF
chmod +x "$T/bin/krull-opencode"
mkdir -p "$T/ocdata/opencode" "$T/ocdir" "$T/ocalone" "$T/ocother"
oc_pane() { # [OC_RUN=COMMAND] oc_pane WINDOW DIR TITLE [ARGS]: a stand-in OpenCode in its own window of session oc
	local w=$1 d=$2 ti=$3; shift 3
	if t has-session -t oc 2>/dev/null; then t new-window -d -t "oc:$w" -c "$d" "env XDG_DATA_HOME=$T/ocdata ${OC_RUN:-opencode} $*"
	else t new-session -d -s oc -c "$d" "env XDG_DATA_HOME=$T/ocdata ${OC_RUN:-opencode} $*"; fi
	[[ -n $ti ]] && t select-pane -t "oc:$w" -T "$ti"
}
oc_pane 0 "$T/ocdir" 'OC | Alpha'
oc_pane 1 "$T/ocdir" 'OC | Beta'
oc_pane 2 "$T/ocdir" 'OC | Beta' --session ses_fromargv --auto
oc_pane 3 "$T/ocdir" 'OC | Gamma'
oc_pane 4 "$T/ocalone" ''
# Started by krull-opencode, its session known and not; and by hand, with --standalone, from a
# shell inside a krull session, whose variable it only inherits.
OC_RUN=krull-opencode oc_pane 5 "$T/ocdir" 'OC | Krull' --auto
OC_RUN=krull-opencode oc_pane 6 "$T/ocdir" 'OC | Gamma' --auto
OC_RUN="KRULL_SESSION_OWNER_PID=$$ opencode" oc_pane 7 "$T/ocdir" 'OC | Inherited' --standalone --auto
sleep 0.5
ocnow=$(($(date +%s) * 1000))
jq -n --arg d "$T/ocdir" --arg a "$T/ocalone" --arg o "$T/ocother" --argjson n "$ocnow" '[
	{id: "ses_gamma1", title: "Gamma", updated: ($n + 3000), directory: $d},
	{id: "ses_gamma2", title: "Gamma", updated: ($n + 2000), directory: $d},
	{id: "ses_alpha", title: "Alpha", updated: ($n + 1000), directory: $d},
	{id: "ses_beta", title: "Beta", updated: $n, directory: $d},
	{id: "ses_krull", title: "Krull", updated: $n, directory: $d},
	{id: "ses_inherited", title: "Inherited", updated: $n, directory: $d},
	{id: "ses_alphaelsewhere", title: "Alpha", updated: ($n + 9000), directory: $o},
	{id: "ses_recent", title: "Delta", updated: ($n + 5000), directory: $a},
	{id: "ses_old", title: "Old", updated: 1000, directory: $a}]' >"$T/ocdata/opencode/list.json"

# A stand-in Pi TUI: it answers nothing, records how it was launched, and stays running. Its
# sessions are JSONL files in an explicit store named by PI_CODING_AGENT_SESSION_DIR; a named
# session shows in its pane's title ("π - NAME - folder").
cat >"$T/bin/pi" <<EOF
#!/usr/bin/env bash
echo "\$PWD \$*" >>"$T/pi-launches"
exec -a "\$0" bash -c 'while :; do sleep 1; done' "\$0" "\$@"
EOF
chmod +x "$T/bin/pi"
mkdir -p "$T/pi-agent" "$T/pi-store" "$T/pidir"
pidir=$(cd "$T/pidir" && pwd -P)
cat >"$T/pi-store/2026-01-02T03-04-05-678Z_pi-demo-id.jsonl" <<PIJSON
{"type":"session","version":3,"id":"pi-demo-id","timestamp":"2026-01-02T03:04:05.678Z","cwd":"$pidir"}
{"type":"session_info","id":"x","parentId":null,"timestamp":"2026-01-02T03:04:06.000Z","name":"Pi demo"}
PIJSON
pi_pane() { # pi_pane WINDOW DIR TITLE [ARGS]: a stand-in Pi in its own window of session pi
	local w=$1 d=$2 ti=$3; shift 3
	if t has-session -t pi 2>/dev/null; then
		t new-window -d -t "pi:$w" -c "$d" "env PI_CODING_AGENT_DIR=$T/pi-agent PI_CODING_AGENT_SESSION_DIR=$T/pi-store $T/bin/pi $*"
	else
		t new-session -d -s pi -c "$d" "env PI_CODING_AGENT_DIR=$T/pi-agent PI_CODING_AGENT_SESSION_DIR=$T/pi-store $T/bin/pi $*"
	fi
	[[ -n $ti ]] && t select-pane -t "pi:$w" -T "$ti"
}
pi_pane 0 "$pidir" 'π - Pi demo - pidir' --model gpt-9 'old prompt'
pi_pane 1 "$pidir" 'π - pidir' --session pi-argv-id --approve
sleep 0.5

echo "save"
HOME=$FAKEHOME bash "$ROOT/scripts/save.sh" manual --quiet
state=$REVIVE_DIR/last/state.json
check "snapshot written" "[[ -f $state ]]"
check "revive dir is 700" "[[ \$(stat -c %a $REVIVE_DIR) == 700 ]]"
check "nothing in it readable by group or others" "[[ -z \$(find $REVIVE_DIR ! -type l -perm /077) ]]"
check "forged claude records ignored (bad id, no procStart)" "jq -e '[.. | objects | select(.kind? == \"claude\")] | length == 1' $state >/dev/null && ! grep -q -e pwned2 -e aaaaaaaa-bbbb $state"
check "Session.vim in the cwd does not add -S" "jq -e '.. | objects | select(.kind? == \"program\" and .cwd == \"$T/vimproj\") | .cmd | (test(\"vim 300\") and (test(\"-S\") | not))' $state >/dev/null"
check "claude pane resolved to its session" "jq -e '.. | objects | select(.kind? == \"claude\") | .cmd | test(\"--resume 11111111-2222-3333-4444-555555555555\")' $state >/dev/null"
check "prompt argument dropped, --model kept" "jq -e '.. | objects | select(.kind? == \"claude\") | .cmd | (test(\"resend\") | not) and test(\"--model opus\")' $state >/dev/null"
check "remote control carried over" "jq -e '.. | objects | select(.kind? == \"claude\") | .cmd | test(\"--remote-control demo\")' $state >/dev/null"
check "pager pane captured as a program" "jq -e '[.. | objects | select(.kind? == \"program\") | .cmd] | any(test(\"less\"))' $state >/dev/null"
check "panel captured as \`tmux-revive panel\` from its install" "jq -e --arg c \"$ROOT/bin/tmux-revive panel\" '[.. | objects | select(.kind? == \"program\") | .cmd] | index(\$c)' $state >/dev/null"
check "the Rust panel's binary, installed or a checkout's build, captured as \`tmux-revive panel\`" \
	"[[ \$(jq --arg c \"$T/inst/bin/tmux-revive panel\" '[.. | objects | select(.kind? == \"program\" and .cmd == \$c)] | length' $state) == 2 ]]"
check "and with a -- argument it isn't the live panel" "! grep -q 'tmux-revive-panel' $state"
check "agent-say's tab keys saved, a pane's own" "[[ \$(jq -r '[.sessions[] | select(.name==\"work\") | .windows[] | .panes[] | .agent_key // \"-\"] | join(\" \")' $state) == 'tab-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb tab-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa tab-cccccccccccccccccccccccccccccccc' ]]"
check "split pane cwd kept" "jq -e '[.sessions[] | select(.name==\"work\") | .windows[0].panes[].cwd] | index(\"/tmp\")' $state >/dev/null"

if ((AGENTS)); then
	cx() { jq -r --arg d "$1" '.. | objects | select(.kind? == "'"$2"'" and .cwd == $d) | .cmd' "$state"; }
	check "codex: thread found through its process log" "[[ \$(cx $T/codexA codex) == *'resume 01aaaaaa-1111-7000-8000-000000000001' ]]"
	check "codex: resumed-then-switched thread found by recency, not argv" "[[ \$(cx $T/codexB codex) == *'resume 01aaaaaa-2222-7000-8000-000000000002' ]]"
	check "codex: CODEX_HOME carried over" "[[ \$(cx $T/codexA codex) == CODEX_HOME=* ]]"
	check "cursor: chat id from its open store.db, --model kept, prompt dropped" "[[ \$(cx $T/cur cursor) == 'cursor-agent --resume chat-abc123 --model gpt-9' ]]"
	pkill -f "$T/bin/codex"; pkill -f "$T/bin/cursor-agent"
fi

ocw() { jq -r --argjson w "$1" '.sessions[] | select(.name == "oc") | .windows[] | select(.index == $w) | .panes[0] | '"${2:-.cmd}" "$state"; }
check "opencode: its pane's title names its session: that one, exact" "[[ \$(ocw 0) == 'XDG_DATA_HOME=$T/ocdata '*'opencode --session ses_alpha' && \$(ocw 0 '.detail | \"\(.exact) \(.how)\"') == 'true title' ]]"
check "opencode: two in one directory, titled apart: each its own session" "[[ \$(ocw 1) == *'opencode --session ses_beta' && \$(ocw 0 .kind) == opencode && \$(ocw 1 .kind) == opencode ]]"
check "opencode: --session on its command line: that one, exact, --auto kept" "[[ \$(ocw 2) == *'opencode --session ses_fromargv --auto' && \$(ocw 2 '.detail.how') == argv ]]"
check "opencode: a title two sessions share, others in its directory: no session guessed" "[[ \$(ocw 3) == 'XDG_DATA_HOME=$T/ocdata '*'opencode --continue' && \$(ocw 3 '.detail.sessionId') == null ]]"
check "opencode: alone in its directory, untitled: the newest since it started, marked inexact" "[[ \$(ocw 4) == *'opencode --session ses_recent' && \$(ocw 4 '.detail.exact') == false ]]"
check "opencode: where its sessions are kept is recorded, for restore" "[[ \$(ocw 0 .detail.dataDir) == '$T/ocdata/opencode' ]]"
check "krull-opencode: saved as itself, its session and --auto kept, without the --standalone it adds ($(ocw 5))" "[[ \$(ocw 5) == 'XDG_DATA_HOME=$T/ocdata '*'krull-opencode --session ses_krull --auto' && \$(ocw 5 '\"\(.kind) \(.detail.exact)\"') == 'opencode true' ]]"
check "krull-opencode: its session not known: its own --continue ($(ocw 6))" "[[ \$(ocw 6) == 'XDG_DATA_HOME=$T/ocdata '*'krull-opencode --continue --auto' ]]"
check "opencode with a krull session's variable inherited: plain opencode, --standalone kept" "[[ \$(ocw 7) == 'XDG_DATA_HOME=$T/ocdata '*'opencode --session ses_inherited --auto --standalone' && \$(ocw 7) != *krull* ]]"
check "krull-opencode: the key in its environment is nowhere in what was saved" "grep -q sk-e2e-krull /proc/\$(head -n 1 $T/krull-pids)/environ && ! grep -rq -e sk-e2e-krull -e OPENCODE_CONFIG -e apiKey $REVIVE_DIR"
piw() { jq -r --argjson w "$1" '.sessions[] | select(.name == "pi") | .windows[] | select(.index == $w) | .panes[0] | '"${2:-.cmd}" "$state"; }
check "pi: its pane's title names its session: that one, exact, --model kept, prompt dropped" "[[ \$(piw 0) == 'PI_CODING_AGENT_DIR=$T/pi-agent PI_CODING_AGENT_SESSION_DIR=$T/pi-store pi --session pi-demo-id --model gpt-9' && \$(piw 0 '.detail | \"\(.exact) \(.how)\"') == 'true title' && \$(piw 0) != *resend* ]]"
check "pi: --session on its command line: that one, exact, --approve kept" "[[ \$(piw 1) == 'PI_CODING_AGENT_DIR=$T/pi-agent PI_CODING_AGENT_SESSION_DIR=$T/pi-store pi --session pi-argv-id --approve' && \$(piw 1 '.detail.how') == argv ]]"
pkill -f "$T/bin/pi"
pkill -f "$T/bin/opencode"
: >"$T/krull-launches"
: >"$T/pi-launches"

echo "reboot"
gone "$T/sock"
pkill -f "$T/bin/claude"
: >"$T/claude-launches"
t new-session -d -s 0 "$REVIVE_SHELL" # what a bare `tmux` makes
t set-option -p -t 0 @agent-key tab-cccccccccccccccccccccccccccccccc # a pane already there holds the pager's key
t set-option -g default-shell "$REVIVE_SHELL"
# The Claude Code was at work when it shut down: busy in the snapshot, its turn never ended.
jq '(.sessions[].windows[].panes[] | select(.kind == "claude") | .detail.status) = "busy"' "$state" >"$T/state.json" && cat "$T/state.json" >"$state"
mkdir -p "$FAKEHOME/.claude/projects/-p"
printf '{"type":"assistant","timestamp":"%s","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"toolu_b","name":"Bash","input":{}}]}}\n' \
	"$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" >"$FAKEHOME/.claude/projects/-p/11111111-2222-3333-4444-555555555555.jsonl"
bash "$ROOT/scripts/restore.sh" --auto
sleep 2

check "format names restored literally" "t has-session -t \"=\$EVIL\" && [[ \$(t display -p -t \"=\$EVIL:0\" '#{window_name}') == \"\$EVILW\" ]]"
check "format names did not run their #()" "[[ ! -e $T/pwned && ! -e $T/pwned2 ]]"
t kill-session -t "=$EVIL"
sessions=$(t list-sessions -F '#{session_name}' | sort | tr '\n' ' ')
want='agent work '
((AGENTS)) && want='agent cu cx work '
((NVIM)) && want=${want/work /ed work }
want=${want/work /oc work } # the stand-in OpenCode panes
want=${want/work /pi work } # the stand-in Pi panes
check "sessions back, placeholder gone ($sessions)" "[[ '$sessions' == '$want' ]]"
check "work has 2 windows" "[[ \$(t list-windows -t work | wc -l) -eq 2 ]]"
check "first window has 2 panes" "[[ \$(t list-panes -t work:0 | wc -l) -eq 2 ]]"
check "layout restored exactly" "[[ \$(t display -p -t work:0 '#{window_layout}' | jq -c '[.L.c[].w]') == '[100,99]' ]]"
check "claude resumed exactly once, in its project" "[[ \$(wc -l <$T/claude-launches) -eq 1 ]] && grep -q '^$T/proj --resume 11111111-2222-3333-4444-555555555555' $T/claude-launches"
check "agent-say name and its date restored" "[[ \$(t display -p -t work:0.1 '#{@agent} #{@agent-at}') == 'scribe 2026-01-02T03:04:05Z' && -z \$(t display -p -t work:0.0 '#{@agent}') ]]"
check "agent-say's tab keys restored, named or not, never one a pane already holds" "[[ \$(t display -p -t work:0.1 '#{@agent-key}') == tab-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa && \$(t display -p -t work:0.0 '#{@agent-key}') == tab-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb && -z \$(t display -p -t work:1 '#{@agent-key}') ]]"
check "scrollback replayed" "t capture-pane -p -t work:0.1 -S -50 | grep -q marker-from-before-reboot"
check "pager relaunched" "t list-panes -a -F '#{pane_current_command}' | grep -q less"
check "panel relaunched" "pgrep -f '$ROOT/scripts/panel.sh' >/dev/null || pgrep -fx '$ROOT/(vendor/bin|panel-rs/target/release)/tmux-revive-panel' >/dev/null"
cpane=$(grep -o 'pane %[0-9]*: interrupted at shutdown' "$REVIVE_DIR/revive.log" | grep -o '%[0-9]*')
claude_pane() { # the pane the resumed stand-in claude runs in
	local c p
	c=$(pgrep -f "$T/bin/claude --resume 11111111" | head -n 1)
	while [[ -n $c && $c -gt 1 ]]; do
		p=$(t list-panes -a -F '#{pane_pid} #{pane_id}' | awk -v c="$c" '$1 == c {print $2}')
		[[ -n $p ]] && { echo "$p"; return; }
		c=$(ps -o ppid= -p "$c" | tr -d ' ')
	done
}
check "the Claude Code cut short, and only it, is to be asked to go on ($cpane)" "[[ \$(grep -c 'at shutdown, asking it to carry on' $REVIVE_DIR/revive.log) == 1 && -n \$cpane && \$cpane == \$(claude_pane) ]]"

if ((AGENTS)); then
	check "codex panes relaunched into their threads" "grep -q 'codexA resume 01aaaaaa-1111' $T/codex-launches && grep -q 'codexB resume 01aaaaaa-2222' $T/codex-launches"
	check "cursor relaunched into its chat" "grep -q 'cur --resume chat-abc123 --model gpt-9' $T/cursor-launches"
fi

check "opencode panes relaunched into their sessions" "grep -qx '$T/ocdir --session ses_alpha' $T/opencode-launches && grep -qx '$T/ocdir --session ses_fromargv --auto' $T/opencode-launches && grep -qx '$T/ocdir --continue' $T/opencode-launches"
check "krull-opencode panes relaunched through it, into their sessions" "grep -qx '$T/ocdir --session ses_krull --auto' $T/krull-launches && grep -qx '$T/ocdir --continue --auto' $T/krull-launches && [[ \$(wc -l <$T/krull-launches) == 2 ]]"
check "pi panes relaunched into their sessions, flags kept" "grep -qx '$T/pidir --session pi-demo-id --model gpt-9' $T/pi-launches && grep -qx '$T/pidir --session pi-argv-id --approve' $T/pi-launches && [[ \$(wc -l <$T/pi-launches) == 2 ]]"
HOME=$FAKEHOME REVIVE_DIR=$T/ocresave bash "$ROOT/scripts/save.sh" manual --quiet
kr_again=$(state=$T/ocresave/last/state.json ocw 5)
check "a restored krull-opencode is saved again as itself ($kr_again)" "[[ \$kr_again == 'XDG_DATA_HOME=$T/ocdata '*'krull-opencode --session ses_krull --auto' ]]"
# No krull-opencode where the pane's shell looks: never plain opencode instead, which could take a
# local model's session to a cloud one. On a PATH of its own, which can't reach a real one in your
# ~/.local/bin.
mkdir -p "$T/nokrull"
ln -s "$T/bin/opencode" "$T/nokrull/opencode"
echo "XDG_DATA_HOME=$T/ocdata krull-opencode --session ses_nokrull --auto" >"$T/pi-nokrull"
t new-window -d -t oc: -n nokrull -c "$T/ocdir" "PATH=$T/nokrull:/usr/bin:/bin REVIVE_SHELL=$REVIVE_SHELL $ROOT/scripts/pane-init.sh '' $T/pi-nokrull"
for _ in $(seq 30); do t capture-pane -p -t oc:nokrull | grep -q 'exited 127' && break; sleep 0.2; done
check "krull-opencode gone at the restore: a shell, its command shown, and no plain opencode" "t capture-pane -p -J -t oc:nokrull | grep -q 'krull-opencode --session ses_nokrull --auto' && t capture-pane -p -t oc:nokrull | grep -q 'exited 127' && ! grep -q ses_nokrull $T/opencode-launches"
t kill-window -t oc:nokrull

if ((NVIM)); then
	for _ in $(seq 30); do [[ -n $(nvsock) ]] && break; sleep 0.2; done
	sleep 0.5
	check "nvim saved its own session and unsaved text into the snapshot" "jq -e '.. | objects | select(.detail?.program == \"nvim\") | .detail.session' $state >/dev/null && ls $REVIVE_DIR/last/nvim-*.json >/dev/null"
	check "nvim: no swap-file prompt after its server was killed" "! t capture-pane -p -t ed | grep -q -e ATTENTION -e 'Found a swap'"
	check "nvim: same text, cursor and windows as before ($nv_before)" "[[ \$(nvx 'json_encode([getline(1, \"\$\"), getcurpos()[1:2], winnr(\"\$\")])') == '$nv_before' && '$nv_before' == *UNSAVED* ]]"
	check "nvim: the text is still unsaved, the file untouched" "[[ \$(nvx '&modified') == 1 && \$(cat $T/ed/notes.txt) == \$'one\\ntwo\\nthree' ]]"
	check "nvim: the copies restore handed it are gone" "[[ -z \$(ls $REVIVE_DIR/panes/ | grep nvim) ]]"
	# The next reboot: saved from the restored nvim, it keeps its own command line, not the
	# flags restore gave it, and comes back the same again.
	HOME=$FAKEHOME bash "$ROOT/scripts/save.sh" manual --quiet
	nvcmd=$(jq -r '.. | objects | select(.detail?.program == "nvim") | .cmd' "$REVIVE_DIR/last/state.json")
	check "nvim saved again from the restored one, with its own command line ($nvcmd)" "[[ \$nvcmd == *'nvim --clean --cmd'*notes.txt && \$nvcmd != *REVIVE* && \$nvcmd != *' -S '* ]] && jq -e '.. | objects | select(.detail?.program == \"nvim\") | .detail.session' $REVIVE_DIR/last/state.json >/dev/null"
	t kill-session -t ed
	bash "$ROOT/scripts/restore.sh"
	for _ in $(seq 30); do [[ -n $(nvsock) ]] && break; sleep 0.2; done
	sleep 0.5
	check "nvim: a second restore brings the same text, cursor and windows back" "[[ \$(nvx 'json_encode([getline(1, \"\$\"), getcurpos()[1:2], winnr(\"\$\")])') == '$nv_before' && \$(nvx '&modified') == 1 ]] && ! t capture-pane -p -t ed | grep -q -e ATTENTION -e 'Found a swap'"
fi

echo "second restore is a no-op"
bash "$ROOT/scripts/restore.sh"
sleep 1
check "no duplicate claude" "[[ \$(wc -l <$T/claude-launches) -eq 1 ]]"

# Claude Code started by krull-claude, the launcher that runs it on a local model: saved, rebooted
# and restored on a server and in a home of its own.
echo "krull-claude"
mkdir -p "$T/kr" "$T/krhome" "$T/krdir"
# A stand-in Claude Code that keeps its session's record under its pid, as the real one does, its
# id the one it resumes or E2E_SID, and is known by its full path, as an installed one is.
cat >"$T/kr/claude" <<EOF
#!/bin/bash
echo "\$PWD \$*" >>"$T/kr/claude-launches"
id=\${E2E_SID:-} prev=""
for a in "\$@"; do [[ \$prev == --resume ]] && id=\$a; prev=\$a; done
cfg=\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}
mkdir -p "\$cfg/sessions"
printf '{"pid":%s,"sessionId":"%s","cwd":"%s","procStart":"%s"}' "\$\$" "\$id" "\$PWD" "\$(awk '{print \$22}' /proc/\$\$/stat)" >"\$cfg/sessions/\$\$.json"
exec -a "$T/kr/claude" bash -c 'while :; do sleep 1; done' "$T/kr/claude" "\$@"
EOF
# And a stand-in krull-claude: as the real one, it becomes claude (exec) with its own flags before
# yours, the local address and a token in the environment alone, and leaves a watcher behind.
# Always found before a real one further down the PATH.
cat >"$T/bin/krull-claude" <<EOF
#!/bin/bash
echo "\$PWD \$*" >>"$T/kr/krull-launches"
echo "\$\$" >>"$T/kr/krull-pids"
print="" own="" extra=()
for a in "\$@"; do
	case \$a in -p | --print) print=1 ;; --settings | --settings=*) own=1 ;; esac
done
[[ -n \$print ]] && extra+=(--permission-mode acceptEdits)
[[ -z \$own ]] && extra+=(--settings '{"permissions":{"disableAutoMode":"disable"}}')
export KRULL_SESSION_OWNER_PID=\$\$
(while kill -0 \$\$ 2>/dev/null; do sleep 1; done) </dev/null >/dev/null 2>&1 &
ANTHROPIC_AUTH_TOKEN=sk-e2e-krullclaude ANTHROPIC_BASE_URL=http://localhost:4000 exec "$T/kr/claude" "\${extra[@]}" "\$@"
EOF
chmod +x "$T/kr/claude" "$T/bin/krull-claude"
k() { env -u CLAUDE_CONFIG_DIR HOME="$T/krhome" "$REAL_TMUX" -S "$T/sock4" -f /dev/null "$@"; }
kr_run() { # kr_run SCRIPT [ARGS]: one of tmux-revive's scripts on that server, its snapshots in KR_DIR or kr/data
	env -u CLAUDE_CONFIG_DIR HOME="$T/krhome" REVIVE_SOCKET="$T/sock4" REVIVE_DIR="${KR_DIR:-$T/kr/data}" bash "$ROOT/scripts/$1" "${@:2}"
}
kr_boot() { # the server, as a bare \`tmux\` starts it
	k new-session -d -s 0 "$REVIVE_SHELL"
	k set-option -g default-shell "$REVIVE_SHELL"
}
krs='{"permissions":{"disableAutoMode":"disable"}}' # the --settings it adds
kr_started() { # kr_started N: wait until that many stand-in Claude Codes have
	for _ in $(seq 50); do [[ $(wc -l <"$T/kr/claude-launches") -ge $1 ]] && break; sleep 0.2; done 2>/dev/null
	sleep 0.5
}
krid() { echo "$1$1$1$1$1$1$1$1-2222-3333-4444-555555555555"; }
kr_boot
k new-session -d -s kr -c "$T/krdir" "E2E_SID=$(krid a) krull-claude --model opus --permission-mode plan 'do not resend this'"
k new-window -d -t kr:1 -c "$T/krdir" "E2E_SID=$(krid b) krull-claude --settings $T/own.json --permission-mode acceptEdits --verbose"
k new-window -d -t kr:2 -c "$T/krdir" "E2E_SID=$(krid c) krull-claude -p --permission-mode acceptEdits --effort high 'do not resend this'"
k new-window -d -t kr:3 -c "$T/krdir" "E2E_SID=$(krid d) CLAUDE_CONFIG_DIR=$T/krhome/.claude-work krull-claude -p 'do not resend this'"
# By hand, from a shell inside a krull session, whose variable it only inherits; those settings its own.
k new-window -d -t kr:4 -c "$T/krdir" "E2E_SID=$(krid e) KRULL_SESSION_OWNER_PID=$$ $T/kr/claude --settings '$krs' --verbose"
kr_started 5
kr_run save.sh manual --quiet
krw() { jq -r --argjson w "$1" '.sessions[] | select(.name == "kr") | .windows[] | select(.index == $w) | .panes[0] | "\(.kind) \(.cmd)"' "${KR_DIR:-$T/kr/data}/last/state.json"; }
kr_all() { for w in 0 1 2 3 4; do krw "$w"; done; }
kr_saved=$(kr_all)
kr_flags=(" --model opus --permission-mode plan" " --settings $T/own.json --permission-mode acceptEdits --verbose" " --permission-mode acceptEdits --effort high" "")
check "krull-claude: saved as itself, its session and your flags kept, without the --settings it adds ($(krw 0))" "[[ \$(krw 0) == 'claude krull-claude --resume $(krid a)${kr_flags[0]}' ]]"
check "krull-claude: --settings and --permission-mode of your own kept ($(krw 1))" "[[ \$(krw 1) == 'claude krull-claude --resume $(krid b)${kr_flags[1]}' ]]"
check "krull-claude -p: the --permission-mode it adds dropped, the same one given by you kept ($(krw 2))" "[[ \$(krw 2) == 'claude krull-claude --resume $(krid c)${kr_flags[2]}' ]]"
check "krull-claude: its CLAUDE_CONFIG_DIR carried over, nothing it adds kept ($(krw 3))" "[[ \$(krw 3) == 'claude CLAUDE_CONFIG_DIR=$T/krhome/.claude-work krull-claude --resume $(krid d)' ]]"
check "claude with a krull session's variable inherited: plain claude, its --settings kept ($(krw 4))" "[[ \$(krw 4) == 'claude $T/kr/claude --resume $(krid e) --settings '*disableAutoMode*' --verbose' ]]"
check "krull-claude: the token and address in its environment are nowhere in what was saved" "grep -q sk-e2e-krullclaude /proc/\$(head -n 1 $T/kr/krull-pids)/environ && [[ -f $T/kr/data/last/state.json ]] && ! grep -rq -e sk-e2e-krullclaude -e localhost:4000 -e ANTHROPIC_ -e KRULL_ $T/kr/data"
kr_reboot() {
	gone "$T/sock4"
	: >"$T/kr/claude-launches"
	: >"$T/kr/krull-launches"
	kr_boot
}
kr_reboot
kr_run restore.sh --auto
kr_started 5
kr_relaunched() { # every krull-claude pane through it once, with its flags, and the plain one not
	local i n=0 ids=(a b c d)
	for i in 0 1 2 3; do grep -qxF -e "$T/krdir --resume $(krid "${ids[i]}")${kr_flags[i]}" "$T/kr/krull-launches" && ((n++)); done
	((n == 4)) && [[ $(wc -l <"$T/kr/krull-launches") == 4 ]]
}
check "krull-claude panes relaunched through it, into their sessions" kr_relaunched
check "what it adds reaches claude once" "grep -qxF -e '$T/krdir --settings $krs --resume $(krid a)${kr_flags[0]}' $T/kr/claude-launches && [[ \$(wc -l <$T/kr/claude-launches) == 5 ]]"
KR_DIR=$T/kr/again kr_run save.sh manual --quiet
check "restored ones are saved again as themselves" "[[ \$kr_saved == *krull-claude* && \$(KR_DIR=$T/kr/again kr_all) == \"\$kr_saved\" ]]"
# No krull-claude where the panes' shells look: never plain claude instead, which would go on with
# a local model's conversation on your own account. On a PATH of its own, which can't reach a real
# one in your ~/.local/bin.
mkdir -p "$T/nokrull"
ln -sf "$T/kr/claude" "$T/nokrull/claude"
for c in "$REAL_TMUX" "$(command -v jq)"; do ln -sf "$c" "$T/nokrull/${c##*/}"; done
kr_reboot
PATH=$T/nokrull:/usr/bin:/bin kr_run restore.sh --auto
kr_started 1
kr_gone() { for w in 0 1 2 3; do k capture-pane -p -t "kr:$w" | grep -q 'exited 127' || return 1; done; }
for _ in $(seq 30); do kr_gone && break; sleep 0.2; done
check "krull-claude gone at the restore: a shell, its command shown, and no plain claude ($(wc -l <"$T/kr/claude-launches") started, the plain one)" "k capture-pane -p -J -t kr:0 | grep -q 'krull-claude --resume $(krid a)' && kr_gone && [[ \$(wc -l <$T/kr/claude-launches) == 1 ]] && grep -q $(krid e) $T/kr/claude-launches"
gone "$T/sock4"

# The everyday flow, end to end, through tmux's own config: close the
# terminal you are attached from (a plain detach), "reboot", then type
# `tmux attach` in a new shell. No keys, no tmux-revive commands.
echo "close the terminal, reboot, tmux attach"
gone "$T/sock"
pkill -f "$T/bin/claude"
: >"$T/claude-launches"
unset REVIVE_SOCKET
cat >"$T/tmux.conf" <<CONF
set -g default-shell $REVIVE_SHELL
set -g @revive-interval 0
set -g @revive-shutdown-hook off
run-shell '$ROOT/revive.tmux'
CONF
# `tmux` here means the real tmux reading this config on the private socket.
real_tmux=$(command -v tmux)
printf '#!/bin/sh\nexec %q -S %q -f %q "$@"\n' "$real_tmux" "$T/sock2" "$T/tmux.conf" >"$T/bin/tmux"
chmod +x "$T/bin/tmux"
hash -r # forget the real tmux bash already looked up
[[ $(command -v tmux) == "$T/bin/tmux" ]] || { echo "refusing: plain tmux would reach a real server"; exit 1; }
rm -rf "$REVIVE_DIR"
export HOME=$FAKEHOME TMUX_REVIVE_BIN=$ROOT/bin/tmux-revive
tmux new-session -d -s agent -x 120 -y 40 -c "$T/proj"
sleep 1
check "no keys bound by default" "! tmux list-keys -T prefix | grep -q tmux-revive"
tmux send-keys -t agent "$T/bin/claude --model opus" Enter
sleep 1
cpid=$(pgrep -f "$T/bin/claude" | head -1)
start=$(awk '{print $22}' /proc/"$cpid"/stat 2>/dev/null)
rm -f "$FAKEHOME"/.claude/sessions/*.json
printf '{"pid":%s,"sessionId":"99999999-2222-3333-4444-555555555555","cwd":"%s","procStart":"%s"}' \
	"$cpid" "$T/proj" "$start" >"$FAKEHOME/.claude/sessions/$cpid.json"
script -qfc "tmux attach -t agent" /dev/null >/dev/null 2>&1 &
spid=$!
sleep 1
kill -HUP "$spid" 2>/dev/null # the terminal window closes
wait "$spid" 2>/dev/null
snapstate=$REVIVE_DIR/last/state.json
for _ in $(seq 50); do [[ -f $snapstate ]] && break; sleep 0.1; done
check "closing the terminal saved a snapshot" "jq -e '.reason == \"detach\"' $snapstate >/dev/null"
check "that snapshot holds the claude session" "jq -e '.. | objects | select(.kind? == \"claude\") | .cmd | test(\"--resume 99999999\")' $snapstate >/dev/null"

gone "$T/sock2"
pkill -f "$T/bin/claude"
sleep 0.5
# A new terminal: an interactive shell with the installer's rc block, typing `tmux attach`.
script -qfc "bash --norc --noprofile -c '. $ROOT/scripts/shell.sh; tmux attach'" /dev/null >/dev/null 2>&1 &
spid=$!
sleep 3
out=$(tmux list-sessions -F '#{session_name}:#{session_attached}' 2>&1)
check "tmux attach after reboot is attached to the restored session ($out)" "[[ '$out' == 'agent:1' ]]"
check "claude resumed its exact conversation" "grep -q '^$T/proj --resume 99999999-2222-3333-4444-555555555555' $T/claude-launches"

# What you close stays closed: closing panes, windows and finally the last
# session (exiting tmux without detaching) must not come back next start.
echo "close things on purpose, exit tmux, start again"
snap_has() { jq -e "$1" "$REVIVE_DIR/last/state.json" >/dev/null 2>&1; }
wait_snap() { for _ in $(seq 100); do snap_has "$1" && return 0; sleep 0.1; done; return 1; }
tmux new-window -d -t agent -n extra -c "$T/proj"
tmux split-window -d -t agent:extra -c /tmp
bash "$ROOT/scripts/save.sh" manual --quiet
check "extra window saved" "snap_has '[.sessions[].windows[] | select(.name == \"extra\")] | length == 1'"
tmux send-keys -t agent:extra.1 'exit' Enter
check "typing exit in a pane saves without it" "wait_snap '.reason == \"close\" and ([.sessions[].windows[] | select(.name == \"extra\") | .panes[]] | length == 1)'"
tmux kill-window -t agent:extra
check "killing a window saves without it" "wait_snap '[.sessions[].windows[] | select(.name == \"extra\")] | length == 0'"
launches=$(wc -l <"$T/claude-launches")
tmux new-session -d -s last -c "$T/proj"
tmux kill-session -t agent
check "killing a session saves without it" "wait_snap '[.sessions[].name] == [\"last\"]'"
sleep 0.5
sp=$(tmux display-message -p '#{pid}')
tmux send-keys -t last 'exit' Enter
check "typing exit in the last pane leaves an empty snapshot" "wait_snap '.sessions == [] and .reason == \"close\"'"
# Its process gone, not just its sessions: has-session fails on a server left empty too.
for _ in $(seq 50); do kill -0 "$sp" 2>/dev/null || break; sleep 0.1; done
check "tmux exited" "[[ -n '$sp' ]] && ! kill -0 '$sp' 2>/dev/null"
check "the snapshot before it is still listed" "[[ \$(find $REVIVE_DIR/snapshots -mindepth 1 -maxdepth 1 | wc -l) -ge 2 ]]"
kill "$spid" 2>/dev/null
pkill -f "$T/bin/claude"
tmux new-session -d -s 0
sleep 2
check "a fresh tmux restores nothing" "[[ \$(tmux list-sessions -F '#{session_name}' | tr '\n' ' ') == '0 ' ]]"
check "claude was not relaunched" "[[ \$(wc -l <$T/claude-launches) -eq $launches ]]"

# A close save still waiting its turn when its server has gone and another has started on the
# same socket leaves the new one alone: it neither records it nor ends it as empty (a new tmux
# has no session yet while its config loads).
echo "a close save outlived by its server"
before=$(cat "$REVIVE_DIR/last/state.json")
exec {lk}>"$REVIVE_DIR/.save.lock"
flock "$lk"
bash "$ROOT/scripts/save.sh" close --quiet {lk}>&- &
qs=$!
waited=0
for _ in $(seq 50); do flock -n "$REVIVE_DIR/.close.lock" true || { waited=1; break; }; sleep 0.1; done
gone "$T/sock2"
printf 'set -g exit-empty off\n' >"$T/keep.conf"
"$REAL_TMUX" -S "$T/sock2" -f "$T/keep.conf" start-server
np=$("$REAL_TMUX" -S "$T/sock2" -f /dev/null display-message -p '#{pid}')
flock -u "$lk"
exec {lk}>&-
wait "$qs"
check "a close save whose server is gone leaves the new one on its socket running" "((waited)) && [[ -n '$np' && \$(\"$REAL_TMUX\" -S $T/sock2 -f /dev/null display-message -p '#{pid}' 2>/dev/null) == '$np' ]]"
check "and doesn't record it" "[[ \$(cat $REVIVE_DIR/last/state.json) == \"\$before\" ]]"
gone "$T/sock2"
pkill -f "$T/bin/claude"

# A bare `tmux` hands off to `tmux-revive open`: one session attaches, several
# get a pick list (or, with no terminal to ask in, the most recent one).
echo "tmux opens a session, or a pick list"
calls=$T/tmux-calls
printf '#!/bin/sh\necho "$*" >>%q\nexec %q -S %q -f %q "$@"\n' "$calls" "$real_tmux" "$T/sock2" "$T/tmux.conf" >"$T/bin/tmux"
rm -rf "$REVIVE_DIR"
nsess() { tmux list-sessions 2>/dev/null | wc -l; }
tmux new-session -d -s solo -c "$T/proj"
sleep 1
script -qfc "bash --norc --noprofile -c '. $ROOT/scripts/shell.sh; tmux'" /dev/null >/dev/null 2>&1 &
spid=$!
for _ in $(seq 30); do [[ $(tmux list-clients -F x 2>/dev/null) ]] && break; sleep 0.1; done
out=$(tmux list-sessions -F '#{session_name}:#{session_attached}' 2>&1 | tr '\n' ' ')
check "bare tmux with one session attaches it, makes none ($out)" "[[ '$out' == 'solo:1 ' ]]"
kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null
tmux new-session -d -s older -c "$T/proj"
sleep 1.1
tmux new-session -d -s newer -c "$T/proj"
: >"$calls"
bash --norc --noprofile -c ". $ROOT/scripts/shell.sh; tmux" </dev/null >/dev/null 2>&1
id=$(tmux list-sessions -F '#{session_name} #{session_id}' | awk '$1 == "newer" { print $2 }')
check "no terminal, several sessions: attaches the most recent (by id), makes none" "[[ -n '$id' ]] && grep -qxF 'attach-session -t $id' $calls && [[ \$(nsess) -eq 3 ]]"
check "other tmux commands pass straight through" "bash --norc --noprofile -c '. $ROOT/scripts/shell.sh; tmux ls' | grep -q '^newer:'"

# A shell keeps the function it sourced; the app behind it is what updates.
mkdir -p "$T/app"
printf '#!/bin/sh\necho v1 "$@" >%q\n' "$T/handoff" >"$T/app/tr" && chmod +x "$T/app/tr"
TMUX_REVIVE_BIN=$T/app/tr bash --norc --noprofile -c ". $ROOT/scripts/shell.sh
	printf '#!/bin/sh\necho v2 \"\$@\" >%s\n' $T/handoff >$T/app/tr.new && chmod +x $T/app/tr.new && mv $T/app/tr.new $T/app/tr
	tmux attach -t x"
check "a shell from before an update runs the new app" "[[ \$(cat $T/handoff) == 'v2 open attach -t x' ]]"

# The pick list, driven through a pane of a second private server.
mkdir -p "$T/abin"
cp "$(command -v bash)" "$T/abin/crush"
printf '#!%s\nwhile :; do sleep 1; done\n' "$T/abin/crush" >"$T/bin/crush"
chmod +x "$T/bin/crush"
o() { "$real_tmux" -S "$T/sock3" -f /dev/null "$@"; }
PICK="env -u TMUX bash --norc --noprofile -c '. $ROOT/scripts/shell.sh; tmux; echo picker-exit-\$?; exec sleep 600'"
o new-session -d -s outer -x 150 -y 40 "sleep 600"
screen() { o capture-pane -p -t outer; }
wait_screen() { for _ in $(seq 50); do screen | grep -q -- "$1" && return 0; sleep 0.1; done; return 1; }
picker() { o respawn-pane -k -t outer "$PICK"; wait_screen 'enter attach'; }
row() { screen | sed -n "s/^.[ *]\{0,1\} *\([0-9]\)  $1 .*/\1/p" | head -1; }
keys() { o send-keys -t outer "$@"; sleep 0.4; }
# A confirmation drops keys sent with the one that asked for it (a paste can't answer
# it), so its answer goes in a keys call of its own, once it is up: ask KEYS... sends the
# keys that ask and waits for the question, answer KEYS... answers it and waits for the
# list to come back (what it closed is closed by then). A fixed wait missed both on a busy
# machine, dropping the answer.
on_screen() { [[ $(screen) == *"$1"* ]]; }
asked() { on_screen '[y/N]' || on_screen 'type yes to close:'; }
ask() { keys "$@"; for _ in $(seq 50); do asked && return 0; sleep 0.1; done; return 1; }
answer() { keys "$@"; for _ in $(seq 50); do asked || return 0; sleep 0.1; done; return 1; }
has() { # has NAME: a session by that exact name (=NAME would split at : and .)
	local n
	while IFS= read -r n; do [[ $n == "$1" ]] && return 0; done < <(tmux list-sessions -F '#{session_name}' 2>/dev/null)
	return 1
}
client_on() { for _ in $(seq 30); do [[ $(tmux list-clients -F '#{session_name}' 2>/dev/null) == "$1" ]] && return 0; sleep 0.1; done; return 1; }

picker
check "pick list shows sessions, windows and keys" "screen | grep -q 'solo .* 1 window ' && screen | grep -q 'x close'"
keys Escape
check "esc leaves without attaching" "wait_screen picker-exit-0 && [[ -z \$(tmux list-clients 2>/dev/null) ]]"

picker
ask "$(row older)" x
answer n
check "x, then n: nothing closed" "tmux has-session -t =older && screen | grep -q 'nothing closed'"
ask x
answer y
check "x, then y: that session is closed" "! tmux has-session -t =older 2>/dev/null"
check "closed is recorded, so it stays closed" "wait_snap '([.sessions[].name] | index(\"older\") | not) and ([.sessions[].name] | index(\"newer\"))'"
keys q

tmux new-session -d -s m1 -c "$T/proj"
tmux new-session -d -s m2 -c "$T/proj"
picker
keys "$(row m1)" Space
keys "$(row m2)" Space
check "space marks rows" "[[ \$(screen | grep -c '^\*') -eq 2 ]]"
ask x
check "one confirmation lists every marked session" "screen | grep -Eq 'close (m1, m2|m2, m1)\?'"
answer y
check "both marked sessions closed, the rest kept" "! tmux has-session -t =m1 2>/dev/null && ! tmux has-session -t =m2 2>/dev/null && tmux has-session -t =solo"

tmux new-session -d -s ag -c "$T/proj" "$T/bin/crush"
sleep 0.5
picker
check "a row names the agent running in it" "screen | grep -q ' ag .*crush'"
ask "$(row ag)" x
check "closing an agent session names the agent and asks for yes" "screen | grep -q 'ends crush in ag. type yes'"
answer y Enter
check "y is not enough for an agent session" "tmux has-session -t =ag && screen | grep -q 'nothing closed'"
ask x
answer yes Enter
check "yes closes it" "! tmux has-session -t =ag 2>/dev/null"
keys "$(row solo)" Enter
check "enter attaches the chosen session" "client_on solo"

picker
keys n
check "n makes a new session and attaches it" "client_on \$(tmux list-sessions -F '#{session_created} #{session_name}' | sort -n | tail -1 | cut -d' ' -f2) && [[ \$(nsess) -eq 3 ]]"

tmux new-session -d -s keep -c "$T/proj"
picker
ask "$(row keep)" a
check "a asks before closing every other session" "screen | grep -q 'close .*solo.*\[y/N\]'"
answer y
check "a keeps only the chosen one and attaches it" "client_on keep && [[ \$(tmux list-sessions -F '#{session_name}') == keep ]]"
check "the others are recorded closed" "wait_snap '[.sessions[].name] == [\"keep\"]'"
tmux new-session -d -s last -c "$T/proj"
picker
ask "$(row last)" x
answer y
check "one left: still waits for enter, attaches nothing" "! tmux has-session -t =last 2>/dev/null && screen | grep -q 'enter attach' && [[ -z \$(tmux list-clients 2>/dev/null) ]]"
ask x
answer y
check "none left: says so" "screen | grep -q 'no sessions left'"
keys Enter
check "none left: enter starts a fresh one" "for _ in \$(seq 30); do [[ \$(tmux list-clients 2>/dev/null) ]] && break; sleep 0.1; done; [[ \$(nsess) -eq 1 ]] && ! tmux has-session -t =keep 2>/dev/null"

# Names that aren't what they look like. tmux splits even an =exact target at : and .
# so the list acts by session id ($N), never by name.
tmux new-session -d -s victim -c "$T/proj"
tmux new-session -d -s victim:0 -c "$T/proj"
tmux new-session -d -s a:b.c -c "$T/proj"
picker
ask "$(row victim:0)" x
answer y
check "closing a decoy victim:0 closes the decoy, not victim" "! has victim:0 && has victim"
ask "$(row 'a:b\.c')" x
answer y
check "a session named a:b.c can be closed" "! has a:b.c && has victim"
keys q
n0=$(nsess)
o respawn-pane -k -t outer "$PICK"
o send-keys -t outer a y # typed right after `tmux`, before the list is up
wait_screen 'enter attach'
sleep 0.5
check "keys typed before the list draws answer nothing" "[[ \$(nsess) -eq $n0 ]] && has victim && ! on_screen '[y/N]' && [[ -z \$(tmux list-clients 2>/dev/null) ]]"
keys q
tmux new-session -d -s ren -c "$T/proj"
picker
r=$(row ren)
tmux rename-session -t =ren ren2 # after the list was drawn
ask "$r" x
answer y
check "a session renamed while the list was open isn't closed by its old row" "has ren2 && on_screen 'changed while the list was open' && on_screen ' ren2 '"
keys q
bidi=$'bidi\u202Eevil-and-then-a-long-tail'
tmux new-session -d -s "$bidi" -c "$T/proj"
picker
check "a name is shown without its bidi override" "on_screen ' bidievil-and-then-a-  ' && [[ \$(screen) != *$'\u202E'* ]]"
ask "$(row bidievil-and-then-a-)" x
check "the confirmation shows the whole name, cleaned" "on_screen 'close bidievil-and-then-a-long-tail?'"
answer n
check "n there: still there" "has \"\$bidi\""
keys q
# After a reboot a restore can take longer than 15 s (a dozen agents: most of a minute). The
# first `tmux` waits while it works, says so, and lands in what it restored, never in the
# empty session tmux starts with, which the restore closes when done ("can't find session: $0").
# slow PATTERN: the restore's jq call holding PATTERN takes 25 s (on a PATH only wake's server has).
echo "a restore slower than 15 s"
mkdir -p "$T/slow"
slow() { printf '#!/bin/sh\ncase "$*" in *%s*) sleep 25 ;; esac\nexec %q "$@"\n' "$1" "$(command -v jq)" >"$T/slow/jq" && chmod +x "$T/slow/jq"; }
PICKSLOW="env -u TMUX PATH=$(printf %q "$T/slow:$PATH") bash --norc --noprofile -c '. $ROOT/scripts/shell.sh; tmux 2>>$T/wake.err; echo picker-exit-\$?; exec sleep 600'"
up_to() { for _ in $(seq $(($1 * 10))); do eval "$2" && return 0; sleep 0.1; done; return 1; }
sid_of() { tmux list-sessions -F '#{session_id} #{session_name}' 2>/dev/null | awk -v n="$1" '$2 == n { print $1 }'; }
only() { # only NAME...: close every other session, then save
	local s n
	while read -r s n; do [[ " $* " == *" $n "* ]] || tmux kill-session -t "$s"; done < <(tmux list-sessions -F '#{session_id} #{session_name}')
	bash "$ROOT/scripts/save.sh" manual --quiet
}
done_restoring() { [[ $("$REAL_TMUX" -S "$T/sock2" -f /dev/null show-options -gqv @revive-done 2>/dev/null) == 1 ]]; }
said_so() { grep -qF 'tmux-revive: bringing your sessions back, one moment...' "$T/wake.err"; }
# A large case: one session of 18 windows and 18 panes, one with a 285 KB scrollback.
# At 15 s the old wake showed a pick list of the restored session and tmux's own, which the
# restore renames and closes at its end; made in the same second, tmux's own sorted first, and
# Enter after the restore had finished printed "can't find session: $0".
tmux new-session -d -s main -x 200 -y 50 -c "$T/proj"
for _ in $(seq 17); do tmux new-window -d -t main: -c "$T/proj"; done
awk 'BEGIN { for (i = 1; i <= 2100; i++) printf "%05d %0154d\n", i, 0 }' >"$T/big.txt"
tmux send-keys -t main:1 "cat $T/big.txt" Enter
up_to 20 "tmux capture-pane -p -t main:1 | grep -q '^02100 '"
only main
wait_snap '[.sessions[].name] == ["main"]'
echo "    saved: $(jq -c '[(.sessions | length), ([.sessions[].windows[]] | length), ([.sessions[].windows[].panes[]] | length)]' "$REVIVE_DIR/last/state.json") sessions/windows/panes, $(cat "$REVIVE_DIR"/last/scroll-*.txt 2>/dev/null | wc -c) bytes of scrollback"
check "saved his shape: 1 session, 18 windows, 18 panes, 285 KB+ of scrollback" "wait_snap '[.sessions[].name] == [\"main\"] and ([.sessions[].windows[]] | length) == 18 and ([.sessions[].windows[].panes[]] | length) == 18' && [[ \$(cat $REVIVE_DIR/last/scroll-*.txt | wc -c) -ge 285000 ]]"
gone "$T/sock2"
: >"$calls"; : >"$T/wake.err"
slow "'.[0].name'" # after it restored the session, before it closes tmux's own
sleep "$(awk -v n="$(date +%N)" 'BEGIN { printf "%.3f", 1.02 - n / 1e9 }')" # just after a second starts
o respawn-pane -k -t outer "$PICKSLOW"
up_to 30 '[[ -n $(sid_of main) ]]'
made=$("$REAL_TMUX" -S "$T/sock2" -f /dev/null list-sessions -F '#{session_created}' 2>/dev/null)
check "tmux's own session and the restored one were made in the same second ($(echo $made))" "[[ \$(wc -l <<<\"\$made\") == 2 && \$(sort -u <<<\"\$made\" | wc -l) == 1 ]]"
up_to 60 done_restoring
sleep 1
on_screen 'enter attach' && keys Enter # what he did, on the row it chose for him
up_to 5 '[[ $(tmux list-clients -F x 2>/dev/null) ]] || on_screen picker-exit'
sed 's/^/    wake printed: /' "$T/wake.err"
check "his case: the first tmux lands in the restored session, no \"can't find session\"" "client_on main && ! grep -q \"can't find session\" $T/wake.err"
check "while it waits it says so" "said_so"
# Two restored sessions: the pick list after it lists them, never tmux's own.
tmux new-session -d -s side -c "$T/proj"
only main side
check "saved: two sessions" "wait_snap '[.sessions[].name] | sort == [\"main\", \"side\"]'"
gone "$T/sock2"
: >"$calls"; : >"$T/wake.err"
o respawn-pane -k -t outer "$PICKSLOW"
up_to 60 "on_screen 'enter attach'"
check "a slow restore's pick list lists what it restored, not tmux's own session" "on_screen ' main ' && on_screen ' side ' && ! on_screen _revive_placeholder && done_restoring && said_so"
r=$(row side)
tmux kill-session -t =side # after the list was drawn
keys "$r" Enter
check "enter on a session closed since: attaches the one left, no \"can't find session\"" "client_on main && ! grep -q \"can't find session\" $T/wake.err"
# One a restore cut short left behind is not listed either.
tmux new-session -d -s _revive_placeholder_0 -c "$T/proj"
tmux new-session -d -s third -c "$T/proj"
picker
check "a leftover empty session of a restore is never listed" "on_screen ' third ' && ! on_screen _revive_placeholder"
keys q
# Inside tmux (su keeps TMUX: root's tmux with a user, a user's with root) it only shows what's saved.
: >"$calls"
out=$(TMUX=$T/sock2,0,0 "$ROOT/bin/tmux-revive" 2>&1)
check "inside tmux, tmux shows what's saved and attaches nothing" "[[ \$out == snapshot* ]] && ! grep -q '^attach-session' $calls"
gone "$T/sock3"
gone "$T/sock2"

# A restored program that ends, or is Ctrl-C'd, leaves its window at a shell. Under zsh the
# shell after it used to start without the terminal, fail its first read, and close the
# window when zsh was also the default-shell tmux starts the pane with, as it is for most
# zsh users. zsh -f, so no rc file runs; skipped where there is no zsh.
if command -v zsh >/dev/null; then
	echo "a restored program ends"
	z() { command tmux -S "$T/sock5" -f /dev/null "$@"; }
	printf '#!/bin/sh\nexec zsh -f "$@"\n' >"$T/sh/zsh"
	chmod +x "$T/sh/zsh"
	z new-session -d -s keep "sleep 60"
	z set-option -g remain-on-exit on
	z set-option -g default-shell "$T/sh/zsh"
	echo 'sleep 1' >"$T/pi-ends"
	echo 'sleep 600' >"$T/pi-int"
	z new-window -t keep: -n ends "REVIVE_SHELL=$T/sh/zsh $ROOT/scripts/pane-init.sh '' $T/pi-ends"
	z new-window -t keep: -n int "REVIVE_SHELL=$T/sh/zsh $ROOT/scripts/pane-init.sh '' $T/pi-int"
	sleep 2
	z send-keys -t keep:int C-c
	sleep 2
	for w in ends int; do z send-keys -t "keep:$w" "echo still-here-$w" Enter; done
	sleep 1
	alive() { [[ $(z display -p -t "keep:$1" '#{pane_dead}') == 0 ]] && z capture-pane -p -t "keep:$1" | grep -q "^still-here-$1"; }
	check "a program that exits leaves a working shell in its window" "alive ends"
	check "so does one stopped with Ctrl-C" "alive int"
	# Saved again, restored ones come back again: with no job control (zsh keeps +m, bash -i
	# doesn't) pane-init.sh is the foreground job, and the program is the one it runs. Seen as
	# a bare shell, a restored panel came back after one restart and never after the next.
	echo "less /etc/hostname" >"$T/pi-less"
	echo "$ROOT/bin/tmux-revive panel" >"$T/pi-panel"
	z new-window -t keep: -n rl "REVIVE_SHELL=$T/sh/zsh $ROOT/scripts/pane-init.sh '' $T/pi-less"
	z new-window -t keep: -n rp "REVIVE_SHELL=$T/sh/zsh $ROOT/scripts/pane-init.sh '' $T/pi-panel"
	echo "krull-opencode --session ses_zkrull --auto" >"$T/pi-krull"
	z new-window -t keep: -n rk "REVIVE_SHELL=$T/sh/zsh $ROOT/scripts/pane-init.sh '' $T/pi-krull"
	echo "krull-claude --resume $(krid f) --model opus" >"$T/pi-krullc"
	z new-window -t keep: -n rc "REVIVE_SHELL=$T/sh/zsh $ROOT/scripts/pane-init.sh '' $T/pi-krullc"
	sleep 2
	mkdir -p "$T/resave"
	HOME=$FAKEHOME REVIVE_SOCKET=$T/sock5 REVIVE_DIR=$T/resave bash "$ROOT/scripts/save.sh" manual --quiet
	check "a restored pager and panel are saved again as programs" "jq -e --arg c \"$ROOT/bin/tmux-revive panel\" '[.. | objects | select(.kind? == \"program\") | .cmd] | (index(\$c) != null) and index(\"less /etc/hostname\") != null' $T/resave/last/state.json >/dev/null"
	check "and a restored krull-opencode as itself" "[[ \$(jq -r '.. | objects | select(.kind? == \"opencode\") | .cmd' $T/resave/last/state.json) == 'krull-opencode --session ses_zkrull --auto' ]]"
	check "and a restored krull-claude as itself" "[[ \$(jq -r '.. | objects | select(.kind? == \"claude\") | .cmd' $T/resave/last/state.json) == 'krull-claude --resume $(krid f) --model opus' ]]"
	z send-keys -t keep:ends 'exit' Enter
	sleep 1
	check "and exit there still closes it" "[[ \$(z display -p -t keep:ends '#{pane_dead}') == 1 ]]"
	gone "$T/sock5"
fi

# The installer loads tmux-revive into a running server, and says so loudly
# when that fails. All in a sandbox home with tmux on a private socket.
echo "installer"
inst() { # inst TMUX-WRAPPER [OPTION]: run install.sh in the sandbox, stdout+stderr to $T/inst.out
	mkdir -p "$T/ih" "$T/ib"
	cp "$1" "$T/ib/tmux"
	env -u REVIVE_DIR -u ZDOTDIR -u XDG_CONFIG_HOME -u CLAUDE_CONFIG_DIR HOME="$T/ih" XDG_DATA_HOME="$T/ih/.local/share" \
		TMUX_TMPDIR="$T/ih" CODEX_HOME="$T/ih/.codex" REVIVE_SOURCE="$ROOT" PATH="$T/ib:$PATH" REVIVE_TEST_ROOT_PREFIX="$T/usrlocal/lib/tmux-revive" \
		sh "$ROOT/install.sh" "${@:2}" >"$T/inst.out" 2>&1
}
mkdir -p "$T/ih" && : >"$T/ih/.bashrc"
printf '#!/bin/sh\nexec %q -S %q -f /dev/null "$@"\n' "$real_tmux" "$T/sock4" >"$T/tmux-ok"
cat >"$T/tmux-bad" <<'EOF'
#!/bin/sh
case $1 in
-V) echo 'tmux 3.4' ;;
run-shell) printf 'boom: revive.tmux is broken\033]52;c;cHduZWQ=\a\302\2332J\033[2J\n' >&2; exit 1 ;;
show-option) exit 0 ;;
esac
exit 0
EOF
# revive.tmux stopped partway: its first option set, the rest (and its last step) never ran.
cat >"$T/tmux-half" <<EOF
#!/bin/sh
[ "\$1" = run-shell ] && exec $(printf %q "$T/tmux-ok") set-option -g @revive-bash /bin/bash
exec $(printf %q "$T/tmux-ok") "\$@"
EOF
chmod +x "$T/tmux-ok" "$T/tmux-bad" "$T/tmux-half"
# Started with the sandbox PATH: revive.tmux's own `tmux` calls must reach this server.
mkdir -p "$T/ib" && cp "$T/tmux-ok" "$T/ib/tmux"
# Never your sudo, though the installer should never ask it for anything. One that refuses,
# and one that runs what it's given after -n (as root would, here as you), logging it.
mkdir -p "$T/sudoyes"
printf '#!/bin/sh\necho "sudo: a password is required" >&2\nexit 1\n' >"$T/sudono"
printf '#!/bin/sh\n[ "$1" = -n ] || exit 1\nshift\necho "$*" >>%q\nexec "$@"\n' "$T/sudo.log" >"$T/sudoyes/sudo"
chmod +x "$T/sudono" "$T/sudoyes/sudo"
cp "$T/sudono" "$T/ib/sudo"
PATH="$T/ib:$PATH" "$T/tmux-ok" new-session -d -s i
inst "$T/tmux-ok"; rc=$?
check "installer loads into the running server" "((rc == 0)) && grep -q 'running tmux server is protected' $T/inst.out && [[ -n \$($T/tmux-ok show -gqv @revive-loaded) ]]"
check "first install: tells open shells to restart" "grep -q 'exec \\\$SHELL -l' $T/inst.out"
# His case: ~/.tmux.conf a symlink into his dotfiles, and Omarchy's Refresh tmux wrote its own
# default over it without tmux-revive's block, so every tmux after started bare, restoring nothing.
IC=$T/ih/.tmux.conf IAPP=$T/ih/.local/share/tmux-revive/app
mkdir -p "$T/ih/dots" && mv "$IC" "$T/ih/dots/tmux.conf" && ln -s "$T/ih/dots/tmux.conf" "$IC"
omarchy() { printf 'set -g prefix C-Space\nset -g mouse on\n' >"$IC"; }
omarchy
out=$(env HOME="$T/ih" PATH="$T/ib:$PATH" bash "$IAPP/bin/tmux-revive" start 2>&1)
check "tmux after a rewrite puts the block back first, through the symlink, and says so" "[[ -L $IC ]] && grep -qF 'set -g mouse on' $IC && grep -qxF '# >>> tmux-revive >>>' $IC && grep -qF \"'$IAPP/revive.tmux'\" $IC && [[ '$out' == *'put its line back in $IC'* ]]"
cp "$IC" "$T/conf.healed"
env HOME="$T/ih" PATH="$T/ib:$PATH" bash "$IAPP/bin/tmux-revive" start >/dev/null 2>&1
check "and a second start leaves it as it is" "cmp -s $IC $T/conf.healed"
omarchy
for _ in $(seq 80); do grep -qF revive.tmux "$IC" && break; sleep 0.1; done
check "the running server's daemon puts it back too, without a tmux started" "grep -qF 'set -g mouse on' $IC && [[ \$(grep -cxF '# >>> tmux-revive >>>' $IC) == 1 ]]"
inst "$T/tmux-bad"; rc=$?
check "a failed load is warned about, with tmux's error and the fix" "((rc == 0)) && grep -q 'did NOT load' $T/inst.out && grep -q 'boom: revive.tmux is broken' $T/inst.out && grep -q 'tmux source-file' $T/inst.out && ! grep -q 'is protected' $T/inst.out"
check "an update: no restart hint, the hand-off picks it up" "! grep -q 'exec \\\$SHELL -l' $T/inst.out"
no_esc() { local f; f=$(<"$T/inst.out"); [[ $f != *$'\e]52'* && $f != *$'\e[2J'* && $f != *$'\xc2\x9b'* ]]; }
check "tmux's error is printed without its escape sequences" "no_esc && grep -q 'boom: revive.tmux is broken' $T/inst.out"
loaded=$("$T/tmux-ok" show -gqv @revive-loaded)
inst "$T/tmux-half"; rc=$?
check "a revive.tmux that stops partway is reported as not loaded" "((rc == 0)) && grep -q 'did NOT load' $T/inst.out && ! grep -q 'is protected' $T/inst.out"
check "and the server's load mark is put back" "[[ -n '$loaded' && \$($T/tmux-ok show -gqv @revive-loaded) == '$loaded' ]]"
# An rc file with our BEGIN but no END is left alone, so nothing hands open shells off.
mv "$T/ih/.local/share/tmux-revive/app" "$T/app-was"
printf '%s\n' '# >>> tmux-revive >>>' >"$T/ih/.bashrc"
inst "$T/tmux-ok"
check "no restart hint when no rc file got the hand-off" "grep -q 'left it alone' $T/inst.out && ! grep -q 'exec \\\$SHELL -l' $T/inst.out"

# Claude Code's hooks (SessionStart; Stop, PostToolUse and SessionStart after a compaction for
# context left): registered in settings.json next to what's there, once.
CS=$T/ih/.claude/settings.json HOOK=$T/ih/.local/share/tmux-revive/app/scripts/claude-hook.sh
mkdir -p "$T/ih/.claude"
rm -f "$CS" "$CS".bak-revive-*
cat >"$CS" <<'EOF'
{"theme":"dark","permissions":{"allow":["Bash(ls:*)"]},
 "hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"pre.sh"}]}],
  "Stop":[{"hooks":[{"type":"command","command":"stop.sh"}]}],
  "SessionStart":[{"hooks":[{"type":"command","command":"mine.sh"},{"type":"command","command":"'/old/tmux-revive/app/scripts/claude-hook.sh'"}]}]}}
EOF
cp "$CS" "$T/cs.seed"
inst "$T/tmux-ok"
ours() { jq --arg t tmux-revive/app/scripts/claude-hook.sh '[.hooks[]?[]?.hooks[]? | select(.command | contains($t))] | length' "$CS"; }
mine() { jq -e '.theme == "dark" and .hooks.PreToolUse[0].hooks[0].command == "pre.sh" and .hooks.Stop[0].hooks == [{type: "command", command: "stop.sh"}] and .hooks.SessionStart[0].hooks == [{type: "command", command: "mine.sh"}]' "$CS" >/dev/null; }
check "install adds the SessionStart hook to settings.json" "grep -q 'told about agent-say' $T/inst.out && jq -e --arg c \"'\$HOOK'\" '.hooks.SessionStart[-2] == {hooks: [{type: \"command\", command: \$c, timeout: 10}]}' $CS >/dev/null"
check "and the context hooks, async, on Stop and PostToolUse" "jq -e --arg c \"'\$HOOK' ctx\" '[.hooks.Stop[-1].hooks, .hooks.PostToolUse[-1].hooks] == [[{type: \"command\", command: \$c, async: true, timeout: 10}], [{type: \"command\", command: \$c, async: true, timeout: 10}]]' $CS >/dev/null"
check "and after a compaction, async, on SessionStart with the matcher compact" "jq -e --arg c \"'\$HOOK' ctx\" '.hooks.SessionStart[-1] == {matcher: \"compact\", hooks: [{type: \"command\", command: \$c, async: true, timeout: 10}]}' $CS >/dev/null"
check "what was there is kept, and an older install's hook goes" "[[ \$(ours) == 4 ]] && mine && jq -e '.permissions.allow | index(\"Bash(ls:*)\")' $CS >/dev/null"
check "settings.json was backed up before the edit" "cmp -s $T/cs.seed \"\$(ls $CS.bak-revive-* | head -n 1)\""
cp "$CS" "$T/cs.once"
inst "$T/tmux-ok"
check "a second install doesn't add it again" "cmp -s $T/cs.once $CS && ! grep -q 'told about agent-say' $T/inst.out"
# An install from before the compaction hook had only the plain one on SessionStart. The update
# adds the compaction one and keeps the plain one, with nothing doubled.
jq '.hooks.SessionStart |= map(select(.matcher != "compact"))' "$T/cs.once" >"$CS"
inst "$T/tmux-ok"
check "an older install's update adds the compaction hook and keeps the plain one, once each" "[[ \$(ours) == 4 ]] && mine && jq -e --arg c \"'\$HOOK'\" '([.hooks.SessionStart[] | select(.matcher == null) | .hooks[] | select(.command == \$c)] | length == 1) and ([.hooks.SessionStart[] | select(.matcher == \"compact\")] | length == 1)' $CS >/dev/null"
cp "$T/cs.once" "$CS"
# In a tmux pane the hook tells Claude about agent-say, with the pane's name. $T/ib first:
# the `tmux` in $T/bin talks to another test server.
"$T/tmux-ok" new-window -d -t i -n hk "sleep 0.5; PATH=$(printf %q "$T/ib"):\$PATH bash $(printf %q "$HOOK") >$(printf %q "$T/hook.json"); touch $(printf %q "$T/hook.done"); sleep 5"
"$T/tmux-ok" set-option -p -t i:hk @agent hooked
for _ in $(seq 50); do [[ -f $T/hook.done ]] && break; sleep 0.1; done
check "in a tmux pane the hook prints SessionStart JSON with the guidance" "jq -e '.hookSpecificOutput.hookEventName == \"SessionStart\" and (.hookSpecificOutput.additionalContext | contains(\"named \\\"hooked\\\"\") and contains(\"agent-say list\") and contains(\"SendMessage\") and contains(\"introduction\"))' $T/hook.json >/dev/null"
# Outside tmux: no $TMUX, and no tmux server above it (a ps that sees none).
mkdir -p "$T/nops" && printf '#!/bin/sh\nexit 0\n' >"$T/nops/ps" && chmod +x "$T/nops/ps"
hook_out=$(env -u TMUX -u TMUX_PANE PATH="$T/nops:$PATH" bash "$HOOK" </dev/null); rc=$?
check "outside tmux the hook prints nothing" "((rc == 0)) && [[ -z \$hook_out ]]"
printf '{"hooks": ' >"$CS" && cp "$CS" "$T/cs.bad"
inst "$T/tmux-ok"
check "a settings.json that isn't valid JSON is left alone, with a warning" "cmp -s $T/cs.bad $CS && grep -q \"isn't valid JSON\" $T/inst.out"
cp "$T/cs.once" "$CS"
inst "$T/tmux-ok" --uninstall
check "uninstall removes only our hook" "grep -q 'removed the agent-say hook' $T/inst.out && [[ \$(ours) == 0 ]] && mine && jq -e '(.hooks.SessionStart | length == 1) and (.hooks.Stop | length == 1) and (.hooks | has(\"PostToolUse\") | not)' $CS >/dev/null && jq -e '.permissions.allow == [\"Bash(ls:*)\"]' $CS >/dev/null"
printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s"}]}]}}\n' "'$HOOK'" >"$CS"
inst "$T/tmux-ok" --uninstall
check "a settings.json that held only our hook is left with no hooks key" "jq -e '. == {}' $CS >/dev/null"

# 1.2.4, installed by a user who could sudo without a password, kept a copy of tmux-revive for
# root in /usr/local/lib/tmux-revive. That's gone: no install asks sudo for anything, and root's
# own install removes the copy. REVIVE_TEST_ROOT=1 stands in for being root,
# REVIVE_TEST_ROOT_PREFIX for the copy's folder.
OLDCOPY=$T/usrlocal/lib/tmux-revive
mkdir -p "$OLDCOPY/app/scripts"
cp "$T/sudoyes/sudo" "$T/ib/sudo"
: >"$T/sudo.log"
inst "$T/tmux-ok"; rc=$?
check "a user's install never asks sudo, and leaves the old copy to root" "((rc == 0)) && [[ ! -s $T/sudo.log && -d $OLDCOPY ]] && ! grep -qi 'root' $T/inst.out"
inst "$T/tmux-ok" --uninstall; rc=$?
check "and so does its uninstall" "((rc == 0)) && [[ ! -s $T/sudo.log && -d $OLDCOPY ]]"
REVIVE_TEST_ROOT=1 inst "$T/tmux-ok"; rc=$?
check "root's own install removes the old copy" "((rc == 0)) && [[ ! -e $OLDCOPY && -d $T/usrlocal/lib && ! -s $T/sudo.log ]]"
cp "$T/sudono" "$T/ib/sudo"
inst "$T/tmux-ok"
doctor() { env HOME="$T/ih" XDG_DATA_HOME="$T/ih/.local/share" PATH="$T/ib:$PATH" bash "$T/ih/.local/share/tmux-revive/app/bin/tmux-revive" doctor 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }
dr=$(doctor)
check "doctor says nothing about root's Claude Code" "grep -qF 'Claude Code is told about agent-say' <<<\"\$dr\" && ! grep -qi 'root' <<<\"\$dr\""
check "doctor finds the context hooks, the compaction one too" "grep -q '^ *ok *Claude Code reports its context left' <<<\"\$dr\""
cp "$CS" "$T/cs.doctor"
jq '.hooks.SessionStart |= map(select(.matcher != "compact"))' "$T/cs.doctor" >"$CS"
dr=$(doctor)
check "doctor asks for an update when the compaction hook is missing" "grep -q \"^ *no *Claude Code doesn't report its context left\" <<<\"\$dr\""
cp "$T/cs.doctor" "$CS"

# Installed inside someone else's tmux: that server is theirs, so nothing is loaded into it,
# set on it or saved from it. The tests can't be another user: REVIVE_TEST_UID stands in for
# this user's uid, and a tmux that logs what it's asked shows what reached the server.
printf '#!/bin/sh\necho "$*" >>%q\nexec %q "$@"\n' "$T/tmux.log" "$T/tmux-ok" >"$T/tmux-log"
chmod +x "$T/tmux-log"
snaps() { find "$T/ih/.local/share/tmux-revive/snapshots" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l; }
s0=$(snaps)
: >"$T/tmux.log"
REVIVE_TEST_UID=$((UID + 4242)) inst "$T/tmux-log"; rc=$?
check "inside another user's tmux, the installer says it's theirs" "((rc == 0)) && grep -qF \"inside $(id -un)'s tmux, so it's left to $(id -un)'s tmux-revive\" $T/inst.out && ! grep -q 'is protected' $T/inst.out"
check "and loads nothing into it, sets nothing on it, takes no snapshot" "! grep -qE '^(run-shell|set-option|set-hook|set )' $T/tmux.log && [[ \$(snaps) == $s0 ]]"
: >"$T/tmux.log"
REVIVE_TEST_UID=$((UID + 4242)) inst "$T/tmux-log" --uninstall; rc=$?
check "nor does its uninstall touch that server" "((rc == 0)) && ! grep -qE '^(set-option|set-hook|set )' $T/tmux.log"
inst "$T/tmux-ok"

# Installed by a user working inside someone else's tmux (sudo -i or su in one of the owner's
# panes): the owner's state keeps which tmux-revive that user has, for the owner's panel, and
# each install or update by that user says so again. The tests can't be another user:
# AGENT_SAY_TEST_OWNER stands in for the owner (name:home), AGENT_SAY_TEST_ROOT=1 for root.
"$T/tmux-ok" set-environment -g XDG_STATE_HOME "$T/ownerstate"
mkdir -p "$T/ownerhome"
other_inst() { # other_inst [SOURCE] [OPTION]: install.sh in a pane of the owner's tmux, as "another user"
	local src=${1:-$ROOT}
	rm -f "$T/other.done"
	"$T/tmux-ok" new-window -d -t i -n other "env -u REVIVE_DIR -u ZDOTDIR -u XDG_CONFIG_HOME -u XDG_STATE_HOME -u CLAUDE_CONFIG_DIR -u TMUX HOME=$(printf %q "$T/ih") XDG_DATA_HOME=$(printf %q "$T/ih/.local/share") TMUX_TMPDIR=$(printf %q "$T/ih") CODEX_HOME=$(printf %q "$T/ih/.codex") REVIVE_SOURCE=$(printf %q "$src") PATH=$(printf %q "$T/ib"):\$PATH AGENT_SAY_TEST_OWNER=owner:$(printf %q "$T/ownerhome") AGENT_SAY_TEST_ROOT=1 sh $(printf %q "$src/install.sh") ${2:-} >$(printf %q "$T/inst.out") 2>&1; touch $(printf %q "$T/other.done")"
	for _ in $(seq 300); do [[ -f $T/other.done ]] && break; sleep 0.1; done
}
me=$(id -un)
other_inst
check "a user's install inside someone else's tmux records its version in the owner's state" "[[ \$(cat $T/ownerstate/agent-say/users/$me 2>/dev/null) == \$(cat $ROOT/VERSION) ]]"
check "and nothing in its own" "[[ ! -e $T/ih/.local/state/agent-say/users ]]"
mkdir -p "$T/newer"
(cd "$ROOT" && git ls-files -co --exclude-standard -z | xargs -0 tar cf - 2>/dev/null) | (cd "$T/newer" && tar xf -)
echo 9.8.7 >"$T/newer/VERSION"
other_inst "$T/newer"
check "an update by that user records the new version" "[[ \$(cat $T/ownerstate/agent-say/users/$me 2>/dev/null) == 9.8.7 ]]"
other_inst "" --uninstall
check "and its uninstall takes the record away" "[[ -d $T/ownerstate/agent-say/users && ! -e $T/ownerstate/agent-say/users/$me ]]"
gone "$T/sock4"

# What a restored session was left on: its question declined, whenever (asked again), or its
# work cut short by the shutdown, told from its record after the snapshot and its status in
# it; work you stopped yourself before it, or a turn that ended, is neither.
echo "cut short by a shutdown"
CH=$T/cuthome
mkdir -p "$CH/.claude/projects/-p" "$CH/.codex/sessions/2026/01/05"
CS=11111111-2222-3333-4444-666666666666 CX=01aaaaaa-3333-7000-8000-000000000003
cuts() { # cuts KIND STATUS: cut_short's answer for the session's record as written
	HOME=$CH bash -c 'saved_s=$1; source <(sed -n "/^cut_short() {/,/^}/p" "$2"); cut_short "$3"; echo "${CUT:--}"' _ \
		"$(date -d '-10 seconds' +%s)" "$ROOT/scripts/restore.sh" \
		"{\"kind\":\"$1\",\"cmd\":\"codex resume $CX\",\"detail\":{\"sessionId\":\"$([[ $1 == claude ]] && echo $CS || echo $CX)\",\"configDir\":\"$CH/.claude\",\"status\":\"$2\"}}"
}
arts() { # arts: cut_short's ARTS for the session's transcript as written
	HOME=$CH bash -c 'saved_s=$1; source <(sed -n "/^cut_short() {/,/^}/p" "$2"); cut_short "$3"; echo "$ARTS"' _ \
		"$(date -d '-10 seconds' +%s)" "$ROOT/scripts/restore.sh" \
		"{\"kind\":\"claude\",\"detail\":{\"sessionId\":\"$CS\",\"configDir\":\"$CH/.claude\",\"status\":\"idle\"}}"
}
ts() { date -u -d "$1" +%Y-%m-%dT%H:%M:%S.123Z; }
cl() { printf '%s\n' "$@" >"$CH/.claude/projects/-p/$CS.jsonl"; }
ask='{"type":"assistant","timestamp":"'$(ts '-1 minute')'","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"toolu_q","name":"AskUserQuestion","input":{}}]}}'
run='{"type":"assistant","timestamp":"'$(ts '-1 minute')'","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"toolu_b","name":"Bash","input":{}}]}}'
no='{"type":"user","timestamp":"%s","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_q","content":"The user doesn'"'"'t want to proceed with this tool use. The tool use was rejected."}]}}'
stop='{"type":"user","timestamp":"%s","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user%s]"}]}}'
cl "$ask"
check "a Claude Code that never had an Artifact isn't waited on for one" "[[ \$(arts) == 0 ]]"
cl "$ask" '{"type":"user","timestamp":"'$(ts '-2 days')'","message":{"role":"user","content":"see https://claude.ai/artifact/AbcAbcAbcAbcAbcAbcAbc"}}'
check "one whose transcript has an Artifact's link is" "[[ \$(arts) == 1 ]]"
cl "$ask"
check "a question open at the snapshot, unanswered: declined" "[[ \$(cuts claude waiting) == declined ]]"
cl "$run"
check "busy at the snapshot, its turn never ended: interrupted" "[[ \$(cuts claude busy) == interrupted ]]"
check "idle at the snapshot, its transcript ending on a tool call: interrupted" "[[ \$(cuts claude idle) == interrupted ]]"
cl "$ask"
check "idle at the snapshot, its question still open from a shutdown before (resumed, it reads idle): declined" "[[ \$(cuts claude idle) == declined ]]"
cl "$run" '{"type":"user","timestamp":"'$(ts '-1 minute')'","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_b","content":"ok"}]}}'
check "idle at the snapshot, its transcript ending on a tool result: interrupted" "[[ \$(cuts claude idle) == interrupted ]]"
cl '{"type":"user","timestamp":"'$(ts '-1 day')'","message":{"role":"user","content":"[agent-say notice from tmux-revive] Sorry about the interruption."}}'
check "idle at the snapshot, a prompt never answered: interrupted" "[[ \$(cuts claude idle) == interrupted ]]"
cl '{"type":"assistant","timestamp":"'$(ts '-1 minute')'","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"done"}]}}' '{"type":"user","timestamp":"'$(ts '-1 minute')'","message":{"role":"user","content":"<local-command-stdout>Set model</local-command-stdout>"}}'
check "idle at the snapshot, a slash command's output last: nothing" "[[ \$(cuts claude idle) == - ]]"
cl '{"type":"assistant","timestamp":"'$(ts '-1 minute')'","message":{"stop_reason":"stop_sequence","content":[{"type":"text","text":"done"}]}}'
check "idle at the snapshot, its reply finished: nothing" "[[ \$(cuts claude idle) == - ]]"
cl "$ask" "$(printf "$no" "$(ts now)")" "$(printf "$stop" "$(ts now)" ' for tool use')"
check "the question declined as it shut down, after the snapshot: declined" "[[ \$(cuts claude idle) == declined ]]"
cl "$ask" "$(printf "$no" "$(ts '-1 hour')")" "$(printf "$stop" "$(ts '-1 hour')" ' for tool use')"
check "a question declined an hour before, still its last word: declined, asked again" "[[ \$(cuts claude idle) == declined ]]"
cl "$run" "$(printf "$stop" "$(ts '-1 hour')" '')"
check "work you stopped an hour before: nothing" "[[ \$(cuts claude idle) == - ]]"
cl "$run" "$(printf "$stop" "$(ts now)" '')"
check "work stopped as it shut down: interrupted" "[[ \$(cuts claude busy) == interrupted ]]"
cl "$run" '{"type":"assistant","timestamp":"'$(ts now)'","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"done"}]}}'
check "busy at the snapshot but its turn ended after: nothing" "[[ \$(cuts claude busy) == - ]]"
# Background work it was waiting on when it shut down, which never reported back: a shell
# run in the background, a Monitor or an agent, launched since the last notice tmux-revive
# sent, however long before; done once its notification is in, as Claude Code records it.
bg() { # bg ID NAME TASK WHEN: a background launch and the reply naming its task
	printf '{"type":"assistant","timestamp":"%s","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"%s","name":"%s","input":{"run_in_background":true}}]}}\n' "$(ts "$4")" "$1" "$2"
	printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":[{"type":"text","text":"%s"}]}]}}' "$(ts "$4")" "$1" "$3"
}
sh_bg=$(bg toolu_g Bash 'Command running in background with ID: b34hl3fij. Output is being written to: /tmp/b34hl3fij.output' '-2 minutes')
ag_bg=$(bg toolu_a Agent 'Async agent launched successfully.\nagentId: a00282d5ce7cc081c (internal ID)' '-2 minutes')
mo_bg='{"type":"assistant","timestamp":"'$(ts '-2 minutes')'","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"toolu_m","name":"Monitor","input":{}}]}}
{"type":"user","timestamp":"'$(ts '-2 minutes')'","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_m","content":"Monitor started (task b1et1bvnl, expires in 21m 40s unless the source ends first)."}]}}'
waits='{"type":"assistant","timestamp":"'$(ts '-1 minute')'","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"I will wait for it."}]}}'
note() { printf '<task-notification>\\n<task-id>%s</task-id>\\n%s<status>completed</status>\\n</task-notification>' "$1" "${2:+<tool-use-id>$2</tool-use-id>\\n}"; }
cl "$sh_bg" "$waits"
check "a background shell it ended its turn waiting on, never reported: tasks" "[[ \$(cuts claude idle) == tasks ]]"
cl "$sh_bg" "$waits" '{"type":"queue-operation","operation":"enqueue","timestamp":"'$(ts now)'","content":"'"$(note b34hl3fij toolu_g)"'"}'
check "the same, its notification come in (a queue-operation record): nothing" "[[ \$(cuts claude idle) == - ]]"
killed='<task-notification>\n<task-id>b34hl3fij</task-id>\n<tool-use-id>toolu_g</tool-use-id>\n<status>killed</status>\n</task-notification>'
cl "$sh_bg" "$waits" '{"type":"queue-operation","operation":"enqueue","timestamp":"'$(ts now)'","content":"'"$killed"'"}'
check "killed after the snapshot, as Claude Code goes down at the shutdown: tasks" "[[ \$(cuts claude idle) == tasks ]]"
cl "$sh_bg" "$waits" '{"type":"queue-operation","operation":"enqueue","timestamp":"'$(ts '-1 minute')'","content":"'"$killed"'"}'
check "killed a minute before the snapshot, stopped by you: nothing" "[[ \$(cuts claude idle) == - ]]"
cl "$sh_bg" "$waits" '{"type":"user","timestamp":"'$(ts now)'","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_x","content":"'"$(note b34hl3fij toolu_g)"'"}]}}' '{"type":"assistant","timestamp":"'$(ts now)'","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"noted"}]}}'
check "a notification only quoted in a tool's output isn't one: tasks" "[[ \$(cuts claude idle) == tasks ]]"
cl "$sh_bg" '{"type":"assistant","timestamp":"'$(ts '-1 minute')'","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"toolu_s","name":"TaskStop","input":{"task_id":"b34hl3fij"}}]}}' "$waits"
check "one it stopped itself (TaskStop, which sends no notification): nothing" "[[ \$(cuts claude idle) == - ]]"
cl "$ag_bg" "$waits"
check "a background agent never reported: tasks" "[[ \$(cuts claude idle) == tasks ]]"
cl "$ag_bg" "$waits" '{"type":"user","timestamp":"'$(ts now)'","message":{"role":"user","content":"'"$(note a00282d5ce7cc081c)"'"}}' '{"type":"assistant","timestamp":"'$(ts now)'","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"noted"}]}}'
check "the agent's notification by its task id only: nothing" "[[ \$(cuts claude idle) == - ]]"
cl "$mo_bg" "$waits"
check "a Monitor never reported: tasks" "[[ \$(cuts claude idle) == tasks ]]"
cl "$mo_bg" "$waits" '{"type":"attachment","timestamp":"'$(ts now)'","attachment":{"type":"queued_command","commandMode":"task-notification","prompt":"'"$(note b1et1bvnl)"'"}}'
check "the Monitor's notification (an attachment record): nothing" "[[ \$(cuts claude idle) == - ]]"
cl "$(bg toolu_g Bash 'Command running in background with ID: b34hl3fij.' '-7 days')" "$waits"
check "a background shell launched a week before the snapshot, never reported: tasks" "[[ \$(cuts claude idle) == tasks ]]"
filler=$(printf '{"type":"assistant","timestamp":"%s","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"%s"}]}}' "$(ts '-1 minute')" "$(head -c 3000 /dev/zero | tr '\0' x)")
cl "$sh_bg" $(for _ in $(seq 1000); do echo "$filler"; done) "$waits"
check "one launched more than 2 MB back in a long transcript, never reported: tasks" "[[ \$(cuts claude idle) == tasks ]]"
cl "$sh_bg" '{"type":"user","timestamp":"'$(ts '-90 seconds')'","message":{"role":"user","content":"[agent-say notice from tmux-revive 10:00Z] Sorry about the interruption."}}' "$waits"
check "one launched before tmux-revive's last notice: nothing, never asked twice" "[[ \$(cuts claude idle) == - ]]"
cl "$sh_bg"
check "busy at the snapshot with a background shell never reported: interrupted,tasks" "[[ \$(cuts claude busy) == interrupted,tasks ]]"
cl "$sh_bg" "$ask"
check "its question open, a background shell too: declined,tasks" "[[ \$(cuts claude waiting) == declined,tasks ]]"
cxr=$CH/.codex/sessions/2026/01/05/rollout-2026-01-05T00-00-00-$CX.jsonl
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_started"}}\n' "$(ts '-5 minutes')" >"$cxr"
check "codex: a turn started and never ended: interrupted" "[[ \$(cuts codex -) == interrupted ]]"
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_complete"}}\n' "$(ts '-1 minute')" >>"$cxr"
check "codex: its turn complete: nothing" "[[ \$(cuts codex -) == - ]]"
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_started"}}\n' "$(ts '-7 days')" >"$cxr"
check "codex: a turn started a week before the snapshot, never ended: interrupted" "[[ \$(cuts codex -) == interrupted ]]"
# OpenCode's turn, from its database (session_v2), never its server: still busy, never gone idle;
# or stopped at or after the snapshot. Without the database, or its columns: nothing.
OCD=$CH/ocdata/opencode
ocuts() {
	HOME=$CH bash -c 'saved_s=$1; source <(sed -n "/^cut_short() {/,/^}/p" "$2"); cut_short "$3"; echo "${CUT:--}"' _ \
		"$(date -d '-10 seconds' +%s)" "$ROOT/scripts/restore.sh" \
		"{\"kind\":\"opencode\",\"cmd\":\"opencode --session ses_cut1\",\"detail\":{\"sessionId\":\"ses_cut1\",\"dataDir\":\"$OCD\"}}"
}
ms() { echo $(($(date -d "$1" +%s) * 1000)); }
ocdb() { mkdir -p "$OCD"; : >"$OCD/opencode.db.new"; sqlite3 "$OCD/opencode.db.new" "$1" && mv -f "$OCD/opencode.db.new" "$OCD/opencode.db"; }
ocrow() { ocdb "create table session_v2(id text primary key, time_busy integer, time_idle integer, idle_outcome text); insert into session_v2 values ('ses_cut1', $1, $2, '$3')"; }
if command -v sqlite3 >/dev/null; then
	ocrow "$(ms '-1 minute')" "$(ms '-2 minutes')" succeeded
	check "opencode: a turn busy and never gone idle: interrupted" "[[ \$(ocuts) == interrupted ]]"
	ocrow "$(ms '-3 minutes')" "$(ms '-2 minutes')" succeeded
	check "opencode: its turn done: nothing" "[[ \$(ocuts) == - ]]"
	ocrow "$(ms '-1 minute')" "$(ms '-2 seconds')" interrupted
	check "opencode: stopped at the snapshot: interrupted" "[[ \$(ocuts) == interrupted ]]"
	ocrow "$(ms '-1 day')" "$(ms '-23 hours')" interrupted
	check "opencode: stopped by you a day before: nothing" "[[ \$(ocuts) == - ]]"
	ocdb "create table session_v2(id text primary key, title text); insert into session_v2 values ('ses_cut1', 'x')"
	check "opencode: a database without those columns: nothing" "[[ \$(ocuts) == - ]]"
	mv -f "$OCD/opencode.db" "$OCD/moved.db"
	check "opencode: no database: nothing" "[[ \$(ocuts) == - ]]"
fi
# Pi's turn, from its JSONL session: a prompt, a tool result or a tool call without an answer
# after it was cut mid-turn; an aborted turn only when stopped at or after the snapshot.
PIC=$CH/pi-sessions/2026-01-02T03-04-05-678Z_pi-cut-id.jsonl
mkdir -p "${PIC%/*}"
picuts() {
	HOME=$CH bash -c 'saved_s=$1; source <(sed -n "/^cut_short() {/,/^}/p" "$2"); cut_short "$3"; echo "${CUT:--}"' _ \
		"$(date -d '-10 seconds' +%s)" "$ROOT/scripts/restore.sh" \
		"{\"kind\":\"pi\",\"cmd\":\"pi --session pi-cut-id\",\"detail\":{\"sessionId\":\"pi-cut-id\",\"sessionFile\":\"$PIC\",\"sessionDir\":\"${PIC%/*}\"}}"
}
printf '{"type":"message","timestamp":"%s","message":{"role":"user","content":"go"}}\n' "$(ts '-1 minute')" >"$PIC"
check "pi: a prompt with no answer: interrupted" "[[ \$(picuts) == interrupted ]]"
printf '{"type":"message","timestamp":"%s","message":{"role":"assistant","stopReason":"stop","content":[]}}\n' "$(ts '-30 seconds')" >>"$PIC"
check "pi: its turn finished: nothing" "[[ \$(picuts) == - ]]"
printf '{"type":"message","timestamp":"%s","message":{"role":"assistant","stopReason":"aborted","content":[]}}\n' "$(ts '-5 seconds')" >>"$PIC"
check "pi: aborted as it shut down: interrupted" "[[ \$(picuts) == interrupted ]]"
printf '{"type":"message","timestamp":"%s","message":{"role":"assistant","stopReason":"aborted","content":[]}}\n' "$(ts '-2 minutes')" >>"$PIC"
check "pi: aborted before the snapshot: nothing" "[[ \$(picuts) == - ]]"
printf '{"type":"message","timestamp":"%s","message":{"role":"toolResult","toolCallId":"c1","content":[]}}\n' "$(ts '-30 seconds')" >>"$PIC"
check "pi: a tool result with no answer after it: interrupted" "[[ \$(picuts) == interrupted ]]"
printf '{"type":"message","timestamp":"%s","message":{"role":"assistant","stopReason":"toolUse","content":[]}}\n' "$(ts '-30 seconds')" >>"$PIC"
check "pi: a tool call cut off: interrupted" "[[ \$(picuts) == interrupted ]]"
mv -f "$PIC" "$PIC.moved"
check "pi: no session file: nothing" "[[ \$(picuts) == - ]]"

# What the restore then sends, as agent-say types it: into a session that has loaded (an agent
# in its pane, its screen settled, a Claude Code's record saying idle), as tmux-revive, needing
# no approval; never before. Run as a restore runs it, under a bash with no job control (its
# pane-init.sh): tmux then sees bash in front, with the agent in the same foreground group.
# Plain tmux by now is a wrapper for another server (above): the real one, as installed.
mkdir -p "$T/abin" "$HOME/.claude/sessions"
cp "$(command -v bash)" "$T/abin/claude"
printf '#!%s\nsleep 2; while printf "> " && IFS= read -r line; do echo "$line" >>%s; done\n' "$T/abin/claude" "$T/typed" >"$T/bin/fakeclaude"
chmod +x "$T/bin/fakeclaude"
export REVIVE_SOCKET=$T/sock5
tmux -S "$T/sock5" -f /dev/null new-session -d -s r -x 120 -y 30 "exec bash -c '$T/bin/fakeclaude; :'"
rp=$(tmux -S "$T/sock5" display -p -t r '#{pane_id}')
for _ in $(seq 20); do fp=$(pgrep -f "^$T/abin/claude $T/bin/fakeclaude\$") && break; sleep 0.2; done
printf '{"pid":%s,"sessionId":"s-r","status":"busy"}\n' "$fp" >"$HOME/.claude/sessions/$fp.json"
(PATH=${PATH//"$T/bin:"/}; source "$ROOT/scripts/common.sh"; REVIVE_SAY=$ROOT/bin/agent-say; source <(sed -n '/^revive_say() {/,/^}/p' "$ROOT/scripts/restore.sh"); revive_say "$rp" declined)
sleep 10
check "while its record says it is still busy loading, nothing is typed in (tmux sees $(tmux -S "$T/sock5" display -p -t r '#{pane_current_command}') in front)" "[[ ! -s $T/typed && \$(tmux -S $T/sock5 display -p -t r '#{pane_current_command}') == bash ]]"
printf '{"pid":%s,"sessionId":"s-r","status":"idle"}\n' "$fp" >"$HOME/.claude/sessions/$fp.json"
for _ in $(seq 30); do [[ -s $T/typed ]] && break; sleep 0.5; done
check "a session whose question was declined is asked, once loaded, to ask it again" "grep -q '^\\[agent-say notice from tmux-revive [0-9:]*Z\\] The computer shut down while your question was waiting, and it got marked declined. Your user didn.t decline it, so please ask again.\$' $T/typed && grep -q '^## \[tmux-revive -> $rp ' $AGENT_SAY_MAILBOX"
# That _revive done before the next is set up: still running, it reads the session record
# rewritten below and types the Artifacts' notice into what the next check reads.
revive_done() { for _ in $(seq 60); do pgrep -f "_revive $rp " >/dev/null || return 0; sleep 0.5; done; return 1; }
revive_done
# A Claude Code's Artifacts whose comment replies didn't come back, as its resumed self
# records them in the transcript its session record names: their links follow what was cut
# short, each once. Not the notice about it also open in another pane, nor one from before.
RS=99999999-2222-3333-4444-555555555555
mkdir -p "$HOME/.claude/projects/-r"
an() { printf '{"type":"system","subtype":"informational","timestamp":"%s","content":"Artifact comment monitor for https://claude.ai/artifact/%s %s"}' "$(ts "$1")" "$2" "$3"; }
an_lost="didn't resume: it couldn't restart in this session. Publish the Artifact again to turn automatic replies back on."
an_open="didn't resume its automatic replies here: this conversation is also open in tmux pane %9."
printf '%s\n' "$(an now K5mSbWWdcmEzBKstaxLDap "$an_lost")" "$(an now EiWEreoo2GN6GDffoonWWh "$an_lost")" "$(an now K5mSbWWdcmEzBKstaxLDap "$an_lost")" \
	"$(an now OpenElsewhereAAAAAAAAAA "$an_open")" "$(an '-1 hour' OlderOneAAAAAAAAAAAAAA "$an_lost")" >"$HOME/.claude/projects/-r/$RS.jsonl"
printf '{"pid":%s,"sessionId":"%s","status":"idle"}\n' "$fp" "$RS" >"$HOME/.claude/sessions/$fp.json"
typed_text() { sed 's/^\[agent-say notice from tmux-revive [0-9:]*Z\] //' "$T/typed"; }
: >"$T/typed"
(PATH=${PATH//"$T/bin:"/}; source "$ROOT/scripts/common.sh"; REVIVE_SAY=$ROOT/bin/agent-say; export AGENT_SAY_TEST_REVIVE_WAIT=8; source <(sed -n '/^revive_say() {/,/^}/p' "$ROOT/scripts/restore.sh"); revive_say "$rp" tasks)
revive_done
check "background work it waited on, and Artifacts whose replies didn't come back: both asked for, each link once, the work first and on its own" "[[ \$(typed_text) == \"Sorry about the interruption. The computer shut down while background work you were waiting on was still running, so it won't report back. Please check what didn't finish and start it again.\"\$'\\n'\"The restart didn't bring back your comment replies on these Artifacts: https://claude.ai/artifact/K5mSbWWdcmEzBKstaxLDap https://claude.ai/artifact/EiWEreoo2GN6GDffoonWWh. Please publish each one again to turn them back on, and if its file is gone, read the Artifact back first and publish to its link.\" ]]"
: >"$T/typed"
(PATH=${PATH//"$T/bin:"/}; source "$ROOT/scripts/common.sh"; REVIVE_SAY=$ROOT/bin/agent-say; export AGENT_SAY_TEST_REVIVE_WAIT=8 AGENT_SAY_REVIVE_GAP=3; source <(sed -n '/^revive_say() {/,/^}/p' "$ROOT/scripts/restore.sh"); revive_say "$rp" interrupted,tasks)
revive_done
check "work under way and background work: the second said after the first" "[[ \$(typed_text) == \"Sorry about the interruption. The computer shut down while you were working, so please pick up where you left off. The shutdown also stopped the background work you were waiting on, so it won't report back. Please check what didn't finish and start it again.\"\$'\\n'\"The restart didn't bring back\"* ]]"
rt=($(grep "^## \[tmux-revive -> $rp " "$AGENT_SAY_MAILBOX" | tail -n 2 | grep -oE '[0-9]{2}:[0-9]{2}:[0-9]{2}Z' | tr -d Z | while IFS=: read -r h m s; do echo $((10#$h * 3600 + 10#$m * 60 + 10#$s)); done))
check "notices after a restart take turns, a few seconds apart (${rt[*]})" "((\${#rt[@]} == 2 && rt[1] - rt[0] >= 3))"
sed -i '/couldn/d' "$HOME/.claude/projects/-r/$RS.jsonl"
: >"$T/typed"
(PATH=${PATH//"$T/bin:"/}; source "$ROOT/scripts/common.sh"; REVIVE_SAY=$ROOT/bin/agent-say; export AGENT_SAY_TEST_REVIVE_WAIT=8; source <(sed -n '/^revive_say() {/,/^}/p' "$ROOT/scripts/restore.sh"); revive_say "$rp" -)
revive_done; rd=$?
check "nothing cut short and no replies lost (only the notice about another pane): nothing typed" "((rd == 0)) && [[ ! -s $T/typed ]]"
ko=$(PATH=${PATH//"$T/bin:"/}; TMUX=$T/sock5,0,0 AGENT_SAY_INTERNAL=$(tmux -S "$T/sock5" show-options -gqv @agent-say-key) "$ROOT/bin/agent-say" --from tmux-revive _revive "$rp" 'tasks;x' 2>&1)
check "and what it says is only its own: a kind it doesn't know is refused, even with the key" "[[ \$ko == *'usage: agent-say _revive'* ]]"
gone "$T/sock5"
check "only agent-say's own may send it: an agent running it is refused" "! $ROOT/bin/agent-say --from x _revive %1 declined 2>/dev/null && ! AGENT_SAY_INTERNAL=0123456789abcdef0123456789abcdef $ROOT/bin/agent-say --from x _revive %1 declined 2>/dev/null"
unset REVIVE_SOCKET

# A plain click on a link in the panel opens it (revive.tmux's MouseUp1Pane), through a real tmux
# client: its own server (sock6), attached in a pane of another (sock7), with mouse events typed
# into that pane as a terminal sends them. A stand-in xdg-open on the server's PATH logs what it's
# given; never your browser. Panels are stand-ins: the Rust one by its name, the bash one in a
# tree of its own (bin/tmux-revive marks its pane, scripts/panel.sh prints and waits).
L=$T/link
mkdir -p "$L/bin" "$L/tree/bin" "$L/tree/scripts"
printf '#!/bin/sh\n{ printf "n=%%s" "$#"; printf " [%%s]" "$@"; echo; } >>%q\n' "$L/opened" >"$L/bin/xdg-open"
chmod +x "$L/bin/xdg-open"
cp "$ROOT/bin/tmux-revive" "$L/tree/bin/" && cp "$ROOT/scripts/common.sh" "$L/tree/scripts/"
printf '%s\n' "printf '║ │ https://example.com/bash-panel ║\n'; sleep 600" >"$L/tree/scripts/panel.sh"
lw=$(printf 'https://example.com/%s' "$(printf 'a%.0s' $(seq 74))") # 94 characters: to the box's edge
{
	printf '║ │ see https://example.com/a/b?c=1&d=2. ok\n'
	printf '║ │ %s ║\n' "$lw"
	printf '║ │   %-92s ║\n' 'tail/end.html'
	printf '║ │ 日本語 https://example.com/wide\n'
	printf '║ │ %s\n' "https://example.com/a;b'\$(touch $L/pwned)" "\$(touch $L/pwned2) ; touch $L/pwned3"
} >"$L/rs.txt"
printf '%s\n' "cat $(printf %q "$L/rs.txt"); exec -a tmux-revive-panel sleep 600" >"$L/rs.sh"
printf '%s\n' "printf 'https://example.com/plain\n'; exec sleep 600" >"$L/plain.sh"
for g in grab-plain grab-panel; do
	a=""; [[ $g == grab-panel ]] && a="-a tmux-revive-panel"
	printf '%s\n' "printf 'https://example.com/$g\n\033[?1000h\033[?1006h'; stty raw -echo; exec $a cat >$(printf %q "$L/$g")" >"$L/$g.sh"
done
lk() { "$REAL_TMUX" -S "$T/sock6" -f /dev/null "$@"; }
lo() { "$REAL_TMUX" -S "$T/sock7" -f /dev/null "$@"; }
(
	export PATH=$L/bin:${PATH//"$T/bin:"/} DISPLAY=:9 REVIVE_DIR=$T/linkdata
	unset WAYLAND_DISPLAY REVIVE_SOCKET
	lk new-session -d -s lk -n rs -x 100 -y 30 "bash $L/rs.sh"
	lk set -g mouse on \; set -g status off \; set -g @revive-interval 0 \; set -g @revive-shutdown-hook off
	lk new-window -d -n plain "bash $L/plain.sh"
	lk new-window -d -n grab-plain "bash $L/grab-plain.sh"
	lk new-window -d -n grab-panel "bash $L/grab-panel.sh"
	lk new-window -d -n bash-panel "REVIVE_PANEL_BASH=1 $L/tree/bin/tmux-revive panel"
	lk run-shell "$ROOT/revive.tmux"
	lo new-session -d -s lo -x 100 -y 30 "$REAL_TMUX -S $T/sock6 -f /dev/null attach -t lk"
	lo set -g status off
)
sleep 1.5
# click WINDOW X Y [X2]: a press and release at the pane's cell X,Y (from 0); with X2, a drag to it.
click() {
	lk select-window -t "lk:$1"; sleep 0.3
	lo send-keys -t lo -l $'\e[<0;'"$(($2 + 1));$(($3 + 1))M"; sleep 0.1
	[[ -n ${4:-} ]] && { lo send-keys -t lo -l $'\e[<32;'"$(($4 + 1));$(($3 + 1))M"; sleep 0.1; }
	lo send-keys -t lo -l $'\e[<0;'"$((${4:-$2} + 1));$(($3 + 1))m"; sleep 0.5
}
opened() { # opened LINES: waits for the log to have that many, then prints it
	for _ in $(seq 40); do (($(cat "$L/opened" 2>/dev/null | wc -l) >= $1)) && break; sleep 0.1; done
	cat "$L/opened" 2>/dev/null
}
: >"$L/opened"
click rs 10 0
check "a click on a link in the panel opens it, punctuation after it left out" "[[ \$(opened 1) == 'n=1 [https://example.com/a/b?c=1&d=2]' ]]"
: >"$L/opened"; click rs 10 1
check "a link carried on in the row under it opens whole" "[[ \$(opened 1) == 'n=1 [${lw}tail/end.html]' ]]"
: >"$L/opened"; click rs 8 2
check "and so does a click on the part in that row" "[[ \$(opened 1) == 'n=1 [${lw}tail/end.html]' ]]"
: >"$L/opened"; click rs 34 3
check "columns count wide characters as two" "[[ \$(opened 1) == 'n=1 [https://example.com/wide]' ]]"
: >"$L/opened"; click rs 10 4; click rs 8 5; sleep 1
check "a link with ' and \$(...) after it opens only up to the ', as one argument, and nothing runs" "[[ \$(opened 1) == 'n=1 [https://example.com/a;b]' && ! -e $L/pwned && ! -e $L/pwned2 && ! -e $L/pwned3 ]]"
: >"$L/opened"; lk delete-buffer 2>/dev/null; click rs 6 0 20; sleep 1
check "a drag over a link selects, and opens nothing" "[[ ! -s $L/opened ]] && lk show-buffer >/dev/null 2>&1"
lk send-keys -t lk:rs -X cancel 2>/dev/null
lk copy-mode -t lk:rs; click rs 10 0; lk send-keys -t lk:rs -X cancel 2>/dev/null
lk set-environment -gu DISPLAY \; set-environment -t lk -u DISPLAY; click rs 10 0
lk set-environment -g DISPLAY :9 \; set-environment -g REVIVE_TEST_ROOT 1; click rs 10 0
lk set-environment -gu REVIVE_TEST_ROOT; sleep 1
check "nothing opens in copy mode, with no desktop, or in root's tmux" "[[ ! -s $L/opened ]]"
click plain 5 0
click grab-plain 5 0
click grab-panel 5 0
lk set -p -t lk:plain @revive-panel 1; click plain 5 0; sleep 1
check "a click in another pane, or in a panel that wants the mouse, opens nothing" "[[ ! -s $L/opened ]]"
check "and a mark left on a pane that isn't the panel is dropped" "[[ -z \$(lk show -pqv -t lk:plain @revive-panel) ]]"
check "a program that wants the mouse still gets the release, panel or not" "grep -q '\[<0;6;1m' $L/grab-plain && grep -q '\[<0;6;1m' $L/grab-panel"
: >"$L/opened"; click bash-panel 10 0
check "the bash panel, by its pane's mark, opens links too" "[[ \$(opened 1) == 'n=1 [https://example.com/bash-panel]' ]]"
check "the click's command holds no text from the screen" "! lk list-keys -T root MouseUp1Pane | grep -q 'mouse_line\|mouse_word\|mouse_hyperlink'"
lk unbind -T root MouseUp1Pane \; bind -T root MouseUp1Pane display-message mine
lk run-shell "$ROOT/revive.tmux"
check "a click binding of your own is kept" "lk list-keys -T root MouseUp1Pane | grep -q 'display-message mine'"
gone "$T/sock7"
gone "$T/sock6"

# Old servers (CentOS 7) have bash 4.2: no mapfile -d, no namerefs, no [[ -v a[k] ]], and 4.2 and
# 4.3 call an empty "${a[@]}" (a slice, ${a[*]}, a bare `local -a a` too) unbound under set -u,
# which killed every exit trap there. The shipped bash may expand an array only in a form they run.
old_bash_unsafe() {
	local f
	for f in scripts/common.sh scripts/save.sh scripts/restore.sh scripts/daemon.sh scripts/pane-init.sh bin/tmux-revive revive.tmux; do
		# Comments out, and the safe forms: ${a[@]+"${a[@]...}"}, ${#a[@]}, ${!a[@]}, ${a[*]-...}.
		sed -E -e 's/^[[:space:]]*#.*//' \
			-e 's/\$\{([A-Za-z_][A-Za-z0-9_]*)\[[@*]\]\+"\$\{\1\[[@*]\][^}"]*\}"\}//g' \
			-e 's/\$\{[#!][A-Za-z_][A-Za-z0-9_]*\[[@*]\]\}//g' \
			-e 's/\$\{[A-Za-z_][A-Za-z0-9_]*\[[@*]\]:?-[^}]*\}//g' "$ROOT/$f" |
			grep -nE '\$\{!?[A-Za-z_][A-Za-z0-9_]*\[[@*]\]|\$\{![A-Za-z_][A-Za-z0-9_]*\}|(mapfile|readarray)[[:space:]]+(-[A-Za-z]+[[:space:]]+)*-[A-Za-z]*d|(local|declare|typeset)[[:space:]]+-[A-Za-z]*n|-v[[:space:]]+[A-Za-z_][A-Za-z0-9_]*\[|(local|declare|typeset)[[:space:]]+-[A-Za-z]*a[[:space:]]+([A-Za-z_][A-Za-z0-9_]*[[:space:]]+)*[A-Za-z_][A-Za-z0-9_]*([[:space:];]|$)' |
			sed "s|^|$f:|"
	done
}
unsafe=$(old_bash_unsafe)
[[ -n $unsafe ]] && printf '    %s\n' "$unsafe"
check "the shipped bash holds nothing bash 4.2 or 4.3 can't run" "[[ -z \$unsafe ]]"

# His save of 2026-12-13 18:49 (1.2.76): a pane's process ended while save.sh read its command
# line, the next read of /proc/PID/cmdline failed ("No such process") with the last argument still
# in hand, and the loop took that for one more argument, for 67 minutes, to 14.5 GB, with no save
# behind it. The race is made certain: a DEBUG trap (BASH_ENV) kills and waits out the pane's
# process right after save.sh has read its first argument.
echo "a pane's process ending while save reads it"
cat >"$T/argv-race.sh" <<'EOF'
set -T
trap '[[ ${FUNCNAME[0]:-} == read_argv && $BASH_COMMAND == ARGV+=* && ${1:-} == "$RACE_VICTIM" && ! -e $RACE_KILLED ]] && { : >"$RACE_KILLED"; kill -9 "$RACE_VICTIM"; n=0; while [[ -e /proc/$RACE_VICTIM ]] && ((n++ < 100)); do sleep 0.05; done; }' DEBUG
EOF
(
	export REVIVE_SOCKET=$T/sock9 REVIVE_DIR=$T/data9
	t new-session -d -s race -c "$T/proj" "bash --norc -c 'sleep 600 1 2; sleep 600; :'"
	sleep 0.5
	victim=$(pgrep -P "$(t list-panes -t race -F '#{pane_pid}')" -x sleep)
	ulimit -v 2000000
	RACE_VICTIM=$victim RACE_KILLED=$T/race.killed BASH_ENV=$T/argv-race.sh HOME=$FAKEHOME \
		timeout 30 bash "$ROOT/scripts/save.sh" auto --quiet 2>/dev/null
	echo "$?" >"$T/race.rc"
	gone "$T/sock9"
)
check "save finishes when a pane's process ends while it reads its command line, and writes its snapshot" "[[ -e $T/race.killed && \$(cat $T/race.rc) == 0 ]] && jq -e '[.sessions[].windows[].panes[]] | length == 1' $T/data9/last/state.json >/dev/null"

# TEST_OLD_BASH=/path/to/bash-4.2: a save and a restore run under it, tmux's way: revive.tmux loaded by
# the config (its hooks, the daemon and the restore on start through @revive-bash), and save.sh,
# pane-init.sh and the CLI by `bash` on the PATH. What any of them says on stderr is kept.
if [[ -n ${TEST_OLD_BASH:-} ]]; then
	OB=$T/oldbash
	mkdir -p "$OB" && ln -s "$TEST_OLD_BASH" "$OB/bash" && ln -s "$REAL_TMUX" "$OB/tmux"
	printf '#!/bin/sh\nexec %q "$@" 2>>%q\n' "$TEST_OLD_BASH" "$T/ob.err" >"$T/oldbash-logged" && chmod +x "$T/oldbash-logged"
	: >"$T/ob.err"
	obv=$("$OB/bash" -c 'echo "$BASH_VERSION"')
	echo "save and restore under bash $obv"
	cat >"$T/tmux8.conf" <<CONF
set -g default-shell $REVIVE_SHELL
set -g @revive-interval 0
set -g @revive-shutdown-hook off
set -g @revive-bash $T/oldbash-logged
run-shell '$ROOT/revive.tmux'
CONF
	ob() { "$REAL_TMUX" -S "$T/sock8" -f "$T/tmux8.conf" "$@"; }
	ob_wait() { for _ in $(seq 150); do eval "$1" && return 0; sleep 0.2; done; return 1; }
	(
		export PATH=$OB:${PATH//"$T/bin:"/} REVIVE_SOCKET=$T/sock8 REVIVE_DIR=$T/data8
		unset TMUX_REVIVE_BIN
		hash -r
		ob new-session -d -s ob -x 120 -y 40 -c "$T/proj"
		ob_wait '[[ -n $(ob show -gqv @revive-loaded) ]]'
		ob split-window -h -t ob -c /tmp
		ob new-window -t ob -n pager -c "$T/proj" "less /etc/hostname"
		ob send-keys -t ob:0.1 'echo marker-under-old-bash' Enter
		sleep 1
		bash "$ROOT/scripts/save.sh" manual --quiet 2>>"$T/ob.err"
		echo "save $?" >"$T/ob.rc"
		gone "$T/sock8"
		ob new-session -d -s 0 # what a bare `tmux` makes; revive.tmux restores into it
		ob_wait '[[ $(ob list-sessions -F "#{session_name}" 2>/dev/null) == ob ]] && (($(ob list-windows -t =ob 2>/dev/null | wc -l) == 2))'
		sleep 1
		bash "$ROOT/bin/tmux-revive" status >"$T/ob.status" 2>>"$T/ob.err"
		echo "status $?" >>"$T/ob.rc"
		bash "$ROOT/bin/tmux-revive" list >/dev/null 2>>"$T/ob.err"
		echo "list $?" >>"$T/ob.rc"
	)
	o8() { "$REAL_TMUX" -S "$T/sock8" -f /dev/null "$@"; }
	check "bash $obv: revive.tmux loaded, with it as its bash" "[[ -n \$(o8 show -gqv @revive-loaded) && \$(o8 show -gqv @revive-bash) == '$T/oldbash-logged' ]]"
	check "bash $obv: the save ran clean and kept the pager as a program" "grep -qx 'save 0' $T/ob.rc && jq -e '[.. | objects | select(.kind? == \"program\") | .cmd] | any(test(\"less\"))' $T/data8/last/state.json >/dev/null"
	check "bash $obv: the restore brought back its session, windows and split, placeholder gone" "[[ \$(o8 list-sessions -F '#{session_name}') == ob && \$(o8 list-windows -t =ob | wc -l) -eq 2 && \$(o8 list-panes -t =ob:0 | wc -l) -eq 2 ]]"
	check "bash $obv: the pager relaunched, the scrollback replayed" "o8 list-panes -a -F '#{pane_current_command}' | grep -q less && o8 capture-pane -p -t =ob:0.1 -S -50 | grep -q marker-under-old-bash"
	check "bash $obv: tmux-revive status and list ran clean" "grep -qx 'status 0' $T/ob.rc && grep -qx 'list 0' $T/ob.rc"
	check "bash $obv: no bash error from any of it" "! grep -E ': line [0-9]+: |invalid option|unbound variable' $T/ob.err"
	gone "$T/sock8"
fi

check "no ssh was run by anything this test started" "[[ ! -s $T/ssh-attempts ]]"

echo "$pass passed, $fail failed"
((fail == 0))

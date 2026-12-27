#!/usr/bin/env bash
# Signed releases end to end, offline and in a temp dir: a throwaway key signs
# releases built by scripts/release.sh from a copy of this tree, served from a
# local directory (REVIVE_RELEASE_BASE), installed into a sandbox home. Never
# touches your home, your tmux, your keys or the network.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/revive-release.XXXXXX")
unset TMUX TMUX_PANE SSH_AUTH_SOCK REVIVE_REF REVIVE_VERSION REVIVE_SOURCE REVIVE_REPO REVIVE_SIGNING_KEY
pass=0 fail=0
check() {
	if eval "$2"; then
		printf '  \033[32mpass\033[0m %s\n' "$1"; ((pass++))
	else
		printf '  \033[31mFAIL\033[0m %s\n' "$1"; ((fail++))
	fi
}
cleanup() { pkill -f -- "$T/" 2>/dev/null; [[ -n ${KEEP:-} ]] || rm -rf "$T"; } # and any link poller started here
trap cleanup EXIT

ssh-keygen -q -t ed25519 -N '' -C revive-test -f "$T/key"
ssh-keygen -q -t ed25519 -N '' -C someone-else -f "$T/other"
signer="tmux-revive-release namespaces=\"tmux-revive-release\" $(cut -d' ' -f1,2 "$T/key.pub")"

# A repo of this tree as it is (uncommitted work too), its installer trusting the test key.
mkdir -p "$T/repo"
(cd "$ROOT" && git ls-files -co --exclude-standard -z | xargs -0 tar cf - 2>/dev/null) | (cd "$T/repo" && tar xf -)
sed -i.bak "s|^ALLOWED_SIGNERS=.*|ALLOWED_SIGNERS='$signer'|" "$T/repo/install.sh" && rm "$T/repo/install.sh.bak"
echo 1.0.0 >"$T/repo/VERSION" # the versions below count up from 1.0.0, whatever this tree is at now
git -C "$T/repo" init -q -b main
git -C "$T/repo" add -A
git -C "$T/repo" -c user.name=t -c user.email=t@localhost commit -q -m base
REPO_SHA=$(git -C "$T/repo" rev-parse HEAD)

# No server anywhere: the installer finds no tmux to load into (a new enough one, though).
mkdir -p "$T/ib"
printf '#!/bin/sh\n[ "$1" = -V ] && { echo "tmux 3.4"; exit 0; }\nexit 1\n' >"$T/ib/tmux"
# Never your sudo: the installer would use it to reach root's Claude Code config.
printf '#!/bin/sh\necho "sudo: a password is required" >&2\nexit 1\n' >"$T/ib/sudo"
chmod +x "$T/ib/tmux" "$T/ib/sudo"
H=$T/h APP=$T/h/.local/share/tmux-revive/app
# inst [VAR=VALUE...] CMD...: run CMD in the sandbox home, stdout+stderr to $T/out.
inst() {
	env -u ZDOTDIR -u CLAUDE_CONFIG_DIR -u PI_CODING_AGENT_DIR -u PI_CODING_AGENT_SESSION_DIR HOME="$H" XDG_DATA_HOME="$H/.local/share" XDG_CONFIG_HOME="$H/.config" \
		XDG_STATE_HOME="$H/.local/state" XDG_CACHE_HOME="$H/.cache" TMUX_TMPDIR="$H" CODEX_HOME="$H/.codex" \
		REVIVE_RELEASE_BASE="$T/rel" PATH="$T/ib:$PATH" "$@" >"$T/out" 2>&1
}
fresh() { rm -rf "$H"; mkdir -p "$H"; }
installed() { [[ $(cat "$APP/VERSION" 2>/dev/null) == "$1" ]]; }
said() { grep -qF -- "$1" "$T/out"; }

# A stand-in `cargo zigbuild` (no zig needed): it logs its arguments and writes, for each
# target, a "binary" that answers --probe with the VERSION it was built from, as the real one
# does, and otherwise says `rust-panel ARGS`; for macOS a Mach-O header, with a code signature
# unless CARGO_UNSIGNED is set. CARGO_FAIL=TARGET fails that target. A stand-in rcodesign
# signs one (turns its load command into LC_CODE_SIGNATURE). The real cross-build is run by
# hand.
mkdir -p "$T/cargo" "$T/rcs"
cat >"$T/cargo/cargo" <<'EOF'
#!/bin/bash
[[ $1 == zigbuild ]] || exit 1
[[ $2 == --help ]] && exit 0
echo "$*" >>"$CARGO_LOG"
m="" t="" d=""
while (($#)); do case $1 in --manifest-path) m=$2; shift ;; --target-dir) d=$2; shift ;; --target) t=$2; shift ;; esac; shift; done
[[ $t == "${CARGO_FAIL:-}" ]] && { echo "error: could not compile for $t (stand-in)" >&2; exit 101; }
v=$(cat "${m%/panel-rs/Cargo.toml}/VERSION")
o=$d/${t%%.*}/release
mkdir -p "$o"
case $t in
*-apple-darwin)
	c=1d; [[ -n ${CARGO_UNSIGNED:-} ]] && c=19
	printf '\xcf\xfa\xed\xfe\x07\x00\x00\x01\x03\x00\x00\x00\x02\x00\x00\x00\x01\x00\x00\x00\x10\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x'$c'\x00\x00\x00\x10\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00' >"$o/tmux-revive-panel" ;;
*) printf '#!/bin/sh\n[ "$1" = --probe ] && { echo "ok %s"; exit 0; }\necho "rust-panel $*"\n' "$v" >"$o/tmux-revive-panel" ;;
esac
chmod +x "$o/tmux-revive-panel"
EOF
printf '#!/bin/bash\n[[ $1 == sign ]] && printf "\\x1d" | dd of="$2" bs=1 seek=32 conv=notrunc status=none\n' >"$T/rcs/rcodesign"
chmod +x "$T/cargo/cargo" "$T/rcs/rcodesign"
export CARGO_LOG=$T/cargo.log
case $(uname -m) in aarch64 | arm64) PLAT=linux-arm64 ;; *) PLAT=linux-x86_64 ;; esac
PLATS="linux-x86_64 linux-arm64 macos-x86_64 macos-arm64"

echo "release.sh"
rel() { PATH="$T/cargo:$PATH" bash "$T/repo/scripts/release.sh" "$@" >"$T/out" 2>&1; }
rel --dry-run --key "$T/key" --out "$T/rel/download/v1.0.0" 1.0.0; rc=$?
check "a dry run builds the tarball, SHA256SUMS and its signature" \
	"((rc == 0)) && [[ -s $T/rel/download/v1.0.0/tmux-revive-1.0.0.tar.gz && -s $T/rel/download/v1.0.0/SHA256SUMS && -s $T/rel/download/v1.0.0/SHA256SUMS.sig ]]"
check "and tags nothing, prints no publish commands" "! said 'gh release' && [[ -z \$(git -C $T/repo tag) ]]"
R0=$T/rel/download/v1.0.0
check "it builds the panel for the four platforms, --release --locked, from the clone" \
	"(( \$(grep -c -- '--release --locked' $CARGO_LOG) == 4 )) && ! grep -q -- '--manifest-path $T/repo/' $CARGO_LOG &&
	( for t in x86_64-unknown-linux-gnu.2.17 aarch64-unknown-linux-gnu.2.17 x86_64-apple-darwin aarch64-apple-darwin; do grep -q -- \"--target \$t\\\$\" $CARGO_LOG || exit 1; done )"
check "one binary per platform, named by version and platform" \
	"( for p in $PLATS; do [[ -x $R0/tmux-revive-panel-1.0.0-\$p ]] || exit 1; done )"
check "SHA256SUMS: the tarball's line first, then one for each binary, and they check out" \
	"(( \$(wc -l <$R0/SHA256SUMS) == 5 )) && head -n 1 $R0/SHA256SUMS | grep -q '  tmux-revive-1.0.0.tar.gz\$' &&
	(( \$(grep -c '  tmux-revive-panel-1.0.0-' $R0/SHA256SUMS) == 4 )) && (cd $R0 && sha256sum -c --quiet SHA256SUMS)"
check "and its signature covers them" \
	"ssh-keygen -Y verify -f <(echo '$signer') -I tmux-revive-release -n tmux-revive-release -s $R0/SHA256SUMS.sig <$R0/SHA256SUMS >/dev/null 2>&1"
check "the binary answers --probe with the release's version" "[[ \$($R0/tmux-revive-panel-1.0.0-$PLAT --probe) == 'ok 1.0.0' ]]"
check "an old installer's rule still finds exactly one tarball line" \
	"(( \$(grep -cE '^[0-9a-f]{64}  tmux-revive-[0-9]+\\.[0-9]+\\.[0-9]+\\.tar\\.gz\$' $R0/SHA256SUMS) == 1 ))"
CARGO_FAIL=aarch64-apple-darwin rel --dry-run --key "$T/key" --out "$T/of" 1.0.0; rc=$?
check "a platform that fails to build fails the release" "((rc != 0)) && said 'no release without every platform' && [[ ! -e $T/of/SHA256SUMS.sig ]]"
# The system's commands less any real rcodesign, so this holds once one is installed.
mkdir -p "$T/norcs"
for d in /usr/bin /bin; do
	for f in "$d"/*; do
		n=${f##*/}
		[[ $n == rcodesign || -e $T/norcs/$n || ! -x $f ]] || ln -s "$f" "$T/norcs/$n"
	done
done
CARGO_UNSIGNED=1 PATH="$T/cargo:$T/norcs" bash "$T/repo/scripts/release.sh" --dry-run --key "$T/key" --out "$T/ou" 1.0.0 >"$T/out" 2>&1; rc=$?
check "an unsigned macOS binary with no rcodesign fails the release, saying why" "((rc != 0)) && said 'no code signature' && said rcodesign"
CARGO_UNSIGNED=1 PATH="$T/rcs:$PATH" rel --dry-run --key "$T/key" --out "$T/ou2" 1.0.0; rc=$?
check "with rcodesign it is signed ad hoc, then summed" "((rc == 0)) && (cd $T/ou2 && sha256sum -c --quiet SHA256SUMS)"
mkdir -p "$T/nozig"
printf '#!/bin/sh\necho "error: no such command: zigbuild" >&2\nexit 101\n' >"$T/nozig/cargo" && chmod +x "$T/nozig/cargo"
PATH="$T/nozig:$PATH" bash "$T/repo/scripts/release.sh" --dry-run --key "$T/key" --out "$T/oz" 1.0.0 >"$T/out" 2>&1; rc=$?
check "no cargo-zigbuild: a clear error before anything is built" "((rc != 0)) && said 'needs cargo-zigbuild' && [[ ! -e $T/oz/tmux-revive-1.0.0.tar.gz ]]"
check "a key install.sh already trusts: no line to paste" "! said 'ALLOWED_SIGNERS='"
check "the private key is never printed" "! grep -q 'PRIVATE KEY' $T/out"
rel --dry-run --key "$T/key" --out "$T/rel/download/v1.1.0" 1.1.0
check "a dry run leaves the tree alone" "[[ -z \$(git -C $T/repo status --porcelain) && \$(cat $T/repo/VERSION) == 1.0.0 ]]"
check "the tarball holds the new VERSION" "[[ \$(tar xzOf $T/rel/download/v1.1.0/tmux-revive-1.1.0.tar.gz tmux-revive-1.1.0/VERSION) == 1.1.0 ]]"
mkdir -p "$T/rel/latest" && ln -s ../download/v1.1.0 "$T/rel/latest/download"
rel --dry-run --key "$T/other" --out "$T/o" 1.1.0
check "a dry run with another key prints the line to paste" "said \"ALLOWED_SIGNERS='tmux-revive-release namespaces=\\\"tmux-revive-release\\\" ssh-ed25519 \""
rel --dry-run --key "$T/key" --out "$T/o2" 0.9.0; rc=$?
check "a version older than VERSION is refused" "((rc != 0)) && said 'older than VERSION'"
echo dirt >>"$T/repo/README.md"
rel --dry-run --key "$T/key" --out "$T/o3" 1.1.0; rc=$?
check "a tree that isn't clean is refused" "((rc != 0)) && said 'clean'"
git -C "$T/repo" checkout -q README.md

git clone -q "$T/repo" "$T/maint"
git -C "$T/maint" config user.name t && git -C "$T/maint" config user.email t@localhost
PATH="$T/cargo:$PATH" bash "$T/maint/scripts/release.sh" --key "$T/other" --out "$T/o4" 1.2.0 >"$T/out" 2>&1; rc=$?
check "a real release with a key install.sh doesn't trust is refused" "((rc != 0)) && said \"doesn't trust\" && [[ -z \$(git -C $T/maint tag) ]]"
PATH="$T/cargo:$PATH" bash "$T/maint/scripts/release.sh" --key "$T/key" --out "$T/o5" 1.2.0 >"$T/out" 2>&1; rc=$?
check "a real release commits VERSION, tags it, prints the push and gh commands" \
	"((rc == 0)) && [[ \$(git -C $T/maint cat-file -t v1.2.0) == tag && \$(git -C $T/maint show v1.2.0:VERSION) == 1.2.0 ]] && said 'git push origin main v1.2.0' && said 'gh release create v1.2.0'"
check "the gh command publishes the four binaries too" \
	"( for p in $PLATS; do grep 'gh release create v1.2.0' -A 1 $T/out | grep -qF $T/o5/tmux-revive-panel-1.2.0-\$p || exit 1; done )"
check "and pushes nothing" "[[ -z \$(git -C $T/repo tag) && \$(git -C $T/repo rev-parse HEAD) == $REPO_SHA ]]"

echo "install"
fresh
inst sh "$T/repo/install.sh" --no-config; rc=$?
check "a good release installs (the latest)" "((rc == 0)) && installed 1.1.0 && said 'signed by the release key'"
PB=$APP/vendor/bin/tmux-revive-panel
check "the panel's binary for this computer is installed, checked and probed" \
	"[[ -x $PB && \$($PB --probe) == 'ok 1.1.0' ]] && cmp -s $PB $T/rel/download/v1.1.0/tmux-revive-panel-1.1.0-$PLAT && said 'binary checks out'"
check "it says where it came from" "grep -qxF 'release v1.1.0 (signature verified)' $APP/INSTALLED"
inst "$H/.local/bin/tmux-revive" version
check "tmux-revive version prints it" "said 'tmux-revive 1.1.0' && said 'installed from release v1.1.0 (signature verified)'"
check "--no-config reached the release's own installer" "[[ ! -e $H/.tmux.conf && ! -e $H/.config/tmux ]]"

# The dispatcher, in a copy of that install whose bash panel only says how it was run.
echo "tmux-revive panel: Rust or bash"
D=$T/disp
rm -rf "$D" && cp -a "$APP" "$D"
printf 'echo "bash-panel $*"\n' >"$D/scripts/panel.sh"
pan() { # pan [VAR=VALUE...] [ARG...]: what `tmux-revive panel ARG...` ran
	local e=()
	while [[ ${1:-} == *=* ]]; do e+=("$1"); shift; done
	inst env "${e[@]}" "$D/bin/tmux-revive" panel "$@"
	cat "$T/out"
}
for a in "" "--once" "--once --snapshot $T/x"; do
	check "panel${a:+ $a}: the binary" "[[ \$(pan $a) == 'rust-panel $a' ]]"
done
check "REVIVE_PANEL_BASH=1: bash" "[[ \$(pan REVIVE_PANEL_BASH=1) == 'bash-panel ' ]]"
for a in --rows "--peek %1 5" --keys --paste --show --asking --running "--once --rows"; do
	check "panel $a: always bash" "[[ \$(pan $a) == 'bash-panel $a' ]]"
done
chmod a-x "$D/vendor/bin/tmux-revive-panel"
check "a binary that isn't executable: bash" "[[ \$(pan) == 'bash-panel ' ]]"
printf '\177ELF\002\001\001\000garbage\000\000' >"$D/vendor/bin/tmux-revive-panel" && chmod +x "$D/vendor/bin/tmux-revive-panel"
check "a binary that fails to exec: bash" "[[ \$(pan | tail -n 1) == 'bash-panel ' ]]"
rm "$D/vendor/bin/tmux-revive-panel"
check "no binary: bash" "[[ \$(pan) == 'bash-panel ' ]]"
# A checkout's own build is used only if it answers --probe with this tree's version.
mkdir -p "$D/panel-rs/target/release"
printf '#!/bin/sh\n[ "$1" = --probe ] && { echo "ok 0.9.9"; exit 0; }\necho "rust-panel $*"\n' >"$D/panel-rs/target/release/tmux-revive-panel"
chmod +x "$D/panel-rs/target/release/tmux-revive-panel"
check "a checkout's build of another version: bash" "[[ \$(pan) == 'bash-panel ' ]]"
sed -i.bak 's/0\.9\.9/1.1.0/' "$D/panel-rs/target/release/tmux-revive-panel"
check "a checkout's build of this version: the binary" "[[ \$(pan) == 'rust-panel ' ]]"
fresh
inst env REVIVE_VERSION=1.0.0 sh "$T/repo/install.sh" --no-config; rc=$?
check "REVIVE_VERSION pins that release" "((rc == 0)) && installed 1.0.0"
inst "$H/.local/bin/tmux-revive" update --no-config; rc=$?
check "update moves to the latest release, saying from and to" "((rc == 0)) && installed 1.1.0 && said '1.0.0 -> 1.1.0'"
inst "$H/.local/bin/tmux-revive" update --version 1.0.0 --no-config; rc=$?
check "update --version goes to that one, even back" "((rc == 0)) && installed 1.0.0 && said '1.1.0 -> 1.0.0'"
# An update while a link runs (1.2.68 to 1.2.69, on the user's laptop): agent-say's poller for
# the link went on in the old app's agent-say, deleted with app.old, and none of the new one's
# link code ever ran. The installer, as update runs it, starts each link again from the agent-say
# it installed (once: revive.tmux does it where it loads into this user's tmux). Here a
# stand-in poller from the old app, run as agent-say _poll runs (flock holding the link's lock,
# its pid kept); the one started in its place is the real one, its ssh a stand-in that waits.
# Linux only: a poller from before an update is told by /proc.
LK=$H/.local/state/agent-say/links/devbox.invalid
stale() { # the pids still running an agent-say that went with $APP.old
	local p
	for p in /proc/[0-9]*; do
		[[ $(readlink "$p/fd/255" 2>/dev/null) == "$APP.old/bin/agent-say (deleted)" ]] && echo "${p#/proc/}"
	done
}
oldpoller() { # a stand-in poller for devbox.invalid, run from the app installed now
	# The last install's start of the links (detached, in the background) is through first.
	for _ in $(seq 100); do pgrep -f "unset TMUX TMUX_PANE.*$T/" >/dev/null || break; sleep 0.1; done
	pkill -f -- "$T/" 2>/dev/null
	rm -rf "$LK" && mkdir -p "$LK" && touch "$LK/on"
	cat >"$APP/bin/agent-say" <<'EOF'
#!/usr/bin/env bash
# Stands in for an old agent-say's link poller (_poll HOST): holds the link's lock, and waits.
[[ $1 == _poll ]] || exit 0
d=$XDG_STATE_HOME/agent-say/links/$2
[[ -n ${STANDIN:-} ]] || STANDIN=1 exec flock -n -o "$d/lock" "$0" "$@"
echo $$ >"$d/pid"
while :; do sleep 1; done
EOF
	XDG_STATE_HOME=$H/.local/state setsid -f "$APP/bin/agent-say" _poll devbox.invalid </dev/null >/dev/null 2>&1
	for _ in $(seq 50); do [[ -s $LK/pid ]] && break; sleep 0.1; done
	old=$(cat "$LK/pid" 2>/dev/null)
	[[ $(readlink "/proc/$old/fd/255" 2>/dev/null) == "$APP/bin/agent-say" ]] || echo "    (the stand-in poller didn't start)"
}
restarted() { # the stand-in is gone, none runs the old app's agent-say, and the new one runs the link
	local i
	for i in $(seq 100); do [[ -z $(stale) && $(readlink "/proc/$(cat "$LK/pid" 2>/dev/null)/fd/255" 2>/dev/null) == "$APP/bin/agent-say" ]] && break; sleep 0.1; done
	[[ -n $old && -z $(stale) && $(readlink "/proc/$(cat "$LK/pid" 2>/dev/null)/fd/255" 2>/dev/null) == "$APP/bin/agent-say" ]] && ! kill -0 "$old" 2>/dev/null
}
inpane() { # inpane VAR=VALUE... -- UPDATE-ARGS...: tmux-revive update, run in a pane of a tmux
	# standing in for another user's (AGENT_SAY_TEST_OWNER), as inst runs it otherwise
	local -a e=()
	while [[ $1 != -- ]]; do e+=("$1"); shift; done
	shift
	rm -f "$T/pane.rc"
	tmux -S "$T/sock" -f /dev/null new-session -d -s other "$(printf '%q ' env -u ZDOTDIR -u CLAUDE_CONFIG_DIR HOME="$H" \
		XDG_DATA_HOME="$H/.local/share" XDG_CONFIG_HOME="$H/.config" XDG_STATE_HOME="$H/.local/state" XDG_CACHE_HOME="$H/.cache" \
		TMUX_TMPDIR="$H" CODEX_HOME="$H/.codex" REVIVE_RELEASE_BASE="$T/rel" PATH="$T/ib:$PATH" AGENT_SAY_SSH="$T/waitssh" "${e[@]}" \
		"$H/.local/bin/tmux-revive" update "$@") >$(printf %q "$T/out") 2>&1; echo \$? >$(printf %q "$T/pane.rc")"
	for _ in $(seq 600); do [[ -s $T/pane.rc ]] && break; sleep 0.1; done
	tmux -S "$T/sock" kill-server 2>/dev/null
	rc=$(cat "$T/pane.rc" 2>/dev/null) || rc=99
}
if [[ -d /proc/self/fd ]] && command -v flock >/dev/null && command -v setsid >/dev/null; then
	printf '#!/bin/sh\nwhile :; do sleep 1; done\n' >"$T/waitssh" && chmod +x "$T/waitssh"
	oldpoller
	inst env AGENT_SAY_SSH="$T/waitssh" "$H/.local/bin/tmux-revive" update --no-config; rc=$?
	check "an update starts a running link again from the new agent-say, so none goes on in the old one, deleted" \
		"((rc == 0)) && installed 1.1.0 && restarted"
	check "quietly: nothing said, nothing logged" \
		"! said 'agent-say:' && ! said '_resume-links' && ! grep -qs 'links not started' $H/.local/share/tmux-revive/revive.log"
	# Updated in a pane of someone else's tmux, where agent-say works for that tmux's owner: this
	# user's links start again, as this user, and nothing of the owner's is touched. Root's tmux,
	# with a user who ran su there (agent-say would ask root's for it):
	oldpoller
	inpane AGENT_SAY_TEST_OWNER=root:"$T/ownerhome" -- --version 1.0.0 --no-config
	check "updated in root's tmux by a user (su): that user's own link starts again" \
		"((rc == 0)) && installed 1.0.0 && restarted && [[ ! -e $H/.local/state/agent-say/ask ]]"
	# A user's tmux, with root in it (sudo -i): root's links, never the user's.
	OL=$T/ownerhome/.local/state/agent-say/links/ownerbox.invalid
	mkdir -p "$OL" && touch "$OL/on"
	oldpoller
	inpane AGENT_SAY_TEST_OWNER=owner:"$T/ownerhome" AGENT_SAY_TEST_ROOT=1 -- --no-config
	check "updated in a user's tmux by root (sudo -i): root's own link starts again, none of that user's" \
		"((rc == 0)) && installed 1.1.0 && restarted && [[ ! -e $OL/pid && ! -e $OL/lock ]]"
	# The installer run on its own (curl ... | sh, as on a server) does the same.
	oldpoller
	inst env AGENT_SAY_SSH="$T/waitssh" sh "$T/repo/install.sh" --no-config; rc=$?
	check "the installer run on its own (curl | sh) starts a running link again too" "((rc == 0)) && installed 1.1.0 && restarted"
	pkill -f -- "$T/" 2>/dev/null
	rm -rf "$LK"
else
	echo "  (an update while a link runs: not checked here, it needs /proc, flock and setsid)"
	inst "$H/.local/bin/tmux-revive" update --no-config
fi
rm "$T/rel/latest/download" && ln -s ../download/v1.0.0 "$T/rel/latest/download"
inst "$H/.local/bin/tmux-revive" update --no-config; rc=$?
check "a 'latest' older than what's installed is refused" "((rc != 0)) && installed 1.1.0 && said 'refusing to go back'"
rm "$T/rel/latest/download" && ln -s ../download/v1.1.0 "$T/rel/latest/download"

# bad NAME: a copy of the good release dir, for NAME's tampering.
bad() { rm -rf "$T/bad"; mkdir -p "$T/bad/download" "$T/bad/latest"; cp -r "$T/rel/download/v1.1.0" "$T/bad/download/"; ln -s ../download/v1.1.0 "$T/bad/latest/download"; B=$T/bad/download/v1.1.0; }
refused() { # refused WHAT EXPECTED-MESSAGE
	fresh
	inst env REVIVE_RELEASE_BASE="$T/bad" sh "$T/repo/install.sh" --no-config; rc=$?
	msg=$2
	check "$1 is refused, nothing installed" "((rc != 0)) && said \"\$msg\" && [[ ! -e $APP && ! -e $H/.local/bin/tmux-revive ]]"
}
bad; printf x >>"$B/tmux-revive-1.1.0.tar.gz"
refused "a tampered tarball" "doesn't match its signed checksum"
bad; printf x >>"$B/tmux-revive-1.1.0.tar.gz"
sed -i.bak "s/^[0-9a-f]*/$(sha256sum "$B/tmux-revive-1.1.0.tar.gz" | cut -d' ' -f1)/" "$B/SHA256SUMS"
refused "a SHA256SUMS changed to match a tampered tarball" "NOT signed by the tmux-revive release key"
bad; rm "$B/SHA256SUMS.sig"
refused "a missing signature" "has no signature"
bad; cp "$T/rel/download/v1.0.0/SHA256SUMS.sig" "$B/SHA256SUMS.sig"
refused "a signature of something else" "NOT signed by the tmux-revive release key"
bad; rm "$B/SHA256SUMS.sig"; ssh-keygen -q -Y sign -f "$T/other" -n tmux-revive-release "$B/SHA256SUMS"
refused "a signature by another key" "NOT signed by the tmux-revive release key"
bad; rm "$B/SHA256SUMS.sig"; ssh-keygen -q -Y sign -f "$T/key" -n file "$B/SHA256SUMS"
refused "the right key signing for another purpose (namespace)" "NOT signed by the tmux-revive release key"
bad; rm -rf "$B"; cp -r "$T/rel/download/v1.0.0" "$B"
fresh
inst env REVIVE_RELEASE_BASE="$T/bad" REVIVE_VERSION=1.1.0 sh "$T/repo/install.sh" --no-config; rc=$?
check "an older signed release passed off as the one pinned is refused" "((rc != 0)) && said 'asked for v1.1.0' && [[ ! -e $APP ]]"


# The panel's binary: a bad one is never installed, and never stops the install.
echo "the panel's binary"
resign() { # SHA256SUMS for $B's files as they are now, signed by the release key
	(cd "$B" && shopt -s nullglob && sha256sum tmux-revive-1.1.0.tar.gz tmux-revive-panel-1.1.0-* >SHA256SUMS)
	rm -f "$B/SHA256SUMS.sig"
	ssh-keygen -q -Y sign -f "$T/key" -n tmux-revive-release "$B/SHA256SUMS"
}
nobin() { # nobin WHAT EXPECTED-WARNING: installs, says so, no binary left
	check "$1: not installed, the install goes on" \
		"((rc == 0)) && installed 1.1.0 && said \"$2\" && said 'the bash panel will run' && [[ ! -e $APP/vendor/bin/tmux-revive-panel ]]"
}
pinst() { fresh; inst env REVIVE_RELEASE_BASE="$T/bad" "$@" sh "$T/repo/install.sh" --no-config; rc=$?; }
bad; printf x >>"$B/tmux-revive-panel-1.1.0-$PLAT"
pinst
nobin "a tampered binary" "doesn't match its signed checksum"
bad; printf '#!/bin/sh\nexit 1\n' >"$B/tmux-revive-panel-1.1.0-$PLAT"; resign
pinst
nobin "a signed binary whose probe fails" "didn't pass its check"
bad; printf '#!/bin/sh\necho "ok 1.0.0"\n' >"$B/tmux-revive-panel-1.1.0-$PLAT"; resign
pinst
nobin "a signed binary of another version" "wanted: ok 1.1.0"
bad; rm "$B/tmux-revive-panel-1.1.0-$PLAT"
pinst
nobin "a binary in SHA256SUMS that won't download" "couldn't download the panel's binary"
bad; rm "$B"/tmux-revive-panel-*; resign
pinst
check "a release with no binaries: installs, the bash panel, nothing said" \
	"((rc == 0)) && installed 1.1.0 && ! said \"panel's binary\" && [[ ! -e $APP/vendor/bin/tmux-revive-panel ]]"
# An installer from before the binary (v1.2.57) hands over without _REVIVE_SUMS: the new
# release's installer checks SHA256SUMS and its signature itself, then installs the binary.
if git -C "$ROOT" show v1.2.57:install.sh >"$T/old-install.sh" 2>/dev/null; then
	sed -i.bak "s|^ALLOWED_SIGNERS=.*|ALLOWED_SIGNERS='$signer'|" "$T/old-install.sh"
	fresh
	inst sh "$T/old-install.sh" --no-config; rc=$?
	check "an installer from before the binaries accepts a release with them" "((rc == 0)) && installed 1.1.0 && said 'signed by the release key'"
	check "and the release's own installer still gets the binary, checking the sums itself" \
		"[[ \$($APP/vendor/bin/tmux-revive-panel --probe) == 'ok 1.1.0' ]] && said 'binary checks out'"
	bad; rm "$B/SHA256SUMS.sig"; ssh-keygen -q -Y sign -f "$T/other" -n tmux-revive-release "$B/SHA256SUMS"
	fresh
	# The old outer installer would refuse that signature, so the inner one is run as it would be.
	mkdir -p "$T/inner" && rm -rf "$T/inner/src" && mkdir -p "$T/inner/src"
	tar xzf "$B/tmux-revive-1.1.0.tar.gz" -C "$T/inner/src" --strip-components=1
	inst env REVIVE_RELEASE_BASE="$T/bad" _REVIVE_ORIGIN="release v1.1.0 (signature verified)" REVIVE_SOURCE="$T/inner/src" sh "$T/inner/src/install.sh" --no-config; rc=$?
	nobin "with no sums handed over and a SHA256SUMS signed by another key, the binary" "couldn't check release v1.1.0's signed SHA256SUMS"
else
	check "v1.2.57's install.sh is in this checkout's history" false
fi
# From a checkout (REVIVE_SOURCE): its own build, if newer than its source. Never cargo.
mkdir -p "$T/repo/panel-rs/target/release" "$T/nocargo"
printf '#!/bin/sh\necho cargo "$@" >>%q\nexit 1\n' "$T/cargo-ran" >"$T/nocargo/cargo" && chmod +x "$T/nocargo/cargo"
printf '#!/bin/sh\n[ "$1" = --probe ] && { echo "ok 1.0.0"; exit 0; }\n' >"$T/repo/panel-rs/target/release/tmux-revive-panel"
chmod +x "$T/repo/panel-rs/target/release/tmux-revive-panel"
touch -d '1 hour ago' "$T/repo/panel-rs/src"/*.rs
fresh
inst env PATH="$T/nocargo:$T/ib:$PATH" REVIVE_SOURCE="$T/repo" sh "$T/repo/install.sh" --no-config; rc=$?
check "an install from a checkout copies its build, probed" \
	"((rc == 0)) && [[ \$($APP/vendor/bin/tmux-revive-panel --probe) == 'ok 1.0.0' ]] && said 'binary checks out'"
check "and not the rest of panel-rs/target" "[[ ! -e $APP/panel-rs/target ]]"
inst "$H/.local/bin/tmux-revive" uninstall; rc=$?
check "uninstall takes the binary with the app" "((rc == 0)) && [[ ! -e $APP ]]"
touch "$T/repo/panel-rs/src/main.rs"
fresh
inst env PATH="$T/nocargo:$T/ib:$PATH" REVIVE_SOURCE="$T/repo" sh "$T/repo/install.sh" --no-config; rc=$?
check "a build older than its source isn't copied (bash panel), and nothing is compiled" \
	"((rc == 0)) && said 'older than panel-rs/src' && [[ ! -e $APP/vendor/bin/tmux-revive-panel && ! -e $T/cargo-ran ]]"
rm -rf "$T/repo/panel-rs/target"

mkdir -p "$T/empty"
fresh
inst env REVIVE_RELEASE_BASE="$T/empty" sh "$T/repo/install.sh" --no-config; rc=$?
check "no release yet: says so, and how to follow main" "((rc != 0)) && said 'no release yet' && said 'REVIVE_REF=main' && [[ ! -e $APP ]]"
inst env REVIVE_VERSION=9.9.9 sh "$T/repo/install.sh" --no-config; rc=$?
check "a pinned version that doesn't exist is refused" "((rc != 0)) && said 'no release v9.9.9' && [[ ! -e $APP ]]"
# Until the maintainer puts the release key in, installs follow main as before, and say so.
sed "s|^ALLOWED_SIGNERS=.*|ALLOWED_SIGNERS='tmux-revive-release namespaces=\"tmux-revive-release\" REPLACE-WITH-THE-RELEASE-PUBLIC-KEY'|" "$ROOT/install.sh" >"$T/nokey-install.sh"
inst sh "$T/nokey-install.sh" --no-config; rc=$?
check "an installer without a release key yet follows main, and says so" "said 'no release key yet: following main'"
inst env REVIVE_VERSION=1.0.0 sh "$T/nokey-install.sh" --no-config; rc=$?
check "but a pinned version needs the key" "((rc != 0)) && said 'needs signed releases'"
fresh
for b in http://example.com/x relative/dir "$T/nope"; do
	inst env REVIVE_RELEASE_BASE="$b" sh "$T/repo/install.sh" --no-config; rc=$?
	check "REVIVE_RELEASE_BASE=$b is refused" "((rc != 0)) && said 'REVIVE_RELEASE_BASE' && [[ ! -e $APP ]]"
done
inst env REVIVE_VERSION=1.0.0 REVIVE_REF=main sh "$T/repo/install.sh" --no-config; rc=$?
check "REVIVE_VERSION with REVIVE_REF is refused" "((rc != 0)) && said 'pick one'"

# ssh-keygen too old for -Y, then none at all.
mkdir -p "$T/old"
printf '#!/bin/sh\necho "ssh-keygen: illegal option -- Y" >&2\necho "usage: ssh-keygen [-q] [-b bits]" >&2\nexit 1\n' >"$T/old/ssh-keygen"
chmod +x "$T/old/ssh-keygen"
# No terminal to ask on (REVIVE_TTY stands in for /dev/tty): stops as it always has.
inst env PATH="$T/old:$T/ib:$PATH" REVIVE_TTY="$T/no-such-tty" sh "$T/repo/install.sh" --no-config; rc=$?
check "an ssh-keygen without -Y verify: a clear error" "((rc != 0)) && said 'too old to check signatures' && [[ ! -e $APP ]]"
check "and, with no terminal, nothing asked" "! said 'Install from main instead'"
mkdir -p "$T/nossh"
for d in /usr/bin /bin; do
	for f in "$d"/*; do
		n=${f##*/}
		[[ $n == ssh-keygen || -e $T/nossh/$n || ! -x $f ]] || ln -s "$f" "$T/nossh/$n"
	done
done
inst env PATH="$T/ib:$T/nossh" REVIVE_TTY="$T/no-such-tty" sh "$T/repo/install.sh" --no-config; rc=$?
check "no ssh-keygen: a clear error" "((rc != 0)) && said 'needs ssh-keygen' && [[ ! -e $APP ]]"
check "and, with no terminal, nothing asked" "! said 'Install from main instead'"

# No tmux, or one too old: the installer stops before it fetches anything, saying how to
# get tmux on this system. PATH is the system's commands less tmux and package managers;
# uname and os-release are faked per system.
echo "tmux missing or too old"
mkdir -p "$T/notmux" "$T/mac" "$T/osr" "$T/tmux29"
for d in /usr/bin /bin; do
	for f in "$d"/*; do
		n=${f##*/}
		[[ $n =~ ^(tmux|brew|port|apt-get|dnf|yum|pacman|zypper|apk|xbps-install|emerge|nix-env|sudo)$ || -e $T/notmux/$n || ! -x $f ]] || ln -s "$f" "$T/notmux/$n"
	done
done
cp "$T/ib/sudo" "$T/notmux/sudo"
printf '#!/bin/sh\n[ "$1" = -s ] && { echo Darwin; exit 0; }\nexec %q "$@"\n' "$(command -v uname)" >"$T/mac/uname"
printf '#!/bin/sh\necho "tmux 2.9"\n' >"$T/tmux29/tmux"
chmod +x "$T/mac/uname" "$T/tmux29/tmux"
printf 'NAME="Ubuntu"\nID=ubuntu\nID_LIKE=debian\n' >"$T/osr/ubuntu"
printf 'NAME="Arch Linux"\nID=arch\n' >"$T/osr/arch"
printf 'NAME="Fedora Linux"\nID=fedora\n' >"$T/osr/fedora"
printf 'NAME="Linux Mint"\nID=linuxmint\nID_LIKE="ubuntu debian"\n' >"$T/osr/mint"
printf 'NAME="Plan 10"\nID=plan10\n' >"$T/osr/odd"
stops() { # stops WHAT EXPECTED-TEXT VAR=VALUE...: install with those; it stops and says the text
	local what=$1 want=$2
	shift 2
	fresh
	inst env "$@" sh "$T/repo/install.sh" --no-config; rc=$?
	check "$what" "((rc != 0)) && said \"\$want\" && said 'run the install command again' && [[ ! -e $H/.local/share/tmux-revive && ! -e $H/.local/bin ]]"
}
stops "no tmux on Ubuntu: stops, nothing installed, says apt" "sudo apt install tmux" PATH="$T/notmux" REVIVE_OS_RELEASE="$T/osr/ubuntu"
check "and says tmux isn't installed, on what, and the install line" \
	"said \"tmux isn't installed\" && said 'To install tmux on Ubuntu, run:' && said 'odysseyalive/tmux-revive/main/install.sh | sh'"
stops "no tmux on Arch: pacman" "sudo pacman -S tmux" PATH="$T/notmux" REVIVE_OS_RELEASE="$T/osr/arch"
stops "no tmux on Fedora: dnf" "sudo dnf install tmux" PATH="$T/notmux" REVIVE_OS_RELEASE="$T/osr/fedora"
stops "no tmux on Linux Mint (like ubuntu): apt" "sudo apt install tmux" PATH="$T/notmux" REVIVE_OS_RELEASE="$T/osr/mint"
stops "no tmux on a system it doesn't know: tmux's install page" "github.com/tmux/tmux/wiki/Installing" PATH="$T/notmux" REVIVE_OS_RELEASE="$T/osr/odd"
stops "no tmux on macOS without Homebrew: Homebrew first" "https://brew.sh" PATH="$T/mac:$T/notmux"
check "then brew install tmux" "said 'To install tmux on macOS' && said 'brew install tmux'"
printf '#!/bin/sh\nexit 0\n' >"$T/mac/brew" && chmod +x "$T/mac/brew"
stops "no tmux on macOS with Homebrew: brew install tmux" "brew install tmux" PATH="$T/mac:$T/notmux"
check "and no Homebrew detour" "! said 'brew.sh'"
rm "$T/mac/brew"
stops "tmux 2.9: too old, stops, nothing installed" "too old" PATH="$T/tmux29:$T/notmux" REVIVE_OS_RELEASE="$T/osr/ubuntu"
check "and says what it needs and how to get it" "said 'tmux is 2.9' && said '3.2 or newer' && said 'sudo apt install tmux'"

# EL8's own tmux stops at 2.7: there the installer offers to build one, asking on the
# terminal (REVIVE_TTY stands in for it). No, or no terminal, stops with the build steps.
mkdir -p "$T/tmux27"
printf '#!/bin/sh\necho "tmux 2.7"\n' >"$T/tmux27/tmux" && chmod +x "$T/tmux27/tmux"
printf 'NAME="AlmaLinux"\nID="almalinux"\nID_LIKE="rhel centos fedora"\nVERSION_ID="8.10"\n' >"$T/osr/alma8"
printf 'NAME="Rocky Linux"\nID="rocky"\nID_LIKE="rhel centos fedora"\nVERSION_ID="8.10"\n' >"$T/osr/rocky8"
printf 'NAME="AlmaLinux"\nID="almalinux"\nID_LIKE="rhel centos fedora"\nVERSION_ID="9.4"\n' >"$T/osr/alma9"
echo n >"$T/tty-no"
stops "tmux 2.7 on AlmaLinux 8: offers to build tmux" "Build tmux 3.8 from source into $H/.local now? [y/N]" \
	PATH="$T/tmux27:$T/notmux" REVIVE_OS_RELEASE="$T/osr/alma8" REVIVE_TTY="$T/tty-no"
check "said no: why, and the build steps, never dnf install tmux" \
	"said \"AlmaLinux 8's own tmux stops below 3.2\" && said 'To build it yourself, run:' && said 'sudo dnf install -y gcc make bison libevent-devel ncurses-devel' && said './configure --prefix=\$HOME/.local' && said 'AlmaLinux 9 ships tmux 3.2a' && ! said 'dnf install tmux'"
stops "no terminal to ask on: the same steps, no question" "To build it yourself, run:" \
	PATH="$T/tmux27:$T/notmux" REVIVE_OS_RELEASE="$T/osr/alma8" REVIVE_TTY="$T/no-such-tty"
check "and nothing asked" "! said 'Build tmux 3.8' && ! said 'dnf install tmux'"
stops "no tmux on Rocky 8: the same offer, not dnf install tmux" "Rocky Linux 8's own tmux stops below 3.2" \
	PATH="$T/notmux" REVIVE_OS_RELEASE="$T/osr/rocky8" REVIVE_TTY="$T/no-such-tty"
check "and says tmux isn't installed" "said \"tmux isn't installed\" && ! said 'dnf install tmux'"
stops "tmux 2.9 on AlmaLinux 9: dnf, as before" "sudo dnf install tmux" \
	PATH="$T/tmux29:$T/notmux" REVIVE_OS_RELEASE="$T/osr/alma9" REVIVE_TTY="$T/tty-no"
check "and no build offered" "! said 'Build tmux' && ! said 'To build it yourself'"
# Servers often mount /tmp noexec, and configure runs what it compiles: tmux is built where a
# program can run. Real noexec mounts in a private mount namespace (unshare -rm, so root
# there; -u is you again), with TMPDIR for /tmp and fresh tmpfs over /var/tmp and /usr/local.
# A stand-in dnf and curl keep it offline: curl notes where the download goes, then fails.
# Skipped where user namespaces aren't allowed.
nx() { # nx [-u] DIR...: say yes to the build on AlmaLinux 8 as root (-u: as you), DIR... noexec
	local u=""
	[[ $1 == -u ]] && { u=$(id -u); shift; }
	fresh
	: >"$T/nxb/curl.log"
	inst env PATH="$T/nxb:$T/tmux27:$T/notmux" REVIVE_OS_RELEASE="$T/osr/alma8" REVIVE_TTY="$T/tty-yes" TMPDIR="$T/nx" \
		unshare -rm sh -c 'u=$1 l=$2; shift 2
		mount -t tmpfs t /var/tmp && mount -t tmpfs t /usr/local || exit 99
		for d; do mount -t tmpfs -o noexec t "$d" || exit 99; done
		if [ -n "$u" ]; then unshare -U --map-user="$u" --map-group="$u" sh "$0" --no-config; else sh "$0" --no-config; fi
		rc=$?; ls -A "$TMPDIR" /var/tmp /usr/local "$HOME" | grep "^tmux-build" >"$l"; exit $rc' \
		"$T/repo/install.sh" "$u" "$T/nx-left" "$@"
	rc=$?
}
mkdir -p "$T/nx" "$T/nxb"
echo y >"$T/tty-yes"
printf '#!/bin/sh\nexit 0\n' >"$T/nxb/dnf"
printf '#!/bin/sh\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && echo "$2" >>%q; shift; done\nexit 22\n' "$T/nxb/curl.log" >"$T/nxb/curl"
chmod +x "$T/nxb/dnf" "$T/nxb/curl"
if unshare -rm sh -c "mount -t tmpfs -o noexec t $(printf %q "$T/nx") && unshare -U --map-user=$(id -u) --map-group=$(id -g) true" 2>/dev/null; then
	nx "$T/nx"
	check "/tmp noexec: tmux is built in /var/tmp instead" \
		"((rc != 0)) && grep -qx '/var/tmp/tmux-build\.[^/]*/tmux\.tgz' $T/nxb/curl.log && said 'download failed' && ! said 'Permission denied'"
	check "and nothing is left behind" "[[ -f $T/nx-left && ! -s $T/nx-left ]]"
	nx "$T/nx" /var/tmp
	check "root, /tmp and /var/tmp noexec: built in /usr/local, nothing left there" \
		"((rc != 0)) && grep -qx '/usr/local/tmux-build\.[^/]*/tmux\.tgz' $T/nxb/curl.log && said 'download failed' && [[ -f $T/nx-left && ! -s $T/nx-left ]]"
	nx "$T/nx" /var/tmp /usr/local
	check "root, nowhere a program can run: says so, then the build steps" \
		"((rc != 0)) && said \"won't build here: $T/nx, /var/tmp and /usr/local are all mounted noexec, so nothing can run from them\" && said './configure --prefix=/usr/local' && [[ ! -s $T/nxb/curl.log && -f $T/nx-left && ! -s $T/nx-left ]]"
	nx -u "$T/nx" /var/tmp "$H"
	check "a user, nowhere a program can run: names their home, then the build steps" \
		"((rc != 0)) && said \"won't build here: $T/nx, /var/tmp and $H are all mounted noexec, so nothing can run from them\" && said './configure --prefix=\$HOME/.local' && [[ ! -s $T/nxb/curl.log && -f $T/nx-left && ! -s $T/nx-left ]]"
	# The panel's binary is probed where it is installed, never in /tmp: a release install as you.
	fresh
	inst env TMPDIR="$T/nx" unshare -rm sh -c 'mount -t tmpfs -o noexec t "$TMPDIR" || exit 99
		exec unshare -U --map-user="$1" --map-group="$1" sh "$0" --no-config' "$T/repo/install.sh" "$(id -u)"; rc=$?
	check "/tmp noexec: the panel's binary is still installed, probed in the app" \
		"((rc == 0)) && v=\$(cat $APP/VERSION) && [[ \$($PB --probe) == \"ok \$v\" ]] && said 'binary checks out' && ! said 'the bash panel will run'"
else
	echo "  skipped: building tmux where /tmp is noexec (no user namespaces here)"
fi
# A tmux built before into ~/.local/bin (the system's still 2.7): used, and the shell rc
# block puts ~/.local/bin first. With a new enough system tmux, no PATH line.
own() { # own SYSTEM-TMUX-DIR: install with a tmux 3.8 in ~/.local/bin and that one on PATH
	fresh
	mkdir -p "$H/.local/bin" && : >"$H/.bashrc"
	printf '#!/bin/sh\n[ "$1" = -V ] && { echo "tmux 3.8"; exit 0; }\nexit 1\n' >"$H/.local/bin/tmux"
	chmod +x "$H/.local/bin/tmux"
	inst env PATH="$1:$T/ib:$PATH" REVIVE_OS_RELEASE="$T/osr/alma8" REVIVE_TTY="$T/tty-no" sh "$T/repo/install.sh"; rc=$?
}
own "$T/tmux27"
check "a tmux built before in ~/.local/bin: installs, nothing asked" "((rc == 0)) && [[ -d $APP ]] && ! said 'too old' && ! said 'Build tmux'"
check "and ~/.bashrc puts ~/.local/bin first" "grep -qxF \"case \\\":\\\$PATH:\\\" in ':$H/.local/bin:'*) ;; *) PATH='$H/.local/bin':\\\$PATH ;; esac\" $H/.bashrc"
check "and terminals open now are told" "said 'exec \$SHELL -l'"
own "$T/ib"
check "a new enough system tmux: no PATH line" "((rc == 0)) && grep -qF tmux-revive $H/.bashrc && ! grep -q 'PATH=' $H/.bashrc"
# OpenCode is told about agent-say in its global AGENTS.md, beside the user's own text, and its
# opencode.json is left alone (its shell runs agent-say without asking); uninstall takes only ours.
fresh
OC=$H/.config/opencode
mkdir -p "$H/.local/bin" "$OC" && : >"$H/.bashrc"
printf '#!/bin/sh\n[ "$1" = -V ] && { echo "tmux 3.8"; exit 0; }\nexit 1\n' >"$H/.local/bin/tmux" && chmod +x "$H/.local/bin/tmux"
printf '# My rules\n\nKeep replies short.\n' >"$OC/AGENTS.md"
printf '{"theme": "system", "permission": {"bash": "ask"}}\n' >"$OC/opencode.json" && cp "$OC/opencode.json" "$T/oc.json"
inst env REVIVE_OS_RELEASE="$T/osr/alma8" REVIVE_TTY="$T/tty-no" sh "$T/repo/install.sh"; rc=$?
check "opencode: install adds the agent-say note to its AGENTS.md, the user's text kept" \
	"((rc == 0)) && grep -qxF '<!-- >>> tmux-revive agent-say >>> -->' $OC/AGENTS.md && grep -qF -- '--from NAME' $OC/AGENTS.md && grep -qxF 'Keep replies short.' $OC/AGENTS.md && grep -qxF '# My rules' $OC/AGENTS.md"
check "opencode: and its opencode.json is left as it was" "cmp -s $OC/opencode.json $T/oc.json"
inst env REVIVE_OS_RELEASE="$T/osr/alma8" REVIVE_TTY="$T/tty-no" sh "$T/repo/install.sh"
check "opencode: installed again, one note" "[[ \$(grep -cxF '<!-- >>> tmux-revive agent-say >>> -->' $OC/AGENTS.md) == 1 ]]"
inst sh "$T/repo/install.sh" --uninstall; rc=$?
check "opencode: uninstall takes only its note" \
	"((rc == 0)) && ! grep -q 'tmux-revive\|agent-say' $OC/AGENTS.md && [[ \$(cat $OC/AGENTS.md) == \$(printf '# My rules\n\nKeep replies short.') ]] && cmp -s $OC/opencode.json $T/oc.json"
# Pi is told about agent-say in its global AGENTS.md (Pi reads it natively and doesn't ask before
# running agent-say); uninstall takes only our note.
fresh
PI=$H/.pi/agent
mkdir -p "$H/.local/bin" "$PI" && : >"$H/.bashrc"
printf '#!/bin/sh\n[ "$1" = -V ] && { echo "tmux 3.8"; exit 0; }\nexit 1\n' >"$H/.local/bin/tmux" && chmod +x "$H/.local/bin/tmux"
printf '# My pi rules\n\nBe brief.\n' >"$PI/AGENTS.md"
inst env REVIVE_OS_RELEASE="$T/osr/alma8" REVIVE_TTY="$T/tty-no" sh "$T/repo/install.sh"; rc=$?
check "pi: install adds the agent-say note to its AGENTS.md, the user's text kept" \
	"((rc == 0)) && grep -qxF '<!-- >>> tmux-revive agent-say >>> -->' $PI/AGENTS.md && grep -qF -- '--from NAME' $PI/AGENTS.md && grep -qxF 'Be brief.' $PI/AGENTS.md && grep -qxF '# My pi rules' $PI/AGENTS.md && said 'Pi can use agent-say'"
inst env REVIVE_OS_RELEASE="$T/osr/alma8" REVIVE_TTY="$T/tty-no" sh "$T/repo/install.sh"
check "pi: installed again, one note" "[[ \$(grep -cxF '<!-- >>> tmux-revive agent-say >>> -->' $PI/AGENTS.md) == 1 ]]"
inst sh "$T/repo/install.sh" --uninstall; rc=$?
check "pi: uninstall takes only its note" \
	"((rc == 0)) && ! grep -q 'tmux-revive\|agent-say' $PI/AGENTS.md && [[ \$(cat $PI/AGENTS.md) == \$(printf '# My pi rules\n\nBe brief.') ]]"
stops "a pinned version is asked for again the same way" "| REVIVE_VERSION=1.0.0 sh" PATH="$T/notmux" REVIVE_OS_RELEASE="$T/osr/arch" REVIVE_VERSION=1.0.0
inst env PATH="$T/notmux" sh "$T/repo/install.sh" --uninstall; rc=$?
check "uninstall doesn't need tmux" "((rc == 0)) && said 'uninstalled'"

# GitHub that answers badly: a stand-in curl and wget serve the default base (github.com
# release downloads) and GitHub's API from $T/rel. GH_FAIL=N fails each github.com download
# N times first, GH_DOWN=1 fails them all, GH_API_SRC serves the API's files from another
# release dir. sleep only notes how long it was asked to wait.
echo "release downloads that fail"
mkdir -p "$T/gh" "$T/ghw"
cat >"$T/gh/serve" <<EOF
#!/bin/bash
T=$(printf %q "$T")
EOF
cat >>"$T/gh/serve" <<'EOF'
url=$1 o=$2 h=$3
echo "$url" >>"$T/gh.log"
R=https://github.com/odysseyalive/tmux-revive/releases A=https://api.github.com/repos/odysseyalive/tmux-revive/releases
src=$T/rel api=${GH_API_SRC:-$T/rel}
touch "$T/gh/ids"
asset() { # asset TAG/NAME: its id, given out the first time it's asked for
	grep -qxF "$1" "$T/gh/ids" || echo "$1" >>"$T/gh/ids"
	echo $((100 + $(grep -nxF "$1" "$T/gh/ids" | cut -d: -f1)))
}
release() { # release TAG: the API's answer about it, compact like GitHub's
	local f n sep=""
	printf '{"url":"%s/1","tag_name":"%s","name":"%s","assets":[' "$A" "$1" "$1"
	for f in "$api/download/$1"/*; do
		n=${f##*/}
		printf '%s{"url":"%s/assets/%s","id":%s,"name":"%s","uploader":{"url":"https://api.github.com/users/x","id":7},"browser_download_url":"%s/download/%s/%s"}' \
			"$sep" "$A" "$(asset "$1/$n")" "$(asset "$1/$n")" "$n" "$R" "$1" "$n"
		sep=,
	done
	printf '],"body":"notes, with a \\"name\\":\\"SHA256SUMS\\" in them"}\n'
}
case $url in
"$R"/*)
	[[ -z ${GH_DOWN:-} ]] || exit 22
	k=$(printf %s "$url" | cksum | cut -d' ' -f1)
	n=$(cat "$T/gh/n.$k" 2>/dev/null || echo 0)
	echo $((n + 1)) >"$T/gh/n.$k"
	((n >= ${GH_FAIL:-0})) || exit 22
	case $url in
	"$R"/latest/download/*) cp "$src/latest/download/${url##*/}" "$o" ;;
	"$R"/download/*) cp "$src/download/${url#"$R"/download/}" "$o" ;;
	esac ;;
"$A"/latest) release "$(basename "$(readlink "$src/latest/download")")" >"$o" ;;
"$A"/tags/*) [[ -d $api/download/${url##*/} ]] || exit 22; release "${url##*/}" >"$o" ;;
"$A"/assets/*)
	[[ $h == 'Accept: application/octet-stream' ]] || exit 22
	a=$(sed -n "$((${url##*/} - 100))p" "$T/gh/ids")
	[[ -n $a ]] && cp "$api/download/$a" "$o" ;;
*) exit 22 ;;
esac
EOF
printf '#!/bin/bash\nurl="" o="" h=""\nwhile (($#)); do case $1 in https://*) url=$1 ;; -o) o=$2; shift ;; -H) h=$2; shift ;; esac; shift; done\nexec %q "$url" "$o" "$h"\n' "$T/gh/serve" >"$T/gh/curl"
printf '#!/bin/bash\nurl="" o="" h=""\nwhile (($#)); do case $1 in https://*) url=$1 ;; -O) o=$2; shift ;; --header=*) h=${1#--header=} ;; esac; shift; done\nexec %q "$url" "$o" "$h"\n' "$T/gh/serve" >"$T/ghw/wget"
printf '#!/bin/sh\necho "$1" >>%q\n' "$T/sleep.log" >"$T/gh/sleep"
cp "$T/gh/sleep" "$T/ghw/sleep"
chmod +x "$T/gh/serve" "$T/gh/curl" "$T/ghw/wget" "$T/gh/sleep" "$T/ghw/sleep"
mkdir -p "$T/nocurl" "$T/nojq"
for d in /usr/bin /bin; do
	for f in "$d"/*; do
		n=${f##*/}
		[[ ! -x $f ]] && continue
		[[ $n == curl || $n == wget || -e $T/nocurl/$n ]] || ln -s "$f" "$T/nocurl/$n"
		[[ $n == jq || -e $T/nojq/$n ]] || ln -s "$f" "$T/nojq/$n"
	done
done
# ghinst VAR=VALUE...: install from the default (GitHub) base through the stand-ins.
ghinst() {
	fresh; rm -f "$T/gh.log" "$T/sleep.log" "$T/gh"/n.*
	inst env -u REVIVE_RELEASE_BASE PATH="$T/gh:$T/ib:$PATH" "$@" sh "$T/repo/install.sh" --no-config; rc=$?
}
api_used() { grep -q '^https://api.github.com/repos/odysseyalive/tmux-revive/releases/assets/' "$T/gh.log"; }
ghinst GH_FAIL=2
check "a download that fails twice is tried again, and installs" "((rc == 0)) && installed 1.1.0 && said 'signed by the release key'"
check "after waiting 2 s, then 5 s, for each file (the panel's binary too)" "[[ \$(tr '\\n' ' ' <$T/sleep.log) == '2 5 2 5 2 5 2 5 ' ]]"
check "and no need for GitHub's API" "! api_used && ! said \"through GitHub's API\""
ghinst GH_DOWN=1
check "github.com never serving it: GitHub's API does, and it installs" \
	"((rc == 0)) && installed 1.1.0 && api_used && said \"couldn't get tmux-revive-1.1.0.tar.gz from github.com, so it came through GitHub's API instead\""
check "after trying github.com four times, waiting 2, 5 and 10 s" "[[ \$(head -n 3 $T/sleep.log | tr '\\n' ' ') == '2 5 10 ' ]] && (( \$(grep -c 'releases/latest/download/SHA256SUMS\$' $T/gh.log) == 4 ))"
check "the API is asked about the latest release, then the tag it names" \
	"grep -qx 'https://api.github.com/repos/odysseyalive/tmux-revive/releases/latest' $T/gh.log && grep -qx 'https://api.github.com/repos/odysseyalive/tmux-revive/releases/tags/v1.1.0' $T/gh.log"
ghinst GH_DOWN=1 REVIVE_VERSION=1.0.0
check "a pinned version comes through the API by its tag" "((rc == 0)) && installed 1.0.0 && api_used && ! grep -q 'releases/latest' $T/gh.log"
fresh; rm -f "$T/gh.log" "$T/sleep.log"
inst env -u REVIVE_RELEASE_BASE PATH="$T/gh:$T/ib:$T/nojq" GH_DOWN=1 sh "$T/repo/install.sh" --no-config
check "without jq the API's answer is still read, and the files still check out" \
	"api_used && said 'SHA256SUMS of release v1.1.0 is signed' && grep -q 'assets/[0-9]' $T/gh.log && said 'jq not found' && ! said 'download failed'"
bad; printf x >>"$B/tmux-revive-1.1.0.tar.gz"
ghinst GH_DOWN=1 GH_API_SRC="$T/bad"
check "a tampered tarball from the API is refused, nothing installed" \
	"((rc != 0)) && api_used && said \"doesn't match its signed checksum\" && [[ ! -e $APP && ! -e $H/.local/bin/tmux-revive ]]"
bad; rm "$B/SHA256SUMS.sig"; ssh-keygen -q -Y sign -f "$T/other" -n tmux-revive-release "$B/SHA256SUMS"
ghinst GH_DOWN=1 GH_API_SRC="$T/bad"
check "and so is a SHA256SUMS signed by another key" "((rc != 0)) && api_used && said 'NOT signed by the tmux-revive release key' && [[ ! -e $APP ]]"
fresh; rm -f "$T/gh.log" "$T/sleep.log" "$T/gh"/n.*
inst env -u REVIVE_RELEASE_BASE PATH="$T/ghw:$T/ib:$T/nocurl" GH_DOWN=1 sh "$T/repo/install.sh" --no-config; rc=$?
check "with wget and no curl, the same: through the API, and it installs" "((rc == 0)) && installed 1.1.0 && api_used"
ghinst GH_DOWN=1 REVIVE_RELEASE_BASE=https://example.com/rel
check "a release base of your own never falls back to GitHub's API" "((rc != 0)) && ! grep -q api.github.com $T/gh.log"
ghinst GH_DOWN=1 REVIVE_VERSION=9.9.9
check "a release that isn't there at all is still refused, by name" "((rc != 0)) && said 'no release v9.9.9' && [[ ! -e $APP ]]"

# Following main: a stand-in curl answers GitHub's API with a commit and serves this
# repo's tarball and installer, so the unsigned path runs offline.
echo "follow main"
mkdir -p "$T/fc"
git -C "$T/repo" archive --format=tar.gz --prefix=tmux-revive-main/ -o "$T/main.tgz" HEAD
cat >"$T/fc/curl" <<EOF
#!/bin/sh
url="" o=""
while [ \$# -gt 0 ]; do case \$1 in https://*) url=\$1 ;; -o) o=\$2; shift ;; esac; shift; done
echo "\$url" >>"$T/curl.log"
case \$url in
https://api.github.com/repos/*/commits/main) printf %s $REPO_SHA ;;
https://codeload.github.com/*/tar.gz/$REPO_SHA) cp "$T/main.tgz" "\$o" ;;
https://raw.githubusercontent.com/*/$REPO_SHA/install.sh) cp "$T/repo/install.sh" "\$o" ;;
*) exit 22 ;;
esac
EOF
chmod +x "$T/fc/curl"
fresh
inst env REVIVE_REF=main PATH="$T/fc:$T/ib:$PATH" sh "$T/repo/install.sh" --no-config; rc=$?
check "REVIVE_REF=main still installs main, by commit" \
	"((rc == 0)) && installed 1.0.0 && grep -qx 'https://codeload.github.com/odysseyalive/tmux-revive/tar.gz/$REPO_SHA' $T/curl.log"
check "and records it as unsigned" "grep -qxF 'main at commit $REPO_SHA (not signed)' $APP/INSTALLED"
check "and checks no signature" "! said 'signed by the release key'"
inst env REVIVE_VERSION=1.1.0 sh "$T/repo/install.sh" --no-config
: >"$T/curl.log"
inst env PATH="$T/fc:$T/ib:$PATH" "$H/.local/bin/tmux-revive" update --main --no-config; rc=$?
check "update --main follows main again, from and to shown" \
	"((rc == 0)) && said 'updating from 1.1.0 to main (not signed)' && said '1.1.0 -> 1.0.0, commit $REPO_SHA (not signed)' && grep -q 'raw.githubusercontent.com/.*/$REPO_SHA/install.sh' $T/curl.log"

# Where ssh-keygen can't check a signature (EL8's OpenSSH 8.0 has no -Y verify), the terminal
# is asked whether to follow main instead; a yes is REVIVE_REF=main. The latest release is
# 1.1.0 and main is 1.0.0, so what got installed says which one it was.
echo "no way to check a signature: main, if asked for"
Q="Install from main instead? It isn't signed and trusts only HTTPS and GitHub. [y/N]"
offer() { # offer PATH VAR=VALUE...: a fresh install with the stand-in curl first on PATH
	local p=$1
	shift
	fresh; : >"$T/curl.log"
	inst env PATH="$T/fc:$p" "$@" sh "$T/repo/install.sh" --no-config; rc=$?
}
as_main() { # installed from main, as REVIVE_REF=main does, and nothing signed checked
	((rc == 0)) && installed 1.0.0 && grep -qxF "main at commit $REPO_SHA (not signed)" "$APP/INSTALLED" &&
		grep -qx "https://codeload.github.com/odysseyalive/tmux-revive/tar.gz/$REPO_SHA" "$T/curl.log" && ! said 'signed by the release key'
}
offer "$T/old:$T/ib:$PATH" REVIVE_TTY="$T/tty-yes"
check "an ssh-keygen without -Y verify: says why, then asks" "said 'too old to check signatures' && said \"\$Q\""
check "and a yes installs main, as REVIVE_REF=main does" "as_main"
offer "$T/ib:$T/nossh" REVIVE_TTY="$T/tty-yes"
check "no ssh-keygen: asks, and a yes installs main" "said 'needs ssh-keygen' && said \"\$Q\" && as_main"
offer "$T/old:$T/ib:$PATH" REVIVE_TTY="$T/tty-no"
check "a no: stops with how to follow main, nothing installed" \
	"((rc == 1)) && said \"\$Q\" && said 'REVIVE_REF=main sh' && said 'tmux-revive update --main' && [[ ! -e $APP && ! -s $T/curl.log ]]"
check "and says why once" "(( \$(grep -c 'too old to check signatures' $T/out) == 1 ))"
offer "$T/old:$T/ib:$PATH" REVIVE_TTY="$T/no-such-tty"
check "no terminal: stops the same, nothing asked" \
	"((rc == 1)) && said 'too old to check signatures' && said 'REVIVE_REF=main sh' && ! said 'Install from main' && [[ ! -e $APP && ! -s $T/curl.log ]]"
offer "$T/old:$T/ib:$PATH" REVIVE_TTY="$T/tty-yes" REVIVE_VERSION=1.1.0
check "a version asked for by name isn't main: not asked, stops" \
	"((rc == 1)) && said 'too old to check signatures' && ! said 'Install from main' && [[ ! -e $APP && ! -s $T/curl.log ]]"
bad; rm "$B/SHA256SUMS.sig"; ssh-keygen -q -Y sign -f "$T/other" -n tmux-revive-release "$B/SHA256SUMS"
offer "$T/ib:$PATH" REVIVE_TTY="$T/tty-yes" REVIVE_RELEASE_BASE="$T/bad"
check "a signature that doesn't check out: refused, main never offered" \
	"((rc != 0)) && said 'NOT signed by the tmux-revive release key' && ! said 'Install from main' && [[ ! -e $APP && ! -s $T/curl.log ]]"
# tmux-revive update asks the same, and a yes is update --main: main's installer, fetched,
# not the installed copy. 1.1.0 is installed first each time, so 1.1.0 kept means nothing was.
up() { # up PATH VAR=VALUE... [-- UPDATE-ARGS...]: tmux-revive update from 1.1.0
	local p=$1 a=()
	shift
	while (($#)) && [[ $1 != -- ]]; do a+=("$1"); shift; done
	(($#)) && shift
	fresh
	inst env REVIVE_VERSION=1.1.0 sh "$T/repo/install.sh" --no-config
	: >"$T/curl.log"
	rm -rf "$T/tmpd"; mkdir -p "$T/tmpd" # update's own temp files, to see none are left
	inst env PATH="$T/fc:$p" TMPDIR="$T/tmpd" "${a[@]}" "$H/.local/bin/tmux-revive" update "$@" --no-config; rc=$?
}
main_inst() { # updated as update --main does: main's installer fetched, the app at main's commit
	((rc == 0)) && installed 1.0.0 && grep -qxF "commit $REPO_SHA (not signed)" "$APP/INSTALLED" &&
		grep -q "raw.githubusercontent.com/.*/$REPO_SHA/install.sh" "$T/curl.log" &&
		grep -qx "https://codeload.github.com/odysseyalive/tmux-revive/tar.gz/$REPO_SHA" "$T/curl.log" && ! said 'signed by the release key'
}
up "$T/old:$T/ib:$PATH" REVIVE_TTY="$T/tty-yes"
check "update without -Y verify: says why, then asks" "said 'too old to check signatures' && said \"\$Q\""
check "and a yes updates from main, with main's installer, as update --main does" \
	"main_inst && said '1.1.0 -> 1.0.0, commit $REPO_SHA (not signed)'"
check "and leaves no file of the answer behind" "[[ -z \$(ls -A $T/tmpd) ]]"
# Nothing remembered: the same home, updated again, after that yes and then after a no, is asked again.
again() { inst env PATH="$T/fc:$T/old:$T/ib:$PATH" REVIVE_TTY="$T/tty-no" "$H/.local/bin/tmux-revive" update --no-config; rc=$?; }
again
check "and asks again the next time: nothing remembered" "((rc == 1)) && said \"\$Q\" && installed 1.0.0"
again
check "and again after a no" "((rc == 1)) && said \"\$Q\" && installed 1.0.0"
up "$T/ib:$T/nossh" REVIVE_TTY="$T/tty-yes"
check "update with no ssh-keygen: asks, and a yes updates from main" "said 'needs ssh-keygen' && said \"\$Q\" && main_inst"
up "$T/old:$T/ib:$PATH" REVIVE_TTY="$T/tty-no"
check "update, a no: stops with how to follow main, 1.1.0 kept" \
	"((rc == 1)) && said \"\$Q\" && said 'REVIVE_REF=main sh' && said 'tmux-revive update --main' && installed 1.1.0 && [[ ! -s $T/curl.log ]]"
up "$T/old:$T/ib:$PATH" REVIVE_TTY="$T/no-such-tty"
check "update, no terminal: stops the same, nothing asked, 1.1.0 kept" \
	"((rc == 1)) && said 'too old to check signatures' && said 'tmux-revive update --main' && ! said 'Install from main' && installed 1.1.0 && [[ ! -s $T/curl.log ]]"
up "$T/old:$T/ib:$PATH" REVIVE_TTY="$T/tty-yes" -- --version 1.0.0
check "update --version: not asked, stops, 1.1.0 kept" \
	"((rc == 1)) && said 'too old to check signatures' && ! said 'Install from main' && installed 1.1.0 && [[ ! -s $T/curl.log ]]"
up "$T/ib:$PATH" REVIVE_TTY="$T/tty-yes" REVIVE_RELEASE_BASE="$T/bad"
check "update, a signature that doesn't check out: refused, main never offered, 1.1.0 kept" \
	"((rc != 0)) && said 'NOT signed by the tmux-revive release key' && ! said 'Install from main' && installed 1.1.0 && [[ ! -s $T/curl.log ]]"
# As root (in a user namespace, a fresh /usr/local), the same yes installs main the same way.
if unshare -rm sh -c 'mount -t tmpfs t /usr/local' 2>/dev/null; then
	fresh; : >"$T/curl.log"
	inst env PATH="$T/fc:$T/old:$T/ib:$PATH" REVIVE_TTY="$T/tty-yes" \
		unshare -rm sh -c 'mount -t tmpfs t /usr/local || exit 99; [ "$(id -u)" = 0 ] || exit 98; sh "$0" --no-config' "$T/repo/install.sh"; rc=$?
	check "as root: asks, and a yes installs main" "said \"\$Q\" && as_main"
	# and root's tmux-revive update, from 1.1.0, asks the same and a yes updates from main.
	fresh; : >"$T/curl.log"
	inst env PATH="$T/fc:$T/old:$T/ib:$PATH" REVIVE_TTY="$T/tty-yes" \
		unshare -rm sh -c 'mount -t tmpfs t /usr/local || exit 99; [ "$(id -u)" = 0 ] || exit 98
			REVIVE_VERSION=1.1.0 PATH="${PATH#*:*:}" sh "$0" --no-config >/dev/null 2>&1 || exit 97
			exec "$HOME/.local/bin/tmux-revive" update --no-config' "$T/repo/install.sh"; rc=$?
	check "as root: update asks, and a yes updates from main" "said \"\$Q\" && main_inst"
else
	echo "  skipped: the root case (no user namespaces here)"
fi

echo "$pass passed, $fail failed"
((fail == 0))

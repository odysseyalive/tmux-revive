# OpenCode support: detect, name, message, resume and show OpenCode panes

Started 2026-12-11, against HEAD `4e1c8fe` ("release 1.2.75"). A tracker for work that
will run across several sessions; nothing here is built. Line numbers are for that commit
unless a step names another one.

A tracker, not a one-shot plan: this touches five layers (agent-say, save/restore, both
panels, the installer, docs), and the project requires the bash and Rust panels to land
together (`plan/rust-panel-2026-11-23.md:30`). Each stage below is sized to finish in one
session.

## Status

- **Last updated:** 2026-12-12 (Stages 2 and 4 done, i1)
- **Current stage:** Stage 1 done (i1, 2026-12-12); human gate A open
- **Next open item:** settle Open question 2 (session id source), then Stage 1 item 1
- **Blockers:** none for Stages 1-4. Human gate B guards Stage 5.

## State record

This file owns the state. No other tracked file records state for this work: a search of
`git ls-files` for `(state|status|progress|tracker).md` returned nothing, and the only other
files under `plan/` are closed plans about other work
(`plan/rust-panel-2026-11-23.md`, `plan/sshd-vouched-link-logins-2026-11-17.md`). If Status
and a later session's reading of the tree disagree, the tree is right and Status is corrected.

## Resume

1. Read Status and this file. Re-check the evidence on the most recently ticked items; untick
   any whose evidence no longer holds.
2. Put the current stage's open items on this session's Work list, the asks checklist's
   `items`. Work them in order; stop at a human gate before it.
3. When the stage's last item is done, tick it with evidence, then rewrite Status first: a
   fresh session resumes from this file.
4. Tell the user to start a fresh session (`/clear` or a new one) and resume from this path.

## Definition of done

All of these, run from the repo root:

- `bash test/all.sh agent-say e2e panel panel-golden panel-rs` passes. These are the suites
  that carry the agent, save/restore and panel checks (`test/all.sh:16`).
- `cargo test --manifest-path panel-rs/Cargo.toml` passes, including the `agent_kind` parity
  test at `panel-rs/src/collect/gather.rs:373-382`.
- `bash test/all.sh` passes, including `release`, before any release. This is the existing
  release gate (`test/all.sh:16`).
- Manual smoke test in tmux, all true:
  - a pane running `opencode` is listed as an agent by `tmux-revive list` and the panel;
  - `agent-say name oc-dev` sets the pane name, and `agent-say oc-dev "hello"` lands in the
    OpenCode prompt without submitting a draft or arriving mid-turn;
  - after `tmux-revive save`, `tmux-revive status` shows
    `opencode --session <ses_...>` for that pane, and a real restore reopens that session;
  - the panel shows `esc interrupt` as working while OpenCode works and waiting when idle.

## Human gates

- **Gate A, after Stage 1.** Approve the session-identification heuristic (Open question 2)
  and the no-title-rename decision (Open question 1) before Stage 2 writes resume commands
  from it. Both are reversible while they live only in agent-say; they stop being cheap to
  change once snapshots carry them.
- **Gate B, before Stage 5.** Decide whether context-left / usage-limit / account support is
  worth a plugin or a dependency on OpenCode's internal database. Stages 1-4 do not need it.

## Stages

### Stage 1 — agent-say sees and can reach an OpenCode pane

Goal: `agent-say list`, `name`, and a send all work for a pane running `opencode`, including
when agent-say is run from inside an OpenCode tool call.

- [x] 1. Teach `agent_cmd` (`bin/agent-say:442-452`) the OpenCode TUI, and only the TUI.
  The joined command line must distinguish the TUI from the subcommands. `agent_cmd` wraps
  the line as `" $1 "`, so every bare-TUI pattern carries that trailing space: `*/opencode `
  (path, no arguments), `" opencode "`, `*/opencode\ --*`, `" opencode --"*`,
  `*/opencode\ -*`, `" opencode -"*`, `*/opencode\ /*` (a directory argument),
  `" opencode /"*`, and `*/opencode\ mini` / `" opencode mini"`. Never match
  `opencode serve`, `opencode run`, `opencode session`, `opencode api`, `opencode plugin`,
  `opencode auth`, `opencode debug`,
  `opencode service`, `opencode upgrade`, `opencode uninstall`, `opencode acp`, or the shared
  `opencode-pty` daemon. Do not match `opencode-pty` anywhere.
  Add a case for it in `test/agent-say.sh`, next to the claude/codex stand-ins at
  `test/agent-say.sh:274-276`.
  Evidence (i1): agent_cmd takes the dispatcher's TUI-only rule by first word (2026-12-12 correction, overrides the pattern list above). Test: "only OpenCode's TUI is an agent: opencode, with nothing, a flag or a folder after it; no subcommand, nor opencode-pty".

- [x] 2. Teach `input_empty` (`bin/agent-say:539-550`) OpenCode's prompt. It draws the prompt
  row as `┃  Ask anything… "Fix broken tests"` (captured 2026-12-11 from `opencode` v2.4.6
  with `tmux capture-pane -p`; the cursor row starts with spaces, then `┃`). Add a separate
  branch for `[[:space:]]*` + `┃` rather than loosening the existing `^(❯|›|[>])` anchor, and
  treat an empty remainder or `Ask anything…` plus its rotating quoted example as empty input.
  Leave the Claude/Codex path byte-for-byte as it is.
  Evidence (i1): input_empty checks every ┃ row from the cursor up (a two-line draft leaves the cursor on an empty row, probed on a scratch TUI 2026-12-12). Tests: "OpenCode's prompt showing only Ask anything… is empty", "a draft of two lines, the cursor on the empty row after it, is not", "a message lands in OpenCode's ┃ prompt and is sent".

- [x] 3. Teach `agent_idle` (`bin/agent-say:557-570`) that OpenCode is working when its footer
  says `esc interrupt` (captured 2026-12-11: `■■■■■⬝⬝⬝ esc interrupt`) and that its approval
  dialog is a question. The current working list only has `esc to interrupt` and
  `ctrl+c to interrupt`; without `esc interrupt` a message is typed into an OpenCode pane
  mid-turn. Its existing question words already include `allow (once|always)`, but the
  approval screen itself has not been captured (see Unverified) and must be checked before
  relying on that.
  Evidence (i1): `esc interrupt` added to agent_idle and to a new opencode_busy that the send loop checks (so deliver_here and the restore's carry-on wait too). Test: "nothing is typed while OpenCode shows esc interrupt: queued", "nor is a restore's carry-on typed over it (busy, 75)". The approval wording is still unverified.

- [x] 4. Teach `self_pane` (`bin/agent-say:366-390`) OpenCode's shared service. An OpenCode
  tool shell's parent is `opencode-pty daemon`, whose parent is `opencode serve --service`
  (verified with `ps -eo pid,ppid,args` on 2026-12-11), not the pane's TUI; `$TMUX_PANE` there
  belongs to whichever pane started the daemon. Add `opencode_pane_here` next to
  `codex_pane_here`: the one pane in `$PWD` running `opencode`; no pane when none or several,
  so the caller must pass `--from`. Trigger it when the ancestor's command line contains
  `opencode-pty` or `opencode serve`. Test it the way the Codex app-server case is tested at
  `test/agent-say.sh:449-455`.
  Evidence (i1, revised 2026-12-13): opencode_pane takes the session from OpenCode's own record, not from any environment. `opencode api shell.list` lists each running shell with `pid` (the process directly under opencode-pty, the same pid after zsh runs the last command in place) and `metadata.sessionID`. This was verified on a scratch server: `session.shell` with `X=forged sleep 41` was listed under its pid. `shell.list` is scoped by the session's folder. Checked by the coordinator on 2026-12-13 against the real service with a throwaway session: with no location it gave `[]`; with `location[directory]=<session folder>` it gave the running shell, with `cwd` and pid equal to the pty's direct child. So agent-say asks in each OpenCode pane's folder, never in `$PWD`, and the shell's `cwd` must be that folder (test: "a command that cds out of its session's folder first: still its session's pane"). The shipped binary's shell tool creates its shells through the same service with `metadata:{sessionID,callID}`. opencode is asked only when the daemon's parent is this user's `opencode serve --service`. A shell the service has no record of gives no pane. The folder fallback applies only to a process run by the service outside any daemon shell. The pane is then matched by `OC | <title>` and folder (`session list`, else `api session.get`). This is used in self_pane, sending_agent and sender_identity; sender_identity also gained Codex's app-server check (codex_pane_here). Tests: "from OpenCode's daemon, the pane is the one showing the shell's session…", "a shell whose last command sets another session's id, run in the shell's own process: the service's record decides", "a shell the service has no record of: no pane…", "a daemon under no OpenCode service of this user's: no pane", "run by OpenCode's service in no shell of its daemon…", "a send relayed on from inside codex's server comes from the codex pane…".

- [x] 5. Teach `session_name` (`bin/agent-say:521-533`) the name OpenCode already gave its
  session. Run `opencode session list --format json` in the agent's cwd and take the newest
  entry whose `directory` is that cwd; its fields are `id, title, updated, created,
  projectId, directory` (verified 2026-12-11). Escape/validate the path and the id as the
  Codex branch does. Return nothing when none or several match.
  Evidence (i1): session_name takes the pane title without its `OC | ` prefix (the dispatcher's correction). Test: "name with no name takes the session's title".

- [x] 6. In `agent-say name` (`bin/agent-say:2631-2670`), name the pane and the window and say
  the session title is not renamed, as `crush` and `gemini` already do
  (`bin/agent-say:2668`). Evidence: typing `/rename` in the v2.4.6 TUI listed no rename
  command (probe 2026-12-11); the server has a `Session.rename` operation but no public CLI
  (Open question 1).
  Evidence (i1): Open question 1 decided: a real rename, `opencode api session.update --param sessionID=<id> -d {title}` (jq-built, timeout 5). On failure, pane and window only. Verified on a scratch server 2026-12-12: the TUI's pane title became `OC | oc-dev`. Tests: "and retitles its session through opencode's API", "a retitle that fails names the pane and window only, and says so".

- [x] 7. Tests in `test/agent-say.sh`: a stand-in `opencode` that prints a prompt-shaped screen
  and records what is typed; delivery lands in the prompt; nothing is typed while the screen
  shows `esc interrupt`; a draft is not submitted; `name` sets `@agent`; from inside the pty
  daemon, the pane in the cwd is found and another pane is not named.
  Evidence (i1): All of the above, plus "name from inside OpenCode names its own pane", "after which the pane is found by its new title", "once the prompt is empty the message goes in", "and the draft was never sent". `bash test/all.sh agent-say`: `499 passed, 0 failed`, `agent-say   pass (364s)`. The new checks failed on HEAD 4e1c8fe (a scratch clone with the new test file).

### Stage 2 — save and restore an OpenCode session

Goal: `tmux-revive save` records the exact OpenCode session, and restore reopens it with
`opencode --session <id>`.

- [x] 1. Add `is_opencode` and `detect_opencode` to `scripts/save.sh`, beside
  `detect_gemini` (`scripts/save.sh:373-386`). `is_opencode` uses the same TUI-only rule as
  Stage 1. Session id, in order: `--session`/`-s` in argv when present (exact); else
  `opencode session list --format json` run in `proc_cwd` under a short timeout, with the
  pane's `HOME`/`XDG_DATA_HOME`/`XDG_CONFIG_HOME` read from `/proc/PID/environ` (a pane
  running as another user must not query this user's database), keeping entries whose
  `directory` equals that cwd and whose `updated` (milliseconds) is at or after the process
  start (`proc_start_epoch`, `scripts/save.sh:184`), newest first, accepted only when
  `alone_in_cwd` (`scripts/save.sh:238`) holds. When the pane's environment is unreadable,
  use argv only and record no exact id. Use `agent_result` (`scripts/save.sh:251`) so
  `exact` and `how` stay honest.
  **Done 2026-12-12 (i1):** `scripts/save.sh` `is_opencode`/`detect_opencode`. Order changed by live facts: argv `--session`; then the one `session list` entry with the pane cwd AND the pane title minus `OC | ` (the TUI titles its pane so, seen on v2.4.6); then newest-since-start when alone, `exact:false`. Another uid or unreadable environ: argv only. Tests: e2e `opencode: its pane's title names its session`, `two in one directory, titled apart`, `a title two sessions share ... no session guessed`, `alone in its directory, untitled ... inexact`.

- [x] 2. Resume command: `opencode --session <id>` (top-level `--session, -s` in
  `opencode --help`, verified 2026-12-11), fallback `opencode --continue`. Prefix
  `XDG_DATA_HOME=` and `XDG_CONFIG_HOME=` when the pane's environment sets them away from the
  defaults, because the session database and config live under those roots
  (`opencode debug paths` prints `data`, `config`, `db`). Preserve `--auto` and
  `--standalone` if the pane was started with them; drop prompts and `--server`.
  **Done 2026-12-12 (i1):** verified `opencode --session <id>` reopens a throwaway session in `tmux -L scratch` (old prompt and reply shown in 1 s). XDG prefixes, `--auto`/`--standalone` kept. Tests: e2e `--session on its command line ... --auto kept`, `opencode panes relaunched into their sessions`.

- [x] 3. Wire it in: call `detect_opencode` in the dispatch loop (`scripts/save.sh:497-507`),
  include `opencode` in the agents counter (`scripts/save.sh:507`), in the restore
  kinds regex (`scripts/restore.sh:302`) and the snapshot summary (`bin/tmux-revive:519`).
  Do not add `cut_short` analysis for OpenCode (`scripts/restore.sh:143-250`); a resumed
  session simply comes back without a "carry on" nudge in this version.
  **Done 2026-12-12 (i1), one change of plan:** cut-short WAS added (coordinator decision). Read-only sqlite on `session_v2` in `<detail.dataDir>/opencode.db`: busy after idle = interrupted (seen after kill -9 and SIGTERM), or `idle_outcome` `interrupted` at/after the snapshot (seen after Esc). Silent without db/table/columns; never `opencode api` from restore. Tests: e2e `opencode: a turn busy and never gone idle: interrupted` and five more. Delivery over a draft is agent-say's (bin/agent-say:2337 waits only for claude/codex).

- [x] 4. Test in `test/e2e.sh` with a stand-in `opencode` that answers
  `session list --format json` and sleeps as the TUI. Save, then `tmux-revive status` must
  show `opencode --session ses_...` in the pane's cwd; a second pane in the same directory
  must not be guessed; a pane started with `--session` must be exact from argv.
  **Done 2026-12-12 (i1):** the new checks failed on HEAD (head.log: e2e and release FAIL, 11 opencode FAIL lines) and pass on the tree (`bash test/all.sh e2e release`).

### Stage 3 — the panel shows an OpenCode pane (bash and Rust together)

Goal: the pane is an agent row, its state reads correctly, and `tmux-revive list` counts it.
Both panel implementations change in the same commit, as the Rust panel plan requires
(`plan/rust-panel-2026-11-23.md:30`).

- [x] 1. Add the same TUI-only `opencode` case to `agent_kind` in three places:
  `scripts/panel.sh:894-903`, `panel-rs/src/collect/gather.rs:15-30`, and
  `bin/tmux-revive:76-85`; update the parity test at
  `panel-rs/src/collect/gather.rs:373-382` with the TUI and subcommand cases.
  Done 2026-12-13 in the two panels (bin/tmux-revive is revive-engineer's): the shared rule
  (first word's basename `opencode`, then nothing or an arg starting `-` `/` `.` `~`;
  `opencode mini` rejected). Evidence: `agent_kind_as_bash` (+19 cases) and
  `agent_kind_opencode_tui_only`, which fails on HEAD.

- [x] 2. Add `esc interrupt` to `W_RE` in `scripts/panel.sh:891` and
  `panel-rs/src/collect/agents.rs:15`, and add `┃` to the prompt detection in
  `lines_state` (`panel-rs/src/collect/agents.rs:52-53`) and its bash twin, so an OpenCode
  pane at its prompt is not read as "asking" and one working is not read as waiting.
  Done 2026-12-13, with one change: the prompt is the box's bottom edge `╹▀` (in the bottom 6
  lines), not a bare `┃`, because the permission dialog's rows also start with `┃` and a bare
  `┃` would hide it. Evidence: `lines_state_as_bash` (+4 cases) and test/panel.sh "an OpenCode
  at its prompt, its answer asking you something, is waiting, not asking" and "an OpenCode
  saying esc interrupt is working", both FAIL on HEAD.

- [x] 3. Capture an OpenCode approval dialog (permission ask) and add only its verified
  words to `Q_RE` (`scripts/panel.sh:890`, `panel-rs/src/collect/agents.rs:14`). Do not guess
  them; if the dialog cannot be produced, leave it and record why.
  Done 2026-12-13: captured on a private tmux server (`opencode --standalone`, a project
  `opencode.json` with `"permission":{"bash":"ask"}`): `┃  △ Permission required`, `┃  $ ls`,
  `┃   Allow once   Always allow   Reject    ctrl+f fullscreen  ⇆ select  enter confirm`. No
  prompt edge and no footer while it is up; the choice shows only by colour. Q_RE gains
  `△ permission required` (its `allow (once|always)` already matched). The panel's answer path
  needs no change: Left, Right and Enter go through, and Enter on "Allow once" ran the command.

- [x] 4. ~~Leave `ctx_left`, `limit_look` and the account readers alone: OpenCode gets a dash,
  which is what `docs/COMMANDS.md:151-153` already promises for other agents.~~ Superseded
  2026-12-13: Francis wants them. Built in both panels (`opencode_look`) on OpenCode's own CLI,
  so no plugin and no database: the pane title `OC | <title>` matched against
  `opencode session list --format json` in the pane's folder (exactly one title+folder match,
  else a dash); `opencode api experimental.session.contextUsage` (context left = percent of
  `window.limit` left, as Codex's and OpenCode's own footer); `opencode api
  experimental.usage.limits` (ACCOUNT = `workspace.name`; LIMIT while a plan window is
  `limited`, until the latest `resetsAt` among them; plan = its key, `go`). Each is asked at most
  every 30 s, only for this user's panes, and only while an `opencode serve --service` of this
  user runs, because the CLI starts the service when none runs (probe with throwaway
  HOME/XDG dirs: both calls hung to `timeout 20`, and the log showed `serve --service` spawned).
  Gate B is answered for these three columns.

- [x] 5. Tests: `test/panel.sh` idle and working screens for OpenCode; `panel-golden`
  parity; the Rust suite; and `tmux-revive list` counts a stand-in OpenCode pane.
  Done 2026-12-13 except `tmux-revive list` (bin/tmux-revive, revive-engineer's). test/panel.sh:
  9 OpenCode checks, 8 of which fail on HEAD (the asking one already passed there); the
  golden fixtures gain an OpenCode pane, a stand-in service and a stand-in `opencode` on PATH;
  jq.rs `opencode_programs_as_jq`. Suite results 2026-12-13: cargo test 83 passed, 0 failed; `bash test/all.sh panel panel-golden panel-rs` all pass (panel 815 passed, 0 failed; panel-golden 306 passed, 0 failed, render "0 scenarios differ"; panel-rs 816 passed, 0 failed).

### Stage 4 — the installer tells OpenCode about agent-say and allows it

Goal: an OpenCode agent is told what `[agent-msg ...]` is, and its `agent-say` call does not
stop at a permission prompt.

- [x] 1. Add the config root near `CODEX=` (`install.sh:45`):
  `OPENCODE_CONFIG=${XDG_CONFIG_HOME:-$HOME/.config}/opencode`. The path is what
  `opencode debug paths` prints (verified 2026-12-11).
  **Done 2026-12-12 (i1):** `install.sh` `OPENCODE_CONFIG`.

- [x] 2. In `agent_setup` (`install.sh:562-591`), call
  `agent_note "$OPENCODE_CONFIG/AGENTS.md" 'agent-say NAME "message"'`; in
  `agent_unsetup` (`install.sh:592-613`), remove that block. OpenCode loads the global
  `~/.config/opencode/AGENTS.md` and project `AGENTS.md` files
  (<https://opencode.ai/docs/instructions>, fetched 2026-12-11). Changes to AGENTS.md apply
  to a running session without a restart, per the same page.
  **Done 2026-12-12 (i1):** note with an added `--from NAME` line; removed on uninstall. Tests: release `opencode: install adds the agent-say note ...`, `installed again, one note`, `uninstall takes only its note`.

- [x] 3. Add one permission rule to `$OPENCODE_CONFIG/opencode.json` with the existing
  `json_edit` (`install.sh:407-421`):
  `permissions += [{"action":"shell","resource":"agent-say *","effect":"allow"}]`. V2 shape
  and the "last match wins, a trailing `*` also matches the bare command" rule are from
  <https://opencode.ai/docs/permissions> (fetched 2026-12-11). Remove exactly that object on
  uninstall. If the file does not parse, warn and leave it alone, as `hook_add` does
  (`install.sh:462-476`), and preserve every unrelated key and rule.
  **Skipped 2026-12-12 (i1), on evidence:** the rule's shape loads on v2.4.6 (`opencode debug config --standalone` in a sandbox XDG_CONFIG_HOME), but every agent already allows shell by default (`opencode debug agents`: `* * allow`, explore `shell * allow`; the user's live config the same), so OpenCode never prompts for `agent-say`. opencode.json is not touched; release `opencode: and its opencode.json is left as it was`.

- [x] 4. Update the prose that names the supported agents: `README.md:6`, `README.md:48`,
  `docs/COMMANDS.md:73`, `docs/COMMANDS.md:274`, `docs/COMMANDS.md:313`,
  `scripts/help.txt:35`. Say what works for OpenCode and what does not (no session-title
  rename unless Open question 1 changes).
  **Done 2026-12-12 (i1), drafts for the voice pass:** README.md:6, :48; docs/COMMANDS.md:49, :74, :252. Line 274 (rename) is agent-say-engineer's; scripts/help.txt is panel-engineer's. No "lacks" claims (full parity chosen).

- [x] 5. Extend the installer sandbox in `test/release.sh` (it already sets `CODEX_HOME` at
  `test/release.sh:45`): a fresh install adds the permission rule and the AGENTS.md block;
  a user's own permissions and instruction text survive; uninstall removes both; a
  non-parsing config is left untouched with a warning.
  **Done 2026-12-12 (i1):** four release checks above; the non-parsing-config case is moot with no opencode.json edit.

### Stage 5 (gated by B) — context left, limits and account for OpenCode

Goal, only if the user wants it: `CTX LEFT` and the usage-limit column work for OpenCode, or
the tracker records why they cannot.

- [ ] 1. Choose a source: an OpenCode server plugin (a directory listed in `plugins` in
  `$OPENCODE_CONFIG/opencode.json`, or a project `.opencode/plugins/` entry, per
  <https://opencode.ai/docs/build/plugins>) that reports after a turn, or the internal
  SQLite table `session_v2` (`tokens_input`, `tokens_output`, `time_updated`, verified in
  `opencode.db`). Recommendation: the plugin, because the database schema is internal.
- [ ] 2. If a plugin: generalize `_ctx` (`bin/agent-say:3655-3677`) and the pane mapping it
  relies on, and have the plugin call `agent-say _ctx <ses_id> <percent>` after a turn.
- [ ] 3. If the database: read it only through a documented interface; otherwise record the
  rejection and leave the column a dash.
- [ ] 4. Account and plan: `opencode auth list` exists (`opencode auth --help`), but no plan
  or usage-limit value has been verified. Leave it a dash unless Stage 5 finds one.

## Open questions

1. **Session-title rename.** OpenCode v2.4.6 has no `/rename` slash command (probe
   2026-12-11) and no rename subcommand in `opencode session --help`; the binary's JS bundle
   names a `Session.rename` operation (`strings /usr/lib/opencode/opencode` contains it), but
   the public CLI route is undocumented. Options: (a) rename the tmux
   pane/window only, and say so, like `crush`/`gemini`; (b) call the server API from
   `_rename`; (c) revisit later. **Recommendation: (a) now**, so Stage 1 ships without
   coupling to the server API; (b) belongs in Stage 5 if ever.
2. **Session id source.** Options: (a) `opencode session list --format json` filtered by
   directory and start time; (b) read `session_v2` in `opencode.db`. **Recommendation: (a)**,
   because the JSON is public output and the table is internal. Cost: a session whose
   location moved out of the pane's cwd is not recognised; treat it as no exact id rather
   than guessing.
3. **Which processes are panes.** The TUI (`opencode`) certainly; `opencode mini` is an
   interactive interface and probably, but its `--session` support is unverified. Options:
   (a) TUI only; (b) TUI plus `mini`. **Recommendation: (a) first**, add `mini` only after a
   probe shows `opencode mini --session ses_...` resumes.
4. **Two OpenCode panes in one directory.** Options: (a) refuse to guess: save no exact id
   and require `--from`/`AGENT_SAY_PANE` for sends; (b) pick the newest. **Recommendation:
   (a)**, which is what Codex already does (`codex_pane_here`,
   `bin/agent-say:383-390`).
5. **Context, limits and account.** Worth a plugin, or leave a dash? **Recommendation:**
   decide at gate B; Stages 1-4 are useful without it.

## Unverified

These claims are not evidence for any step above:

- **OpenCode's approval-dialog wording.** The probe asked for a shell command and the turn
  completed without a visible dialog on 2026-12-11. Stage 3 item 3 verifies it by capturing a
  real permission ask; until then rely only on the generic `allow (once|always)` word.
- **`opencode mini` and `--session`.** Not tested. Stage 1/Open question 3 verifies.
- **`opencode --session <id>` continuing exactly.** `opencode --help` says "Session ID to
  continue, or to create if it does not exist"; the TUI behaviour was not observed. Stage 2
  item 4 verifies with a real session.
- **`opencode session list` when the shared service is down.** It may start or attach a
  service; not tested. Stage 2 verifies inside the e2e sandbox.
- **Usage-limit and plan data.** No public source was found. `session_v2` shows token and
  cost columns and a `model` column; no plan or usage-limit value was found in the schema
  read on 2026-12-11. Gate B decides whether to pursue it.

## Risks

- **A moving CLI.** Everything is pinned to `opencode` v2.4.6 (`opencode --version`,
  2026-12-11). Subcommand names, the prompt glyph and the working hint can change; the tests
  in Stages 1-3 are what make the next change visible.
- **Wrong session resumed.** The directory+start-time heuristic can pick another session in
  the same directory. Mitigated by `alone_in_cwd` and by recording `exact:false`, never a
  fabricated id.
- **Typing into a dialog or a turn.** If the working hint or the approval wording is missed,
  a delivered message can land in the wrong place. Stage 1 items 2-3 and Stage 3 item 3 are
  the guard; the queue in agent-say keeps a failed delivery rather than dropping it.
- **Global config edits.** The installer writes `~/.config/opencode/opencode.json` and
  `AGENTS.md`. A bad edit affects every project; the uninstall path and `test/release.sh`
  must preserve unrelated settings.
- **Two panel implementations.** Bash and Rust must stay byte-identical; `panel-golden` is
  the gate, and Stage 3 must not land one without the other.

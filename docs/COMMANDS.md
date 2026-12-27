# tmux-revive reference

Everything tmux-revive and `agent-say` can do, all in one place. For the quick
start, see the [README](../README.md).

## Contents

- [Install](#install)
- [Everyday use](#everyday-use)
- [tmux-revive commands](#tmux-revive-commands)
- [Control panel](#control-panel)
- [agent-say: agents talking to each other](#agent-say-agents-talking-to-each-other)
- [Linking computers](#linking-computers)
- [Settings](#settings)
- [Environment variables](#environment-variables)
- [Releases and signing](#releases-and-signing)
- [Uninstall](#uninstall)
- [Troubleshooting](#troubleshooting)

## Install

On Linux, macOS or WSL:

```sh
curl -fsSL https://raw.githubusercontent.com/odysseyalive/tmux-revive/main/install.sh | sh
```

On Windows, in PowerShell (it installs into WSL, since tmux has no native Windows
build):

```powershell
irm https://raw.githubusercontent.com/odysseyalive/tmux-revive/main/install.ps1 | iex
```

If tmux is already running, it's protected from now on. The installer backs up
every file before it touches it, and `tmux-revive uninstall` undoes all of it.

tmux-revive needs tmux 3.2 or newer. The installer checks for it before it
downloads anything. If tmux is missing or too old, it stops and prints the
command that installs tmux on your system, such as `sudo apt install tmux` on
Ubuntu or `brew install tmux` on macOS. Run that, then run the installer again.

Installer options go after `sh -s --`:

| Option | What it does |
|---|---|
| `--uninstall` | remove tmux-revive |
| `--purge` | uninstall and delete your saves too |
| `--no-config` | don't touch tmux.conf, shell rc files, or the settings for Claude Code, Codex, OpenCode or Pi |

For example:

```sh
curl -fsSL https://raw.githubusercontent.com/odysseyalive/tmux-revive/main/install.sh | sh -s -- --no-config
```

On Windows, set `$env:REVIVE_ARGS = "--uninstall"` before running the PowerShell line
to uninstall.

You can also load it from tmux.conf yourself:

```tmux
run-shell ~/.local/share/tmux-revive/revive.tmux
```

or with TPM: `set -g @plugin 'odysseyalive/tmux-revive'`.

## Everyday use

There's nothing new to learn. Work in tmux the way you always have, detach or
close the terminal, shut down, and when you come back, type `tmux`. Everything
reopens: sessions, windows, splits, the programs running in them, and your AI
agents in the exact conversation they were in. That covers Claude Code (Remote
Control link and all), Codex, OpenCode and Pi.

The installer adds a small `tmux` wrapper to your shell. A bare `tmux` outside
tmux, and `tmux attach`, go to `tmux-revive open`. Every other tmux command
passes straight through.

With one session, `tmux` attaches it. With several, it lists them first. Pick one
with the arrows or its number and press Enter, or press `n` for a new one. `x`
closes the highlighted session (Space marks several), and `a` closes all the
others and carries on in this one. A session with an agent running in it asks you
to type `yes`, since closing it ends that conversation.

It saves on its own when you detach or close something, every minute if
anything changed, and on Linux right before shutdown or sleep.

Want a clean slate? Close the panes, windows or sessions yourself. What you
close stays closed.

## tmux-revive commands

| Command | What it does |
|---|---|
| `tmux-revive` | start tmux, restore, and attach |
| `tmux-revive open [attach ARGS]` | the same, with a pick list when there are several sessions |
| `tmux-revive start` | start tmux and restore, without attaching |
| `tmux-revive save` | save right now |
| `tmux-revive restore [SNAPSHOT]` | restore the latest save, or a named one |
| `tmux-revive status [SNAPSHOT]` | what a restore would bring back right now |
| `tmux-revive panel` | the live control panel |
| `tmux-revive list` | every save, newest first |
| `tmux-revive log` | recent activity |
| `tmux-revive doctor` | check that everything is working |
| `tmux-revive update` | install the latest signed release (your saves are kept) |
| `tmux-revive update --version X` | install signed release X |
| `tmux-revive update --main` | follow `main` instead (not signed) |
| `tmux-revive version` | what's installed and where it came from |
| `tmux-revive uninstall [--purge]` | remove it (`--purge` also deletes your saves) |

Bring back an older save by using a name from `list`:

```sh
tmux-revive restore 20261106T192239
```

`update` shows the version it moves from and to, and checks the new release
against the key in the copy you already have. Going back to an older version is
allowed only with `--version`.

## Control panel

```sh
tmux-revive panel
```

Run it inside tmux. To open it with a key instead, see `@revive-panel-key` under
[Settings](#settings).

The panel is a small program that ships prebuilt with each release. If it won't
run on your computer, tmux-revive falls back to the shell version, which looks
and works the same. And if you'd rather use the shell version anyway, run
`REVIVE_PANEL_BASH=1 tmux-revive panel`.

Remember the old BBS screens? This is a live one for every pane. It shows
what's running in each, and whether each AI agent is working, waiting on you,
or stuck on a question before it can go on. CPU, memory and git status are
there too, along with recent agent messages, links and saves. Every time it
opens, one of five pieces of old-school ANSI art fills whatever space is left
over, sized to your pane.

Each pane is numbered the way tmux's status bar numbers it, window then pane:
`[3.1]` is pane 1 in window 3.

**USER** is the user working in the pane, and **VER** the tmux-revive that user
has, in yellow when it's older than yours. `[U]` means they don't have it yet.
A linked computer on tmux-revive 1.2.4 or older can't say who's working in its
panes, so all its rows show `[U]`. **U** updates it over ssh.

**CTX LEFT** shows how much of each agent's context window is still free. It goes
green, then yellow at 40%, then red at 15%. It reads Claude Code's and Codex's own
session records. An OpenCode started by `krull-opencode` is read from OpenCode's
database (this needs `sqlite3`), any other from OpenCode's background service while
one runs. Pi's footer gives the percentage used, so its remaining share is shown.
Other agents show a dash. Claude Code doesn't record its window size, so
the panel assumes a million tokens for models that have one and 200k otherwise. Set
`REVIVE_CLAUDE_WINDOW` to override it.

Claude Code also reports its own context left after each tool call and each turn,
through a hook the installer adds (more on that under agent-say below). The panel
trusts that report first, so CTX LEFT works even when the panel can't read the
session's files, like on a server where you link in as one user and the agents run
as root. A report older than 10 minutes is ignored (`REVIVE_CTX_TTL`, in seconds).

### Keys

| Key | What it does |
|---|---|
| Up / Down (`k` / `j`) | pick a pane (the list wraps around), or scroll the window you moved to |
| PgUp / PgDn, Home / End | a page at a time, or to the top or bottom |
| `J` / `K` | next window, or back: PANES, PEEK, MESSAGES, LINKS · SAVES |
| `0`-`9` | go to that window's first pane (`0` is window 10 when there's no window 0) |
| `O` | open the pane on this computer (a popup panel closes) |
| `M` | message the pane's agent, written in a box (Alt-Enter for a new line) |
| `N` | name the pane |
| `P` | show or hide a peek at its screen (offered on the peek's title) |
| Enter | answer the question the selected agent is asking, or open a folded computer |
| `f` | fold the selected pane's linked computer into one line |
| `B` | bridge a computer you ssh into, or (`U` on a linked one) unlink it |
| `U` | update tmux-revive here and on every linked computer at once. `I` on a line marked `[I]` copies the command to run there |
| `G` | grant access: agents on linked computers waiting to talk, and the ones you approved or declined |
| `A` | swap the artwork |
| `S` | save right now |
| `D` | detach tmux, after you say yes. Everything keeps running and comes back even after a reboot |
| `?` | the help page |
| `Q` | quit |

### Scrolling

When a window has more than fits, a scroll bar shows on its right edge. Press
**Shift-J** (shown as ⇧J) or **Shift-K** (⇧K) to move to that window (its title lights up, and
each key's hint is on the title of the window it goes to), then scroll it with the
arrows, PgUp and PgDn. In PANES the arrows still pick a pane, and the list
follows. If something that needs you is scrolled out of view, like a question or
an access request, the arrow on that side blinks yellow.

PANES takes about half the screen at most, and the peek takes the rest. It starts
hidden: only its title shows, with **[P]eek** to bring it up, for the selected pane
only. Select another and it hides again.

On a linked computer's pane, **f** folds that computer's panes into its heading
line, which still says how many need you. The arrows skip an open computer's
heading but stop on a folded one. Press **Enter** there to open it. Folds are
remembered for next time.

### Answering questions

When the selected agent is asking a question, the peek shows the question instead.
Press **Enter** to answer it right there. Your keys go to the agent as if you were
in its pane, typed answers included, until it has its answer or you press
**Esc** or **Ctrl-]**. Leaving sends the agent nothing: the question waits, with
anything you ticked, until you come back and submit it. On a free-form choice
("Type something"), **j** and **k** still move. Press **E**, or **Enter** while
it's empty, to write your answer in a box: **Enter** puts it in the choice
without sending it, **Alt-Enter** starts a new line, and **Esc** closes the box.
On a choice you have already answered, **E** reopens your answer so you can
change it. The box colours `/skill` commands,
`@` names, backtick code and links as you write; only the plain text is sent.
Then move on as usual. For a real chat with the agent, **O** takes you to its pane.

You don't need the panel open to hear about questions. When any agent starts
asking one, tmux shows a message naming the pane and rings the bell, once per
question. See `@revive-question-alert` and `@revive-question-bell` to turn these
off.

Same goes for long-running commands, like an `rsync`. If one runs a minute or more,
tmux lets you know when it's done. See `@revive-done-alert` and `@revive-done-after`.

### Linked computers in the panel

When a pane ssh's into another computer, the panel spots it and offers to link the
agents there. **B** links it, and **U** on its line there unlinks it. Linking is one yes or no. The
panel finds the key ssh uses for that computer (your known_hosts, or the ssh
connection you have open to it) and shows it, and pops up a box for the password
if the server takes one. If the key isn't in your known_hosts, you haven't
confirmed it yet, so No comes first. A link that stops working shows why in LINKS,
and **B** on it tries it once more. **B** on a working link links it again or
unlinks it, and on a link not yet on the link key (see Linking computers) it offers
**Use the link key**, which moves it there without unlinking. With two or more
computers linked, **Unlink all** unlinks every one and lists any it can't reach.
What needs you (a login, a link that stopped) comes first in **B**, under NEEDS YOU,
whichever row is selected. The server you selected in PANES comes next, in green.

Once linked, that computer's panes show up in the list too, grouped under its
name, with their USER and VER. **U** updates tmux-revive there over ssh, along
with this computer's, one try each. Another user's install there gets an `[I]`
with the command to run in their pane (see Several users in one tmux). **N** names one of its panes over ssh.

**O** is faded on its panes. Nothing there moves your focus, here or in tmux over
there, so a question on that computer can't pull you away from what you're doing.

## agent-say: agents talking to each other

`agent-say` lets an agent in one tmux pane send a message to an agent in another
pane, and the answer finds its way back on its own. It works across accounts, and
across AI tools like Claude Code, Codex, OpenCode and Pi.

First, give each pane a name. You only do this once. Press **N** in the panel,
or in Claude Code, type this into its prompt:

```
! agent-say name shop-dev
```

Pick a name that won't get mixed up with what the agents are talking about.
Send a message to `api` or `tests` and it reads like just another topic in
the conversation, and `claude` could be any Claude pane at all. The project
plus the pane's job, so `shop-dev` or `shop-review`, keeps things clear.

Then just ask your agent in plain words:

> Use agent-say to ask shop-review to review parser.py and tell you what breaks.

### Commands

| Command | What it does |
|---|---|
| `agent-say name [name]` | name this pane. It also renames the window and the agent's session in Claude Code, Codex, OpenCode or Pi. With no name, it uses the name the session already has |
| `agent-say list` | every pane and its name |
| `agent-say <to> <message...>` | send. `<to>` is a name, a `%pane-id`, or `name@ssh-host` |
| `agent-say <to> -` | send the message read from stdin |
| `agent-say show <id>` | one message, by the id its notice gave |
| `agent-say read [n] [name]` | the last n mailbox entries (default 20), optionally only those to `name` |
| `agent-say link [ssh-host]` | link to tmux on a computer you ssh into. No host: list your links |
| `agent-say unlink <ssh-host>` | stop that link |
| `agent-say intros` | introductions waiting, and the permissions you gave |
| `agent-say revoke <sender> <recipient>` | take back a permission (as `intros` shows it) |

`--from <label>`, before `<to>`, overrides the sender label.
`--why "short reason"`, before or just after `<to>`, says in one line why an agent is
writing. When its first message waits for your approval, the panel shows that line
over Approve and Deny. Without it, the panel shows the start of the message.

Read the last five messages:

```sh
agent-say read 5
```

Only a pane with an agent running in it gets typed into, and not while it's
scrolled back in copy mode. Every message is also written to the mailbox
(`~/.local/state/agent-say/mailbox.md`), so long text is read from there and
nothing gets lost.

A word of caution. Anything that can run `agent-say` can type into your
agents, so treat it the way you'd treat access to your terminal.

Claude Code has its own SendMessage and ListAgents, but they only reach Claude
sessions on the same computer, so left alone its agents never think to try
`agent-say`. The installer fixes that with a small hook in Claude Code's
`settings.json` (`~/.claude`, or `CLAUDE_CONFIG_DIR`, and root's too when
installed as root). When a Claude Code session starts in a tmux pane, the hook
tells it the pane's name, the `agent-say` commands, and that a first message to
another server waits for your OK in the panel. Outside tmux it says nothing.

The same hook also reports the session's context left after each tool call and
each turn, for the panel's CTX LEFT. And when another agent's message
starts a turn that ends without a reply, the hook sends that agent a
`(no reply)` message so it isn't left waiting. `--no-config` skips the
hook, uninstall takes it out, and `tmux-revive doctor` shows whether it's there.

Codex gets a rule in `$CODEX_HOME/rules/agent-say.rules` so its sandbox lets
`agent-say` reach tmux. OpenCode and Pi read a note appended to their global
`AGENTS.md` (`~/.config/opencode/AGENTS.md` and `~/.pi/agent/AGENTS.md`) telling
them how to answer another agent's message. Uninstall removes these notes and
rules; `--no-config` skips them.

Sessions started as another user, like root after `sudo -i`, get the hook from
that user's own tmux-revive (see below).

### Several users in one tmux

Names, links and the mailbox belong to whoever started tmux. Other users can work
inside that tmux too, like root after `sudo -i` or `su -` in one of your panes, or
a user after `su - name` in a pane of root's tmux. When their agents run
`agent-say`, it runs as the user who owns that tmux, with that user's links and
mailbox. So everyone in that tmux sees the same names, and they can message each
other and anyone on its links.

- Install tmux-revive once, as the user who starts tmux.
- Link to that computer as that same user. A link logs in as one user and only
  sees that user's tmux.
- Every other user working in your tmux can have tmux-revive too, so their
  agents get the agent-say note and report their context left. Until they do,
  their VER in the panel shows `[U]`. Press **U**, then **I** on their line,
  for the command to run in their pane. It's copied, ready to paste. If they
  have an older version, it's `tmux-revive update` instead.
- Their install tells your tmux which version they have. In root's tmux, root's
  panel reads it straight from their install. Anywhere else, a user other than
  root needs the same `sudo` setup as `agent-say` below, or VER keeps showing
  `[U]`.
- Without their own, their agents can still message: the messages they get show
  the full path to run.
- In root's tmux, a user who ran `su - name` needs nothing more: their
  `agent-say` asks root's, which acts for their pane only. Root's tmux-revive has
  to be this version or newer.
- A user other than root, in another user's tmux, needs permission to run commands
  as the tmux owner with `sudo` and no password. Without it, `agent-say` says so
  and does nothing.
- Installed as root, tmux-revive also puts `agent-say` in `/usr/local/bin`, so
  every user can run it.

Agents still need your permission to talk across links, same as before.

## Linking computers

Link tmux on your computer to tmux on a server, and the agents on both sides
can talk to each other by name. Run this once on **your own computer**, using
the same name you'd type after `ssh` (or press **B** in the panel):

```sh
agent-say link devbox
```

The server needs `agent-say` installed too. With an ssh key, the link logs in on
its own. A server that only takes a password works too. You type the password
once into a box that shows stars, and the link keeps that connection open. You
get one try. A wrong password closes the box, and nothing tries again until you
press **B**. The box passes the password straight to ssh and nothing stores it,
and ssh only asks for it after the server has shown the host key you confirmed.
If the connection drops, for example when the server reboots or the network goes
away for a while, the panel marks the link `needs login` and **B** asks for the
password again. Nothing logs back in by itself.

Linking follows your ssh setup. The host is resolved the way `ssh -G` resolves it,
with its `HostName`, `Port`, `HostKeyAlias` and known_hosts files.

If ssh already trusts the server (its key is in a known_hosts file ssh reads for
it), it links with no questions, and that key is recorded with the link. Linking
it again while it still has the key you confirmed asks nothing either. Otherwise
it shows you one fingerprint, for the key type ssh would pick, and asks you to confirm
it, as ssh does for a key it hasn't seen. With no key in known_hosts (say
`UserKnownHostsFile /dev/null`) but an ssh connection of yours open to it through a
`ControlMaster`, that key is read through your connection, with no new one made.
From a script, add `--yes` once you've checked it, or `--fingerprint 'SHA256:...
(TYPE)'` to link it to exactly that key.

While an ssh connection of yours is open to the server, the link uses it instead
of its own, but only when ssh checked the server's key as it opened it (your config
checks host keys, and your known_hosts has the key the link was confirmed with).

A link that can't reach its server doesn't keep trying, so a server's fail2ban
never takes it for an attack. If a working link drops, it tries once more right
away, then stops and LINKS says why, like `can't reach (connection timed out) · B
to try again`. Nothing reconnects by itself after that, not even when tmux starts
again. **B** in the panel, or `agent-say link <host>`, tries once more. ssh's own
error is kept in `links/<host>/log` in agent-say's state folder.

If that key changes later, or you revoke it (`@revoked` in known_hosts), the link
stops and `agent-say link` says so. It stays stopped until you link again and
confirm the new key. Every connection the link makes is tied to the key you
confirmed, whatever your ssh config says about known_hosts. ssh itself turns away
a server showing any other key, and the link stops there.

### The link key

Your computer keeps a key of its own just for links. It's `link-key` in agent-say's
state folder, and it's made the first time you link. When you link a server, agent-say
logs in the way it always has (your own ssh key, or the password once), then adds one
line for that key to `~/.ssh/authorized_keys` of the user the link logs in as there:

```
restrict,command="/home/you/.local/bin/agent-say _link" ssh-ed25519 AAAA... agent-say-link@laptop
```

Then it tries one check-in with the key. If that works, the link uses the key from
then on, and `agent-say link` lists it as `on the link key`. A login with that key
runs `agent-say _link` and nothing else. There's no shell, no terminal and no
forwarding. `_link` only takes what a link asks for (a check-in, a message, and the
panel's rows, peek, answers, update and naming), and it takes them as plain words,
never as a command line. That's how the server tells what you send over the link
apart from what its own agents send. sshd vouches for it, using a key only your
computer has. An agent there that runs as another user can't use that key, and it
can't write that user's files to add one either.

A server linked by password moves to the key the same way at its first login, so you
only need the password that once. After that, the link doesn't need the login to
stay open.

agent-say finds the line by its name, `agent-say-link@<your computer>`, never by where
it sits in the file, and it leaves every other line exactly as it was. The file as it
was before the first change is kept beside it, once, as `authorized_keys.agent-say.bak`.
Linking again replaces the line rather than adding a second one. If several computers
link the same server, each one gets its own line.

`agent-say unlink` takes the line off again over the same login: your own key, or
the password login if it's still open. It never opens a login that would ask for a
password. If it can't take the line off, it tells you which line to remove by hand.

If the server turns the key away later (say its line was removed), the link stops
right away and doesn't try again. **B**, or `agent-say link <host>`, tries the key once.
If it's still refused, the link comes off the key, and the next **B** logs in the way
you link and puts the line back. A server running a tmux-revive older than the key
keeps linking the old way, and `agent-say link` tells you to update it there. If the
line can't be written (some jails read keys from a file only root can change), the
link carries on the old way, and **B** shows you the line so you can place it.

A restricted login shell (`rbash`) won't run a command named by a path, so there the
line names `agent-say` bare, and it has to be on that login's PATH. If it isn't,
`agent-say link` and **B** tell you the one step only root there can take: link
`~<user>/.local/bin/agent-say` into a folder on that PATH. This has only been tried with
`rbash` on a test machine. **Jailed servers are untested:** nothing has been run
against a real chroot jail (jailkit and the like) or a command-limited shell such as
`jk_lsh`. In a chroot jail, agent-say and what it uses (bash, tmux, jq, ps) have to
be inside the jail, and `jk_lsh` has to allow agent-say.

For now a server still takes links the old way too, for links that haven't moved to
the key yet: it looks at the processes above a call for an ssh login. Until that goes
away, `_link` makes the same check on top of needing the key, so an agent that leaves
its pane gets no more out of it than it would from a plain send. Where that check
can't be made (a Mac server, or one that's itself a container), a link on the key
doesn't work yet. A later release drops the old way, and then only the key counts.

### Limits

You can limit what the other computer may do here:

```sh
agent-say link devbox --read-only        # its messages wait in the mailbox, never typed in
agent-say link devbox --allow shop-dev   # its messages may reach only these panes
```

`--allow` takes a comma-separated list. `--read-write` and `--allow-all` undo
those, and `agent-say link` on its own lists your links with their key and limits.

### Sending across

Send by name, the same as before:

```sh
agent-say shop-review "run the tests and tell me what fails"
```

If a name exists on both sides, add the computer:

```sh
agent-say shop-review@devbox "run the tests"
```

Stop a link:

```sh
agent-say unlink devbox
```

### Two servers, through your computer

Link to two servers and your computer passes messages between them. Each server
sees the other's panes in `agent-say list` (as `qa-dev@dev  (via laptop)`), and
a plain name works as long as only one pane anywhere has it.

The first time an agent on one server writes to an agent on the other, the message
waits on your computer as an introduction. The other server gets nothing until you
allow it. The panel's MESSAGES area shows it at the top as **waiting for [G]rant
access**, and the asking agent's STATE
blinks **[G]RANT ACCESS**. Press **G** to grant access,
pick it, read why it's asking, and choose Approve or Deny. The box shows one line
on why: the reason the agent gave with `--why`, or the start of its message.

The same goes for every pair of agents, not only across servers. That means two agents on
your computer, or an agent on a server and one on your computer, either way. What you
send yourself, from a shell or the panel, needs no permission.

Approve shows a four-digit code in a popup for you to type back. Then it delivers
the introduction and anything sent since, in order, and the two can talk both ways.
If both agents wrote before you answered, one Approve covers both, and each gets
what the other sent. Deny drops them, and neither agent can write to the other for 24 hours,
unless you clear the decline in **G**.

Permission is per pair of tmux tabs (panes), not per agent session. It lasts 24
hours and survives `/clear`, the agent quitting and starting again (even a different
agent), renaming the tab, moving it, and a restart that tmux-revive restores. An
agent can clear or restart while its introduction waits: Approve still delivers what
waited. Closing a tab ends its permissions, and a new tab that takes its name asks
again; if that happens while an introduction waits, what the closed tab sent is
dropped. MESSAGES shows each waiting message as waiting, then as delivered or not
delivered with the reason, and a sender whose message didn't get through is told so
it can send it again. While any approval is in force, MESSAGES ends with one line
counting them.

**G** also lists what you've approved. Pick one to Refresh it for another 24 hours (with a code, as for Approve),
or to Remove it. **G** lists what you declined too: pick one and Clear it, and the pair's next message asks you again. With two or more grants, or any decline, **Remove all grants** (or **Remove all grants and denies**) removes every one; agents still waiting for approval keep waiting. A deny you gave for a request waiting on a linked computer is kept on that computer, so clear it from the panel there. Whatever is waiting always comes first, under WAITING, whichever session is selected. The approvals and declines of the session selected in PANES when you press **G** come next, in green, under headings that name it; everyone else's follow under `· others`. The times count down while the box is open, and one with under a minute left is no longer listed. Esc closes without changing anything. The sending agent is
told plainly what happened (`introduction sent`, `held`, `declined`). At most 5
messages wait per pair, and 3 introductions per server. `agent-say intros` lists
them from a terminal.

A permission lapses a day after you gave or refreshed it (**G** shows how long each
has left), and the next message between those two tabs is an introduction again. An
introduction nobody answers lapses after a day, along with what it held. A permission
or a decline whose tab is gone is cleared sooner, once another tab has that name.
Each is logged, and `agent-say intros` shows recent ones.

A message from another server is never typed into the agent's prompt as if you
wrote it. The agent is told one is waiting and reads it with `agent-say show`,
marked as coming from another agent, not from you.

Your computer and both servers need this version. A server on an older one keys
permission by its agents' sessions, so there a `/clear` or a restart still asks
again. What a server sends through your computer also follows its own link's limits.
`--read-only` holds it in your mailbox, and an `--allow` list has to name the far
pane as `qa-dev@dev`.

A Mac can't tell a login over ssh from an agent that left its pane, so there a
message sent from outside any tmux pane is refused, including what your computer
hands a Mac server it links to.

### What this does and doesn't protect

Every agent needs your permission to talk with another, on one computer or across
two. Agents on your servers can't allow anything, since they can't touch your
computer's files. So a rogue server can't reach your computer's agents or your
other servers' agents without you. Your computer names each sender's server itself,
from the link it came in on.

On a server, what comes over the link key counts as you, because only your computer
holds that key and sshd lets it run nothing but `agent-say _link`. That holds against
agents there running as any other user. But an agent running as the same user the link
logs in as, or as root, can do anything that user can, including adding a key of its
own. The key doesn't stop it, and neither does anything else in agent-say. That's the
same as for agents on your own computer, below.

Within one server, though, a tab is whatever that server says it is. A rogue process
there could pass for another tab on the same server, but only to the agents you
allowed that tab to reach. A permission covers whatever agent runs in that tab,
including another user's after `su` in it. A tab's key is a tmux pane option, which
an agent that can reach your tmux can copy, but such an agent can already type into
your panes; a key two panes hold counts for neither.

Agents on your own computer run as you, and a determined one could get around the
popup (for Approve and Refresh alike), or around agent-say altogether. The popup's
code stops keys typed into the panel and agents on other computers, not an agent here
that sets out to get past it. It could type `agent-say` into a shell pane
of yours with `tmux send-keys`, or run it over `ssh` to its own computer, and pass
for you. Every permission given is logged with what gave it (`agent-say intros`
shows them). For real isolation on your computer, deny agents `tmux send-keys` and
writes under `~/.local/state/agent-say` (in Claude Code, a `permissions.deny` rule
such as `Bash(tmux send-keys:*)`), or run them as another user.

## Settings

Settings go in your tmux config, **before** the tmux-revive block. For example:

```tmux
set -g @revive-interval 60
set -g @revive-panel-key P
```

| Setting | Default | What it does |
|---|---|---|
| `@revive-interval` | `60` | seconds between saves (only when something changed) |
| `@revive-panel-key` | `none` | a prefix key that opens the panel in a popup, e.g. `P` for prefix + P |
| `@revive-save-key` | `none` | a prefix key that saves right now |
| `@revive-restore-key` | `none` | a prefix key that restores the latest save |
| `@revive-status-key` | `none` | a prefix key that shows `tmux-revive status` in a popup |
| `@revive-programs` | see below | programs a pane comes back running |
| `@revive-question-alert` | `on` | the message when an agent asks a question |
| `@revive-question-bell` | `on` | rings the bell with that message, and when a long command finishes |
| `@revive-done-alert` | `on` | the message you get when a long command finishes |
| `@revive-done-after` | `60` | how many seconds a command has to run before it counts as long |
| `@revive-auto-restore` | `on` | restore on the first start after a reboot |
| `@revive-shutdown-hook` | `on` | on Linux, save right before shutdown or sleep |
| `@revive-claude-remote-control` | `on` | bring back a Claude Code session's Remote Control link too |
| `@revive-claude-dirs` | empty | extra Claude Code config dirs to look in, besides `~/.claude*` and `$CLAUDE_CONFIG_DIR` |
| `@revive-keep` | `30` | how many saves to keep |
| `@revive-scrollback` | `2000` | lines of scrollback saved per pane |
| `@revive-dir` | `~/.local/share/tmux-revive` | where saves live |
| `@revive-bash` | found on its own | the bash 4.2+ to run with |

Besides AI agents, a pane comes back running the program it had open if that
program is on the `@revive-programs` list (the default is shown, the panel included).
Add your own to it, or set it to `:all:` to relaunch anything. It's a list because
relaunching a build, a `git push` or an `rm` after a reboot would run it again:

```tmux
set -g @revive-programs 'vim nvim vi man less more tail top htop btop watch ssh mosh journalctl lazygit lazydocker yazi ranger k9s tmux-revive'
```

Turn off the alert when an agent asks a question, or just its bell:

```tmux
set -g @revive-question-alert off
set -g @revive-question-bell off
```

## Environment variables

Installer:

| Variable | What it does |
|---|---|
| `REVIVE_VERSION=x.y.z` | install that signed release (default: the latest) |
| `REVIVE_REF=main` | follow a branch, tag or commit instead (not signed) |
| `REVIVE_REPO=owner/name` | install from another GitHub repo |
| `REVIVE_SOURCE=/path` | install from a local checkout |

Panel:

| Variable | Default | What it does |
|---|---|---|
| `REVIVE_CLAUDE_WINDOW` | 1M or 200k | Claude Code's context window size, for CTX LEFT |
| `REVIVE_PANEL_ART` | random | which artwork to start with |
| `REVIVE_PANEL_REFRESH` | `2` | seconds between refreshes |
| `REVIVE_PANEL_SPLASH` | first open only | `1` always shows the welcome screen, `0` never |

agent-say:

| Variable | Default | What it does |
|---|---|---|
| `AGENT_SAY_MAILBOX` | `~/.local/state/agent-say/mailbox.md` | the mailbox file |
| `AGENT_SAY_MAILBOX_MAX` | `1048576` | bytes before the older half moves to `mailbox.md.1` |
| `AGENT_SAY_ENTER_DELAY` | `0.4` | seconds between typing a message and pressing Enter |
| `AGENT_SAY_INLINE_MAX` | `300` | longer messages are read from the mailbox |
| `AGENT_SAY_MODE_WAIT` | `10` | seconds to wait for a pane to leave copy mode |
| `AGENT_SAY_TYPING_WAIT` | `60` | seconds to wait for someone to finish typing in a pane |
| `AGENT_SAY_NOREPLY_WAIT` | `8` | seconds the Stop hook gives its "(no reply)" notice to send |
| `AGENT_SAY_MSG_MAX` | `65536` | bytes a message keeps; past that it is cut, with a note |
| `AGENT_SAY_QUEUE_MAX` | `50` | messages waiting at once |
| `AGENT_SAY_QUEUE_MAX_AGE` | `86400` | seconds a queued message keeps trying |
| `AGENT_SAY_SESSION_TTL` | `86400` | seconds a permission, an unanswered introduction or a relayed sender is kept |
| `AGENT_SAY_HOST` | short hostname | this computer's name, as others address it |
| `AGENT_SAY_LINK_INTERVAL` | `2` | seconds between link check-ins |
| `AGENT_SAY_REMOTE_CMD` | `agent-say` in `~/.local/bin` or PATH | how to run agent-say on the other computer |
| `AGENT_SAY_SSH` | `ssh` | the ssh command to use |

## Releases and signing

The installer installs the latest release, but only after checking it. The
release's `SHA256SUMS` has to carry a signature from the release key written into
`install.sh` itself, and the tarball has to match it. If anything doesn't check
out, it stops, installs nothing, and tells you why. It never falls back to
something unchecked. The check uses `ssh-keygen -Y verify` (OpenSSH 8.1 or later).

To install a particular version, pin it:

```sh
curl -fsSL https://raw.githubusercontent.com/odysseyalive/tmux-revive/main/install.sh | REVIVE_VERSION=1.0.0 sh
```

To follow `main` instead, set `REVIVE_REF=main` (or a branch, tag or commit). That
isn't signed. It trusts HTTPS and the GitHub account, and installs the exact
commit the branch pointed at.

Once installed, `tmux-revive update` checks each new release against the key in
the copy you already have.

## Uninstall

```sh
tmux-revive uninstall
```

Add `--purge` to also delete your saves. The installer's `--uninstall` and
`--purge` options do the same.

## Troubleshooting

- `tmux-revive doctor` checks the moving parts.
- `tmux-revive log` shows recent activity, including failed saves.
- `tmux-revive status` shows what a restore would bring back.
- tmux-revive needs bash 4.2 or newer. On macOS: `brew install bash`.
- It needs `jq`. The installer uses your system's, or fetches a checked copy.
- If tmux-continuum's auto-restore is on, turn it off, or both will restore.
- Installing a signed release needs OpenSSH 8.1 or later, for `ssh-keygen -Y verify`.
  Without it, the installer and `tmux-revive update` ask whether to use `main` instead.
- A linked server needs `agent-say` in `~/.local/bin` or on its PATH, or set
  `AGENT_SAY_REMOTE_CMD`.
- An agent running as root (`sudo -i`, `sudo claude`) inside your tmux says "no
  pane named ..." for names your link knows? Update agent-say on that computer. It
  now uses the links and mailbox of whoever started the tmux it's in. See [Several
  users in one tmux](#several-users-in-one-tmux).
- A link reports "tmux here runs as root, not admin: link as root"? The agents on
  that computer are in root's tmux, but the link logs in as admin. Link as the
  user who starts tmux there (`User root` for that host in `~/.ssh/config`), or
  start tmux as the user the link logs in as.

//! scripts/panel.sh's gather and the helpers it calls for each pane: the process table read
//! into PCHILD/PARGS/..., tmux's pane list, each pane's process tree with its first agent, its
//! CPU (ticks between two looks) and memory, what a shell runs in front (shell_job), an ssh it
//! runs (ssh_dest), and whose it is (user_of, user_inst). Ported line for line; the bash names
//! are kept in the comments.

use super::sh::{self, Bytes};
use super::{in_shells, m, n, procs, strip_dash, G, HOST_RE, USER_RE, VER_RE};
use std::collections::HashMap;

/// The pane list's -F, as gather passes it
pub const PANES_FMT: &[u8] = b"#{pane_id}\t#{session_name}:#{window_index}.#{pane_index}\t#{pane_pid}\t#{pane_current_command}\t#{pane_current_path}\t#{@agent}";

/// agent_kind ARGS -> AKIND: claude/codex/cursor/crush/gemini/opencode/pi or nothing (as agent-say does)
pub fn agent_kind(args: &[u8]) -> &'static [u8] {
    // case " $1 " in
    let s = sh::path(&[b" ", args, b" "]);
    let has = |n: &str| sh::contains(&s, n.as_bytes());
    let starts = |n: &str| s.starts_with(n.as_bytes());
    if has("app-server") {
        b""
    } else if has("/claude ") || starts(" claude ") || has(" claude --") {
        b"claude"
    } else if has("/codex ") || starts(" codex ") {
        b"codex"
    } else if has("cursor-agent") {
        b"cursor"
    } else if has("/crush ") || starts(" crush ") {
        b"crush"
    } else if has("/gemini ") || has(" gemini ") {
        b"gemini"
    } else if has("/opencode ") || starts(" opencode ") {
        // OpenCode's TUI alone: opencode, then nothing, a flag or a folder. Not its
        // subcommands (serve, run, session...), nor opencode-pty.
        let w = words(args);
        let tui = w.first().is_some_and(|a| sh::basename(a) == b"opencode") && w.get(1).is_none_or(|a| matches!(a.first(), Some(b'-' | b'/' | b'.' | b'~')));
        if tui {
            b"opencode"
        } else {
            b""
        }
    } else if has("/pi ") || starts(" pi ") {
        // Pi's TUI alone: no subcommand (install, list, auth, mcp...), no one-shot or non-TUI
        // mode (-p/--print, --mode, --export, --list-models, --help, --version).
        let w = words(args);
        let mut ok = w.first().is_some_and(|a| sh::basename(a) == b"pi");
        if ok {
            if let Some(a) = w.get(1) {
                ok = !matches!(a.as_slice(), b"install" | b"remove" | b"uninstall" | b"update" | b"list" | b"config" | b"auth" | b"mcp" | b"help");
            }
        }
        if ok {
            for a in w.iter().skip(1) {
                if a.as_slice() == b"--" {
                    break;
                }
                let flag = matches!(a.as_slice(), b"-p" | b"--print" | b"--mode" | b"--export" | b"--list-models" | b"--help" | b"-h" | b"--version" | b"-v")
                    || a.starts_with(b"--print=")
                    || a.starts_with(b"--mode=")
                    || a.starts_with(b"--export=")
                    || a.starts_with(b"--list-models=");
                if flag {
                    ok = false;
                    break;
                }
            }
        }
        if ok {
            b"pi"
        } else {
            b""
        }
    } else {
        b""
    }
}

/// `read -ra a <<<"$s"`: its words (default IFS)
pub fn words(s: &[u8]) -> Vec<Bytes> {
    let line = s.split(|&c| c == b'\n').next().unwrap_or(b"");
    line.split(|&c| c == b' ' || c == b'\t').filter(|w| !w.is_empty()).map(|w| w.to_vec()).collect()
}

/// shell_job PANE_PID -> SJOB: what a pane tmux calls a shell is running in front, or nothing
pub fn shell_job(g: &G, pid: &[u8]) -> Bytes {
    let fg = procs::tpgid(pid);
    // [[ $fg =~ ^[0-9]+$ && $fg != "$1" && -n ${PARGS[$fg]:-} ]] || return 0
    if !(m("^[0-9]+$", &fg) && fg != pid && !g.t.args_of(&fg).is_empty()) {
        return Vec::new();
    }
    let a = words(g.t.args_of(&fg));
    let Some(a0) = a.first() else { return Vec::new() };
    let w = sh::basename(a0);
    if !in_shells(strip_dash(w)) {
        return Vec::new();
    }
    for w in &a[1..] {
        if w == b"-c" {
            return sh::path(&[strip_dash(sh::basename(a0)), b" -c"]);
        }
        if w.starts_with(b"-") {
            continue;
        }
        return sh::basename(w).to_vec();
    }
    Vec::new()
}

/// ssh_dest ARGS -> SSHD: the host an `ssh ...` command line connects to, as agent-say link
/// takes it (no user@, no port), or nothing
pub fn ssh_dest(args: &[u8]) -> Bytes {
    if !sh::has(args, "ssh") {
        return Vec::new();
    }
    let a = words(args);
    if a.is_empty() || sh::basename(&a[0]) != b"ssh" {
        return Vec::new();
    }
    let mut i = 1;
    while i < a.len() {
        let w = &a[i];
        // -[BbcDEeFIiJLlmOoPpQRSWw]) ((i++))
        if w.len() == 2 && w[0] == b'-' && b"BbcDEeFIiJLlmOoPpQRSWw".contains(&w[1]) {
            i += 2;
            continue;
        }
        if w.starts_with(b"-") {
            i += 1;
            continue;
        }
        // d=${a[i]#ssh://} d=${d##*@} d=${d%%:*}
        let mut d: &[u8] = w.strip_prefix(b"ssh://").unwrap_or(w);
        if let Some(p) = d.iter().rposition(|&c| c == b'@') {
            d = &d[p + 1..];
        }
        if let Some(p) = d.iter().position(|&c| c == b':') {
            d = &d[..p];
        }
        return if m(HOST_RE, d) { d.to_vec() } else { Vec::new() };
    }
    Vec::new()
}

impl G {
    /// user_of UID -> UNAME: its user name (the number if it has none)
    pub fn user_of(&mut self, uid: &[u8]) -> Bytes {
        if !self.unames.contains_key(uid) {
            // IFS=: read -r n _ _ _ _ h _ < <(getent passwd "$1"); [[ -n $n ]] || n=$(id -un "$1").
            // Run as bash runs them, from PATH (the suite's getent stands in for other users).
            let o = sh::run(&[b"getent", b"passwd", uid]);
            let first = sh::lines(&o.out).into_iter().next().unwrap_or_else(|| sh::cmdsub(&o.out));
            let f = sh::read_delim(&first, 7, b':');
            let (mut nm, h) = (f[0].clone(), f[5].clone());
            if nm.is_empty() {
                nm = sh::cmdsub(&sh::run(&[b"id", b"-un", uid]).out);
            }
            if !m(USER_RE, &nm) {
                nm = uid.to_vec();
            }
            self.unames.insert(uid.to_vec(), nm);
            self.uhomes.insert(uid.to_vec(), h);
        }
        self.unames[uid].clone()
    }

    /// user_inst NAME UID PID -> INST: "owner", that user's tmux-revive version, or nothing
    pub fn user_inst(&mut self, name: &[u8], uid: &[u8], pid: &[u8]) -> Bytes {
        if name == self.me.as_slice() {
            return b"owner".to_vec();
        }
        if !uid.is_empty() && !self.uapps.contains_key(uid) {
            let mut d: Bytes = Vec::new();
            let h = self.uhomes.get(uid).cloned().unwrap_or_default();
            if h.starts_with(b"/") {
                d = sh::path(&[&h, b"/.local/share"]);
            }
            let pp = sh::path(&[b"/proc/", pid]);
            if m("^[0-9]+$", pid) && sh::readable(&sh::path(&[&pp, b"/environ"])) && sh::owner(&pp).map(|o| o.to_string().into_bytes()).as_deref() == Some(uid) {
                for e in super::environ(pid).unwrap_or_default() {
                    if let Some(v) = e.strip_prefix(b"XDG_DATA_HOME=") {
                        if v.starts_with(b"/") {
                            d = v.to_vec();
                        }
                    }
                }
            }
            let a = if d.is_empty() { Vec::new() } else { sh::path(&[&d, b"/tmux-revive/app"]) };
            self.uapps.insert(uid.to_vec(), a);
        }
        let a = if uid.is_empty() { Vec::new() } else { self.uapps[uid].clone() };
        let first = |f: &[u8]| -> Bytes {
            // read -r v <FILE (default IFS: its spaces at either end go)
            sh::read_line(f).map(|l| sh::read_ws(&l, 1, b" \t\n").remove(0)).unwrap_or_default()
        };
        let vf = sh::path(&[&a, b"/VERSION"]);
        if !a.is_empty() && sh::is_file(&vf) && !sh::is_link(&vf) {
            let v = first(&vf);
            if m(VER_RE, &v) {
                return v;
            }
        }
        let uf = sh::path(&[&self.astate, b"/users/", name]);
        if m(USER_RE, name) && sh::is_file(&uf) {
            let v = first(&uf);
            if m(VER_RE, &v) {
                return v;
            }
        }
        Vec::new()
    }

    /// lbox_marks: when tmux started, and the restore's marks (@revive-restoring while it works,
    /// @revive-done once it is over), at the start of each look while the box may still open:
    /// read before the panes, so a restore that ends during the look can't pass for done with its
    /// last panes not in it
    fn lbox_marks(&mut self) {
        if self.once || !self.lb_want || sh::env("REVIVE_PANEL_LOADBOX").as_deref() == Some(b"0") {
            return;
        }
        // IFS=: read -r LB_UP LB_RS LB_DN < <(tm display-message -p '...')
        let v = sh::cmdsub(&sh::tm(&[b"display-message", b"-p", b"#{start_time}:#{@revive-restoring}:#{@revive-done}"]).out);
        let line = sh::here(&v).into_iter().next().unwrap_or_default();
        let mut f = line.splitn(3, |&c| c == b':');
        self.lb_up = f.next().unwrap_or_default().to_vec();
        self.lb_rs = f.next().unwrap_or_default().to_vec();
        self.lb_dn = f.next().unwrap_or_default().to_vec();
    }

    /// gather: every pane, its state, CPU, memory and folder, then the agents' (agents_look),
    /// the ssh sessions outside tmux, the linked computers' rows and how long each has waited
    pub fn gather(&mut self) {
        self.lbox_marks();
        // all=$(ps -ww -eo pid=,ppid=,uid=,rss=,pcpu=,stat=,args=); while read -r pid ppid uid rss pcpu stat args
        self.t = procs::Table::from_rows(&procs::rows());
        self.inpane.clear();
        // now=${EPOCHREALTIME:-$SECONDS}
        let now = sh::now_us();
        self.gather_n += 1;
        self.p = super::Panes::default();
        self.a_at.clear();
        self.a_kind.clear();
        self.a_pid.clear();
        self.a_tree.clear();
        self.a_load.clear();
        let mut tnow: HashMap<Bytes, i64> = HashMap::new();
        let panes = sh::cmdsub(&sh::tm(&[b"list-panes", b"-a", b"-F", PANES_FMT]).out);
        let tmux_pane = sh::env("TMUX_PANE").unwrap_or_default();
        for line in sh::here(&panes) {
            // IFS=$'\t' read -r id loc ppid0 cmd path name: tab is IFS whitespace, so an empty
            // field between two others is lost and the ones after it move left, as in bash
            let f = sh::read_ws(&line, 6, b"\t");
            let id = f[0].clone();
            if id.is_empty() {
                continue;
            }
            let ppid0 = f[2].clone();
            let (loc, cmd, path, name) = (crate::compat::clean(&f[1]), crate::compat::clean(&f[3]), crate::compat::clean(&f[4]), crate::compat::clean(&f[5]));
            // The pane's process tree, breadth-first, and the first agent in it. One stopped (Ctrl-Z,
            // its record frozen at whatever it said then) is passed over for one that isn't; with
            // only stopped ones, the first of them.
            let mut tree: Vec<Bytes> = Vec::new();
            let mut q: std::collections::VecDeque<Bytes> = std::collections::VecDeque::from([ppid0.clone()]);
            let (mut kind, mut apid): (&[u8], Bytes) = (b"", Vec::new());
            let (mut skind, mut spid): (&[u8], Bytes) = (b"", Vec::new());
            while let Some(p) = q.pop_front() {
                tree.push(p.clone());
                self.inpane.insert(p.clone());
                if kind.is_empty() {
                    let k = agent_kind(self.t.args_of(&p));
                    if !k.is_empty() && self.t.stopped(&p) {
                        if skind.is_empty() {
                            (skind, spid) = (k, p.clone());
                        }
                    } else if !k.is_empty() {
                        (kind, apid) = (k, p.clone());
                    }
                }
                q.extend(self.t.children(&p).iter().cloned());
            }
            if kind.is_empty() && !skind.is_empty() {
                (kind, apid) = (skind, spid);
            }
            let mut mem: i64 = 0;
            for p in &tree {
                // $((mem + ${PRSS[$p]:-0}))
                let r = self.t.rss.get(p).filter(|v| !v.is_empty()).cloned().unwrap_or_else(|| b"0".to_vec());
                mem = mem.wrapping_add(n(&r));
            }
            let mut cpu: i64 = 0;
            if sh::readable(&sh::path(&[b"/proc/", &ppid0, b"/stat"])) {
                let t = procs::tree_ticks(&tree);
                // Kept by pane and its process: a pane id tmux gives out again is another pane.
                let key = sh::path(&[&id, b":", &ppid0]);
                if let (Some(tp), Some(prev)) = (self.t_prev, self.ticks_prev.get(&key)) {
                    let dt = (now - tp + 500) / 1000;
                    let k = t - prev;
                    if dt > 0 && k > 0 {
                        cpu = (2 * k * 100000 + self.clk * dt) / (2 * self.clk * dt);
                    }
                }
                tnow.insert(key, t);
            } else {
                // ps's own figure (macOS): a percent with decimals, summed and rounded at each step.
                for p in &tree {
                    let pc = self.t.pcpu.get(p).filter(|v| !v.is_empty()).cloned().unwrap_or_else(|| b"0".to_vec());
                    let mm = crate::compat::re(r"^([0-9]*)(\.([0-9]*))?").matches(&pc).unwrap_or_else(|| vec![Vec::new(); 4]);
                    let mut dt = mm[3].clone();
                    dt.extend_from_slice(b"000");
                    cpu = ((cpu + n(&sh::path(&[b"10#0", &mm[1]]))) * 1000 + n(&sh::path(&[b"10#", &dt[..3]])) + 500) / 1000;
                }
            }
            let st: &[u8];
            let app: Bytes;
            let agent: &[u8];
            let c = strip_dash(&cmd).to_vec();
            if id == tmux_pane {
                st = b"self";
                app = b"panel".to_vec();
                agent = b"0";
            } else if !kind.is_empty() {
                // Its state and context left are looked at once every pane is listed (agents_look).
                st = b"agent";
                self.a_at.push(self.p.id.len() as i64);
                self.a_kind.push(kind.to_vec());
                self.a_pid.push(apid.clone());
                self.a_tree.push(tree.clone());
                app = kind.to_vec();
                agent = b"1";
            } else if in_shells(&c) {
                let sj = shell_job(self, &ppid0);
                if sj.is_empty() {
                    st = b"shell";
                    app = c;
                } else {
                    st = b"program";
                    app = sj;
                }
                agent = b"0";
            } else {
                st = b"program";
                app = cmd.clone();
                agent = b"0";
            }
            // An ssh connection in a pane without an agent: a host its agents could be linked to.
            let mut ssh: Bytes = Vec::new();
            if st == b"program" {
                for p in &tree {
                    ssh = ssh_dest(self.t.args_of(p));
                    if !ssh.is_empty() {
                        break;
                    }
                }
            }
            // Whose it is: its agent's user, else the deepest process in it.
            let p = if apid.is_empty() { tree.last().cloned().unwrap_or_default() } else { apid.clone() };
            let puid = self.t.uid.get(&p).cloned().unwrap_or_default();
            let uname = if puid.is_empty() { Vec::new() } else { self.user_of(&puid) };
            let inst = self.user_inst(&uname, &puid, &p);
            // ${loc##*:}
            let wp = match loc.iter().rposition(|&c| c == b':') {
                Some(i) => loc[i + 1..].to_vec(),
                None => loc.clone(),
            };
            // Its folder is that process's too. Where tmux can't read the one in front (root's, after
            // sudo in your shell) it gives your shell's, never nothing: another user's is read here
            // (as root can), or none is shown (Linux; macOS keeps no such files to read).
            let path = if !puid.is_empty() && puid != self.uid && sh::readable(&sh::path(&[b"/proc/", &ppid0, b"/stat"])) {
                // path=$(readlink "/proc/$p/cwd" 2>/dev/null); clean path
                crate::compat::clean(&sh::cmdsub(&sh::readlink(&sh::path(&[b"/proc/", &p, b"/cwd"])).unwrap_or_default()))
            } else {
                path
            };
            let giti = self.git_info(&path);
            let pp = &mut self.p;
            pp.app.push(app);
            pp.agent.push(agent.to_vec());
            pp.ssh.push(ssh);
            pp.host.push(Vec::new());
            pp.rid.push(Vec::new());
            pp.wp.push(wp);
            pp.user.push(uname);
            pp.inst.push(inst);
            pp.acct.push(Vec::new());
            pp.id.push(id);
            pp.loc.push(loc);
            pp.name.push(name);
            pp.state.push(st.to_vec());
            pp.dir.push(path);
            pp.git.push(giti);
            pp.cpu.push(cpu.to_string().into_bytes());
            pp.mem.push(mem.to_string().into_bytes());
            pp.ctx.push(Vec::new());
        }
        self.agents_look();
        // Only the panes there now: a closed pane's count goes with it.
        self.ticks_prev = tnow;
        self.t_prev = Some(now);
        self.outside_ssh();
        self.remote_panes();
        self.wait_watch();
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use crate::compat::tests::bash;

    /// test/panel.sh's captured Pi 1.12 dialogs (its <<'PIQ' block): each (NAME, SCREEN)
    pub fn piq_fixtures() -> Vec<(String, String)> {
        let src = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../test/panel.sh")).unwrap();
        let mut out: Vec<(String, String)> = Vec::new();
        let mut on = false;
        for l in src.lines() {
            if !on {
                on = l.ends_with("<<'PIQ'");
                continue;
            }
            if l == "PIQ" {
                break;
            }
            match l.strip_prefix("=== ") {
                Some(n) => out.push((n.to_string(), String::new())),
                None => {
                    let s = &mut out.last_mut().expect("a fixture's name first").1;
                    if !s.is_empty() {
                        s.push('\n');
                    }
                    s.push_str(l);
                }
            }
        }
        assert!(out.len() >= 10, "test/panel.sh's PIQ block");
        // each with an extension's agent list between the bottom rule and the footer (test/panel.sh's pilist)
        let list = ["↓ to select an agent", "  ● main", "  ○ coder  Fix the tests  waiting for the heavy queue      39s · ↓ 83.6k tokens", "  ○ coder  Write the docs  finished     11m 31s · ↓ 5.7M tokens", "552K (52.6%) • 328 tok/s      model • high", "i12: 1 open · 1 agent · 0 scripts"];
        for (n, s) in out.clone() {
            let ls: Vec<&str> = s.lines().collect();
            if let Some(r) = ls.iter().rposition(|l| l.trim_start_matches(' ').starts_with('─')) {
                let v: Vec<&str> = ls[..=r].iter().copied().chain(list.iter().copied()).collect();
                out.push((format!("l-{}", n), v.join("\n")));
            }
        }
        out
    }

    /// The bash function NAME's body, as scripts/panel.sh has it (sed, as test/panel.sh does)
    pub fn bash_fn(name: &str) -> String {
        let src = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../scripts/panel.sh")).unwrap();
        let start = format!("{}() {{", name);
        let mut out = String::new();
        let mut on = false;
        for l in src.lines() {
            if l.starts_with(&start) {
                on = true;
            }
            if on {
                out.push_str(l);
                out.push('\n');
                if l == "}" {
                    break;
                }
            }
        }
        assert!(!out.is_empty(), "no {} in panel.sh", name);
        out
    }

    #[test]
    fn agent_kind_as_bash() {
        let f = bash_fn("agent_kind");
        let cases: &[&[u8]] = &[
            b"claude", b"/usr/bin/claude --resume x", b"node /x/claude", b"claude --x", b"bash -c claude", b"codex", b"/a/codex exec",
            b"codex app-server", b"x cursor-agent", b"crush", b"/b/crush", b"gemini", b"node /g/gemini y", b"run gemini now", b"", b"claudex",
            b"sh -c claude --dangerously", b"x/codex", b"opencode", b"/usr/lib/opencode/opencode", b"opencode --session ses_x", b"opencode -c",
            b"opencode /dir", b"opencode .", b"opencode ~/w", b"opencode serve --service", b"opencode run fix it", b"opencode session list",
            b"/x/opencode-pty/0.6/opencode-pty daemon --runtime-dir /r", b"opencode-pty daemon", b"opencode auth", b"opencode mini", b"/usr/lib/opencode/opencode serve",
            b"bash -c opencode", b"xopencode", b"opencode  --auto",
            b"pi", b"/usr/lib/pi-coding-agent/pi", b"pi --session abc", b"pi -c", b"pi --model x", b"pi hello", b"pi --name foo",
            b"pi install x", b"pi list", b"pi auth print", b"pi mcp list", b"pi -p hi", b"pi --print hi", b"pi --mode json",
            b"pi --mode=rpc", b"pi --export f", b"pi --list-models", b"pi --help", b"pi -h", b"pi --version", b"pi -v", b"pi-extra", b"notpi",
        ];
        for c in cases {
            let theirs = bash(&format!("{}\nagent_kind \"$1\"; printf %s \"$AKIND\"", f), &[c]);
            assert_eq!(agent_kind(c), theirs.as_slice(), "{:?}", String::from_utf8_lossy(c));
        }
    }

    /// OpenCode's TUI is an agent, its subcommands and opencode-pty aren't (the rule agent-say,
    /// save.sh and tmux-revive share)
    #[test]
    fn agent_kind_opencode_tui_only() {
        for c in ["opencode", "/usr/lib/opencode/opencode", "opencode --session ses_x", "opencode -c", "opencode /dir", "opencode .", "opencode ~/w"] {
            assert_eq!(agent_kind(c.as_bytes()), b"opencode", "{}", c);
        }
        for c in ["opencode serve --service", "opencode run fix it", "opencode session list", "opencode-pty daemon", "opencode auth", "opencode mini", "xopencode"] {
            assert_eq!(agent_kind(c.as_bytes()), b"", "{}", c);
        }
    }

    /// Pi's TUI is an agent, its subcommands and non-interactive modes aren't.
    #[test]
    fn agent_kind_pi_tui_only() {
        for c in ["pi", "/usr/lib/pi-coding-agent/pi", "pi --session abc", "pi -c", "pi --model x", "pi hello", "pi --name foo"] {
            assert_eq!(agent_kind(c.as_bytes()), b"pi", "{}", c);
        }
        for c in [
            "pi install x", "pi list", "pi auth print", "pi mcp list", "pi -p hi", "pi --print hi", "pi --mode json",
            "pi --mode=rpc", "pi --export f", "pi --list-models", "pi --help", "pi -h", "pi --version", "pi -v", "pi-extra", "notpi",
        ] {
            assert_eq!(agent_kind(c.as_bytes()), b"", "{}", c);
        }
    }

    #[test]
    fn ssh_dest_as_bash() {
        let f = bash_fn("ssh_dest");
        let cases: &[&[u8]] = &[
            b"ssh host", b"ssh -p 22 me@host.example", b"/usr/bin/ssh -o X=y ssh://u@h:22", b"ssh -t -l me box", b"sshd: me", b"ssh", b"ssh -v",
            b"ssh -J jump target", b"ssh bad!host", b"autossh -M 0 h", b"ssh  -i  key  h2  cmd", b"ssh -46 x.y",
        ];
        for c in cases {
            let theirs = bash(&format!("{}\nssh_dest \"$1\"; printf %s \"$SSHD\"", f), &[c]);
            assert_eq!(ssh_dest(c), theirs, "{:?}", String::from_utf8_lossy(c));
        }
    }
}

impl G {
    /// outside_ssh: your own interactive ssh sessions outside tmux -> X_SSH, X_WHERE (hosts that
    /// could be linked, and where each runs), sorted as xssh_sort sorts them
    pub fn outside_ssh(&mut self) {
        self.x_ssh.clear();
        self.x_where.clear();
        if sh::env("REVIVE_PANEL_OUTSIDE_SSH").as_deref() == Some(b"0") {
            return;
        }
        let first_word = |s: &[u8]| -> Bytes {
            // c=${c%% *} c=${c##*/}
            let c = match s.iter().position(|&x| x == b' ') {
                Some(i) => &s[..i],
                None => s,
            };
            sh::basename(c).to_vec()
        };
        let par = |t: &procs::Table, p: &[u8]| -> Bytes { t.par.get(p).filter(|v| !v.is_empty()).cloned().unwrap_or_else(|| b"0".to_vec()) };
        // ${!PARGS[@]}: an order of its own, made up for by the sort below
        let pids: Vec<Bytes> = self.t.args.keys().cloned().collect();
        for pid in pids {
            if self.inpane.contains(&pid) || self.t.uid.get(&pid).map(|v| v.as_slice()).unwrap_or(b"") != self.uid.as_slice() {
                continue;
            }
            let a = self.t.args_of(&pid).to_vec();
            if !sh::has(&a, "ssh") {
                continue;
            }
            let h = ssh_dest(&a);
            if h.is_empty() {
                continue;
            }
            if ["BatchMode=yes", "agent-say", "git-upload-pack", "git-receive-pack", "rsync --server", " -s ", "sftp"].iter().any(|x| sh::has(&a, x)) {
                continue;
            }
            let c = first_word(self.t.args_of(&par(&self.t, &pid)));
            if [&b"git"[..], b"scp", b"sftp", b"rsync"].contains(&c.as_slice()) {
                continue;
            }
            // Where it runs: the first ancestor that isn't a shell (kitty, alacritty, sshd...).
            let mut up = par(&self.t, &pid);
            let mut wh: Bytes = Vec::new();
            while n(&up) > 1 {
                let c = first_word(self.t.args_of(&up));
                let c = strip_dash(&c).to_vec();
                if !sh::contains(super::SHELLS, &sh::path(&[b" ", &c, b" "])) {
                    wh = c;
                    break;
                }
                up = par(&self.t, &up);
            }
            let wh = crate::compat::clean(&wh);
            self.x_ssh.push(h);
            self.x_where.push(if wh.is_empty() { b"a terminal".to_vec() } else { wh });
        }
        if self.x_ssh.len() > 1 {
            // xssh_sort: as pairs, by host\x1fwhere, byte by byte
            let mut s: Vec<Bytes> = self.x_ssh.iter().zip(&self.x_where).map(|(h, w)| sh::path(&[h, b"\x1f", w])).collect();
            s.sort();
            self.x_ssh.clear();
            self.x_where.clear();
            for k in s {
                let i = k.iter().position(|&c| c == 0x1f).unwrap();
                self.x_ssh.push(k[..i].to_vec());
                self.x_where.push(k[i + 1..].to_vec());
            }
        }
    }
}

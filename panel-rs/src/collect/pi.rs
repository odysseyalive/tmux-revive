//! Pi's config/session location and its footer, mirroring scripts/common.sh's pi_session_locate
//! and scripts/panel.sh's pi_look. Pi stores sessions as JSONL, grouped under
//! <agent-dir>/sessions/--<cwd>--/ by default, or directly in a directory named by
//! --session-dir / PI_CODING_AGENT_SESSION_DIR / sessionDir.

use super::agents::lim_at;
use super::procs::proc_cwd;
use super::sh::{self, Bytes};
use super::{environ, G};
use crate::compat::re;

/// Where Pi's current session is: PI_FILE PI_SID PI_SDIR PI_ADIR PI_HOW PI_EXACT PI_NO_SESSION
#[derive(Default, Clone, Debug)]
pub struct Locate {
    pub file: Bytes,
    pub sid: Bytes,
    pub sdir: Bytes,
    pub adir: Bytes,
    pub how: Bytes,
    pub exact: bool,
    pub no_session: bool,
}

fn env_of(env: &Option<Vec<Bytes>>, name: &str) -> Option<Bytes> {
    let pre = sh::path(&[name.as_bytes(), b"="]);
    env.as_ref()?.iter().find(|e| e.starts_with(&pre)).map(|e| e[pre.len()..].to_vec())
}

fn abs(base: &[u8], p: &[u8], home: &[u8]) -> Bytes {
    if p == b"~" {
        home.to_vec()
    } else if let Some(r) = p.strip_prefix(b"~/") {
        sh::path(&[home, b"/", r])
    } else if p.starts_with(b"/") {
        p.to_vec()
    } else if !base.is_empty() {
        sh::path(&[base.strip_suffix(b"/").unwrap_or(base), b"/", p])
    } else {
        p.to_vec()
    }
}

fn stat_mtime(f: &[u8]) -> i64 {
    sh::mtime(f).unwrap_or(0)
}

fn header_field(file: &[u8], field: &str) -> Option<Bytes> {
    let l = sh::read_line(file)?;
    let v: serde_json::Value = serde_json::from_slice(&l).ok()?;
    v.get(field).and_then(|x| x.as_str()).map(|s| s.as_bytes().to_vec())
}

fn last_name(file: &[u8]) -> Option<Bytes> {
    let d = std::fs::read(sh::os(file)).ok()?;
    let mut out: Option<Bytes> = None;
    for l in sh::lines(&d) {
        if !l.starts_with(b"{\"type\":\"session_info\"") {
            continue;
        }
        if let Ok(v) = serde_json::from_slice::<serde_json::Value>(&l) {
            out = v.get("name").and_then(|x| x.as_str()).map(|s| s.as_bytes().to_vec());
        }
    }
    out
}

fn file_cwd_ok(file: &[u8], cwd: &[u8]) -> bool {
    if cwd.is_empty() {
        return true;
    }
    match header_field(file, "cwd") {
        None => true,
        Some(c) => c.is_empty() || c == cwd,
    }
}

fn jsonl(dir: &[u8]) -> Vec<Bytes> {
    sh::glob(dir, b"", b".jsonl", false).into_iter().filter(|f| sh::is_file(f)).collect()
}

fn newest_file(dir: &[u8], cwd: &[u8]) -> Option<Bytes> {
    let mut best: Option<Bytes> = None;
    let mut bt = -1i64;
    for f in jsonl(dir) {
        if !file_cwd_ok(&f, cwd) {
            continue;
        }
        let mt = stat_mtime(&f);
        if best.is_none() || mt > bt {
            best = Some(f);
            bt = mt;
        }
    }
    best
}

fn recent_file(dir: &[u8], start: Option<i64>, cwd: &[u8]) -> Option<Bytes> {
    let start = start?;
    let mut best: Option<Bytes> = None;
    let mut bt = -99i64;
    for f in jsonl(dir) {
        if !file_cwd_ok(&f, cwd) {
            continue;
        }
        let Some(ts) = header_field(&f, "timestamp") else { continue };
        let ht = lim_at(&ts).unwrap_or(0);
        if ht < start - 2 {
            continue;
        }
        if best.is_none() || ht > bt {
            best = Some(f);
            bt = ht;
        }
    }
    best
}

fn find_name(dir: &[u8], want: &[u8], cwd: &[u8]) -> Option<Bytes> {
    let mut n = 0;
    let mut best: Option<Bytes> = None;
    let mut bt = -1i64;
    for f in jsonl(dir) {
        if !file_cwd_ok(&f, cwd) {
            continue;
        }
        if last_name(&f).as_deref() != Some(want) {
            continue;
        }
        n += 1;
        let mt = stat_mtime(&f);
        if best.is_none() || mt > bt {
            best = Some(f);
            bt = mt;
        }
    }
    if n == 1 {
        best
    } else {
        None
    }
}

fn find_id(dir: &[u8], id: &[u8], cwd: &[u8]) -> Option<Bytes> {
    if !re("^[A-Za-z0-9._-]+$").is_match(id) {
        return None;
    }
    let mut exact: Option<Bytes> = None;
    let mut best: Option<Bytes> = None;
    let mut bt = -1i64;
    let mut n = 0;
    for f in jsonl(dir) {
        if !file_cwd_ok(&f, cwd) {
            continue;
        }
        let Some(hid) = header_field(&f, "id") else { continue };
        if !(hid == id || hid.starts_with(id)) {
            continue;
        }
        if hid == id {
            exact = Some(f);
            break;
        }
        n += 1;
        let mt = stat_mtime(&f);
        if best.is_none() || mt > bt {
            best = Some(f);
            bt = mt;
        }
    }
    exact.or(if n == 1 { best } else { None })
}

fn take_file(out: &mut Locate, file: Bytes, how: &[u8], exact: bool) {
    out.file = file;
    out.how = how.to_vec();
    out.exact = exact;
    if let Some(hid) = header_field(&out.file, "id").filter(|h| re("^[A-Za-z0-9._-]+$").is_match(h)) {
        out.sid = hid;
        return;
    }
    let b = sh::basename(&out.file);
    let b = b.strip_suffix(b".jsonl").unwrap_or(b);
    if let Some(i) = b.iter().position(|&c| c == b'_') {
        let hid = &b[i + 1..];
        if re("^[A-Za-z0-9._-]+$").is_match(hid) {
            out.sid = hid.to_vec();
        }
    }
}

fn argv_of(pid: &[u8], fallback: &[u8]) -> Vec<Bytes> {
    let p = sh::path(&[b"/proc/", pid, b"/cmdline"]);
    if let Ok(d) = std::fs::read(sh::os(&p)) {
        if !d.is_empty() {
            let mut v: Vec<Bytes> = Vec::new();
            let mut cur = Vec::new();
            for &c in &d {
                if c == 0 {
                    v.push(std::mem::take(&mut cur));
                } else {
                    cur.push(c);
                }
            }
            if !cur.is_empty() {
                v.push(cur);
            }
            return v;
        }
    }
    fallback.split(|&c| c == b' ' || c == b'\t' || c == b'\n').filter(|w| !w.is_empty()).map(|w| w.to_vec()).collect()
}

fn title_name(title: &[u8], cwd: &[u8]) -> Option<Bytes> {
    let base = {
        let b = cwd.strip_suffix(b"/").unwrap_or(cwd);
        sh::basename(b).to_vec()
    };
    let t = String::from_utf8_lossy(title);
    let b = String::from_utf8_lossy(&base);
    let unnamed = format!("π - {}", b);
    if !t.starts_with("π - ") || t == unnamed || !t.ends_with(&format!(" - {}", b)) {
        return None;
    }
    let mid = &t["π - ".len()..t.len() - format!(" - {}", b).len()];
    if mid.is_empty() {
        None
    } else {
        Some(mid.as_bytes().to_vec())
    }
}

/// pi_session_locate PID CWD TITLE START -> the PI_* globals of common.sh
pub fn locate(pid: &[u8], cwd: &[u8], title: &[u8], start: Option<i64>, fallback_args: &[u8], ghome: &[u8]) -> Locate {
    let mut out = Locate::default();
    if !re("^[0-9]+$").is_match(pid) || cwd.is_empty() {
        return out;
    }
    let env = environ(pid);
    let phome = env_of(&env, "HOME").unwrap_or_else(|| ghome.to_vec());
    let env_adir = env_of(&env, "PI_CODING_AGENT_DIR").unwrap_or_default();
    let env_sdir = env_of(&env, "PI_CODING_AGENT_SESSION_DIR").unwrap_or_default();
    let argv = argv_of(pid, fallback_args);
    let mut adir: Option<Bytes> = None;
    let mut sroot: Option<Bytes> = None;
    let mut sessarg: Option<Bytes> = None;
    let mut sessid: Option<Bytes> = None;
    let mut forkarg: Option<Bytes> = None;
    let (mut cont, mut resume, mut nosess) = (false, false, false);
    let mut i = 1usize;
    while i < argv.len() {
        let a = argv[i].as_slice();
        let mut val: Option<&[u8]> = None;
        let mut key = a;
        if let Some(eq) = a.iter().position(|&c| c == b'=') {
            key = &a[..eq];
            val = Some(&a[eq + 1..]);
        }
        match key {
            b"--" => break,
            b"--agent-dir" => {
                if let Some(v) = val {
                    adir = Some(v.to_vec());
                } else if i + 1 < argv.len() {
                    adir = Some(argv[i + 1].clone());
                    i += 1;
                }
            }
            b"--session-dir" => {
                if let Some(v) = val {
                    sroot = Some(v.to_vec());
                } else if i + 1 < argv.len() {
                    sroot = Some(argv[i + 1].clone());
                    i += 1;
                }
            }
            b"--session" => {
                if let Some(v) = val {
                    sessarg = Some(v.to_vec());
                } else if i + 1 < argv.len() {
                    sessarg = Some(argv[i + 1].clone());
                    i += 1;
                }
            }
            b"--session-id" => {
                if let Some(v) = val {
                    sessid = Some(v.to_vec());
                } else if i + 1 < argv.len() {
                    sessid = Some(argv[i + 1].clone());
                    i += 1;
                }
            }
            b"--fork" => {
                if let Some(v) = val {
                    forkarg = Some(v.to_vec());
                } else if i + 1 < argv.len() {
                    forkarg = Some(argv[i + 1].clone());
                    i += 1;
                }
            }
            b"-c" | b"--continue" => cont = true,
            b"-r" | b"--resume" => resume = true,
            b"--no-session" => nosess = true,
            _ => {}
        }
        i += 1;
    }
    let adir_b = {
        let p = adir.unwrap_or_else(|| if !env_adir.is_empty() { env_adir.clone() } else { sh::path(&[&phome, b"/.pi/agent"]) });
        abs(cwd, &p, &phome)
    };
    let mut explicit = false;
    let sroot_b = if let Some(p) = sroot {
        explicit = true;
        abs(cwd, &p, &phome)
    } else if !env_sdir.is_empty() {
        explicit = true;
        abs(cwd, &env_sdir, &phome)
    } else {
        let mut r = serde_json::from_slice::<serde_json::Value>(&std::fs::read(sh::os(&sh::path(&[&adir_b, b"/settings.json"]))).unwrap_or_default())
            .ok()
            .and_then(|v| v.get("sessionDir").and_then(|x| x.as_str()).map(|s| s.as_bytes().to_vec()));
        let r2 = serde_json::from_slice::<serde_json::Value>(&std::fs::read(sh::os(&sh::path(&[cwd, b"/.pi/settings.json"]))).unwrap_or_default())
            .ok()
            .and_then(|v| v.get("sessionDir").and_then(|x| x.as_str()).map(|s| s.as_bytes().to_vec()));
        if r2.is_some() {
            r = r2;
        }
        if let Some(p) = r {
            explicit = true;
            abs(cwd, &p, &phome)
        } else {
            sh::path(&[&adir_b, b"/sessions"])
        }
    };
    out.adir = adir_b;
    out.sdir = sroot_b;
    if nosess {
        out.no_session = true;
        return out;
    }
    let dir = if explicit {
        out.sdir.clone()
    } else {
        let c = cwd.strip_prefix(b"/").unwrap_or(cwd);
        let mut slug = Vec::with_capacity(c.len());
        for &ch in c {
            slug.push(if ch == b'/' || ch == b'\\' || ch == b':' { b'-' } else { ch });
        }
        sh::path(&[&out.sdir, b"/--", &slug, b"--"])
    };
    let tname = title_name(title, cwd);
    let mut f: Option<Bytes> = None;
    if let Some(sa) = sessarg {
        if sa.starts_with(b"/") {
            if sh::is_file(&sa) {
                f = Some(sa.clone());
            }
        } else if sa.contains(&b'/') || sh::is_file(&sh::path(&[cwd, b"/", &sa])) {
            let p = sh::path(&[cwd, b"/", &sa]);
            if sh::is_file(&p) {
                f = Some(p);
            }
        } else if re("^[A-Za-z0-9._-]+$").is_match(&sa) {
            f = find_id(&dir, &sa, cwd);
            if f.is_none() && sh::is_dir(&out.sdir) {
                for d in sh::glob(&out.sdir, b"", b"", false) {
                    if !sh::is_dir(&d) {
                        continue;
                    }
                    if let Some(x) = find_id(&d, &sa, b"") {
                        f = Some(x);
                        break;
                    }
                }
            }
        }
        if let Some(x) = f {
            take_file(&mut out, x, b"argv", true);
        } else if re("^[A-Za-z0-9._-]+$").is_match(&sa) {
            out.sid = sa;
            out.how = b"argv".to_vec();
            out.exact = true;
        }
    } else if let Some(si) = sessid.filter(|s| re("^[A-Za-z0-9._-]+$").is_match(s)) {
        if let Some(x) = find_id(&dir, &si, cwd) {
            take_file(&mut out, x, b"argv", true);
        } else {
            out.sid = si;
            out.how = b"argv".to_vec();
            out.exact = true;
        }
    }
    if out.file.is_empty() && out.sid.is_empty() {
        if let Some(tn) = tname {
            if let Some(x) = find_name(&dir, &tn, cwd) {
                take_file(&mut out, x, b"title", true);
            }
        }
    }
    if out.file.is_empty() && out.sid.is_empty() {
        if forkarg.is_some() {
            if let Some(x) = recent_file(&dir, start, cwd) {
                take_file(&mut out, x, b"fork", true);
            } else if let Some(x) = newest_file(&dir, cwd) {
                take_file(&mut out, x, b"fork", false);
            }
        } else if cont {
            if let Some(x) = newest_file(&dir, cwd) {
                take_file(&mut out, x, b"continue", true);
            }
        } else if resume {
            if let Some(x) = recent_file(&dir, start, cwd) {
                take_file(&mut out, x, b"resume", true);
            } else if let Some(x) = newest_file(&dir, cwd) {
                take_file(&mut out, x, b"resume", false);
            }
        } else if start.is_some() {
            if let Some(x) = recent_file(&dir, start, cwd) {
                take_file(&mut out, x, b"new", true);
            } else if let Some(x) = newest_file(&dir, cwd) {
                take_file(&mut out, x, b"recent", false);
            }
        } else if let Some(x) = newest_file(&dir, cwd) {
            take_file(&mut out, x, b"recent", false);
        }
    }
    if !sh::is_file(&out.file) {
        out.file = Vec::new();
    }
    out
}

impl G {
    /// pi_look PID PANE -> PI_CTX, PI_UPD for PID. The footer gives the percent of Pi's window
    /// used; the session JSONL's mtime says when its last turn was written.
    pub fn pi_look(&mut self, pid: &[u8], pane: &[u8]) {
        if !re("^[0-9]+$").is_match(pid) {
            return;
        }
        let now = sh::seconds();
        if let Some(&at) = self.pi_at.get(pid) {
            if now - at < 30 {
                return;
            }
        }
        self.pi_at.insert(pid.to_vec(), now);
        self.pi_ctx.remove(pid);
        self.pi_upd.remove(pid);
        let cap = sh::tm(&[b"capture-pane", b"-p", b"-t", pane]).out;
        // The footer's figure, in its last three lines: an extension's status line can sit under it.
        let fl: Vec<Bytes> = sh::mapfile(&cap).into_iter().filter(|l| !re("^[[:space:]]*$").is_match(l)).collect();
        if let Some(l) = fl.iter().rev().take(3).find_map(|l| footer_left(l)) {
            self.pi_ctx.insert(pid.to_vec(), l.to_string().into_bytes());
        }
        let uid = self.t.uid.get(pid).cloned().unwrap_or_default();
        if uid != self.uid {
            return;
        }
        let title = sh::cmdsub(&sh::tm(&[b"display-message", b"-p", b"-t", pane, b"#{pane_title}"]).out);
        let cwd = proc_cwd(pid);
        let loc = locate(pid, &cwd, &title, None, self.t.args_of(pid), &self.home);
        if !loc.file.is_empty() && sh::is_file(&loc.file) {
            self.pi_upd.insert(pid.to_vec(), stat_mtime(&loc.file).to_string().into_bytes());
        }
    }
}

/// A footer line's percent used, as percent left: "0.3%/1.0M" or "155K (15.5%)", never its
/// cache-hit rate (CH85.3%), a bare percent or "?/1.0M" (pi_look's ctx)
pub fn footer_left(line: &[u8]) -> Option<i64> {
    let mm = re(r"(^|[[:space:]])([0-9]{1,3}([.][0-9]+)?)%/|\(([0-9]{1,3}([.][0-9]+)?)%\)").matches(line)?;
    let pct = if mm[2].is_empty() { &mm[4] } else { &mm[2] };
    let p = std::str::from_utf8(pct).ok()?.parse::<f64>().ok()?;
    Some((100 - (p + 0.5).floor() as i64).clamp(0, 100))
}



#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn footer_left_reads_pi_percent() {
        assert_eq!(footer_left(b"155K (15.5%) \xe2\x80\xa2 147 tok/s   deepseek-v4.1-flash"), Some(84));
        assert_eq!(footer_left(b"\xe2\x86\x913.1k \xe2\x86\x9324 $0.006 0.3%/1.0M (auto)  model"), Some(100));
        assert_eq!(footer_left(b"100K (100%)"), Some(0));
        assert_eq!(footer_left(b"no percentage here"), None);
        assert_eq!(footer_left(b"\xe2\x86\x913.1k R12k CH85.3% 54.1%/1.0M (auto)  model"), Some(46));
        assert_eq!(footer_left(b"?/1.0M (auto)  model"), None);
        assert_eq!(footer_left(b"i3: build 40% done"), None);
        assert_eq!(footer_left(b"567K (54.1%) \xe2\x80\xa2 232 tok/s     (radius) model \xe2\x80\xa2 high"), Some(46));
    }

    /// pi_look's figure, bash's own: its last three lines, from the bottom, each shape
    #[test]
    fn pi_look_figure_as_bash() {
        crate::compat::tests::setup();
        let src = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../scripts/panel.sh")).unwrap();
        let ctx = src.lines().find(|l| l.trim_start().starts_with("local ctx='")).expect("pi_look's ctx").trim_start().to_string();
        let f = format!("f() {{ {ctx}\nlocal pct=\"\" l\nlocal -a FL=()\nmapfile -t FL < <(printf '%s\\n' \"$1\" | grep -v '^[[:space:]]*$' | tail -n 3)\nfor ((l = ${{#FL[@]}} - 1; l >= 0; l--)); do [[ ${{FL[l]}} =~ $ctx ]] && {{ pct=${{BASH_REMATCH[2]:-${{BASH_REMATCH[4]}}}}; break; }}; done\n[[ -n $pct ]] && awk -v p=\"$pct\" 'BEGIN {{ n = 100 - int(p + 0.5); if (n < 0) n = 0; if (n > 100) n = 100; printf \"%d\", n }}'; }}\nf \"$1\"; true");
        for c in [
            "/tmp/pi\n0.3%/1.0M (auto)  model",
            "/tmp/pi\n567K (54.1%) \u{2022} 232 tok/s   (radius) model \u{2022} high\ni3: 1 open \u{b7} 1 agent \u{b7} 1 script",
            "/tmp/pi\nR12k CH85.3% 12.5%/1.0M (auto)  model\ni3: build 40% done",
            "/tmp/pi\n?/1.0M (auto)  model\ni3: 1 open",
            "x 9.9%/1M\n/tmp/pi\nno figure\nstatus",
            "100K (100%)",
            "",
        ] {
            let theirs = crate::compat::tests::bash(&f, &[c.as_bytes()]);
            let fl: Vec<Bytes> = sh::here(c.as_bytes()).into_iter().filter(|l| !re("^[[:space:]]*$").is_match(l)).collect();
            let ours = fl.iter().rev().take(3).find_map(|l| footer_left(l)).map(|n| n.to_string()).unwrap_or_default();
            assert_eq!(ours.as_bytes(), theirs.as_slice(), "{:?}", c);
        }
    }

    #[test]
    fn locate_finds_a_named_session_in_an_explicit_store() {
        crate::compat::tests::setup();
        let root = std::env::temp_dir().join(format!("pi-locate-{}-{}", std::process::id(), sh::time_s()));
        let store = root.join("sessions");
        std::fs::create_dir_all(&store).unwrap();
        let cwd = std::fs::canonicalize(&root).unwrap();
        let cwd_b = cwd.to_string_lossy().as_bytes().to_vec();
        let base = cwd.file_name().unwrap().to_string_lossy().to_string();
        let id = "01a2b446-bb91-71d9-8970-3d349bcb0a6a";
        let file = store.join(format!("2026-12-26T21-34-24-145Z_{}.jsonl", id));
        let mut f = std::fs::File::create(&file).unwrap();
        writeln!(f, "{{\"type\":\"session\",\"version\":3,\"id\":\"{}\",\"timestamp\":\"2026-12-26T21:34:24.145Z\",\"cwd\":\"{}\"}}", id, cwd.to_string_lossy()).unwrap();
        writeln!(f, "{{\"type\":\"session_info\",\"id\":\"x\",\"parentId\":null,\"timestamp\":\"2026-12-26T21:35:32.797Z\",\"name\":\"Demo\"}}").unwrap();
        drop(f);
        let mut child = std::process::Command::new("sleep")
            .arg("30")
            .current_dir(&cwd)
            .env("PI_CODING_AGENT_SESSION_DIR", &store)
            .spawn()
            .unwrap();
        let pid = child.id().to_string().into_bytes();
        let title = format!("π - Demo - {}", base);
        // wait until the child has exec'd with its environment (under load spawn can return before /proc shows it)
        for _ in 0..100 {
            if env_of(&environ(&pid), "PI_CODING_AGENT_SESSION_DIR").is_some() {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        let loc = locate(&pid, &cwd_b, title.as_bytes(), None, b"", b"/nonexistent");
        let _ = child.kill();
        let _ = child.wait();
        assert_eq!(loc.file, file.to_string_lossy().as_bytes().to_vec());
        assert_eq!(loc.sid, id.as_bytes().to_vec());
        assert_eq!(loc.how, b"title".to_vec());
        assert!(loc.exact);
        assert_eq!(loc.sdir, store.to_string_lossy().as_bytes().to_vec());
        let _ = std::fs::remove_dir_all(&root);
    }
}

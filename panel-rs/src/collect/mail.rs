//! What draw reads beside the panes: scripts/panel.sh's intros_look, messages and links_saves,
//! ported line for line (bash names in the comments). Their awk, find, wc, grep, paste and jq
//! are reads of the same files; tmux's @revive-interval is asked as bash asks it. Whether a
//! link works is gather's (LUP, remote_panes).

use super::sh::{self, Bytes};
use super::{m, n, G};
use crate::compat::{clean, re, strftime, substr};
use crate::render::{cat, B, BBLU, BCYN, BGRN, BLINK, BMAG, BRED, BWHT, BYEL, GRY, R};
use std::collections::{HashMap, HashSet};

/// `read -r v <FILE`, and whether it succeeded: a first line with no newline still sets v, but
/// read fails (so `read ... && X` skips X)
fn read_ok(f: &[u8]) -> Option<Bytes> {
    let d = std::fs::read(sh::os(f)).ok()?;
    let nl = d.iter().position(|&c| c == b'\n')?;
    Some(sh::read_ws(&d[..nl], 1, b" \t\n").remove(0))
}

/// remote_intros -> RINTROS: access waiting on a linked computer whose link works, as its
/// check-in last listed it (agent-say's poller writes links/HOST/intros: ID FROM TO HELD CREATED,
/// by tabs), each (HOST, ID, FROM, TO). Not while its link isn't working: that list is stale. G
/// answers them.
pub fn remote_intros(astate: &[u8], lup: &std::collections::BTreeMap<Bytes, Bytes>) -> Vec<[Bytes; 4]> {
    const NRE: &str = "^[A-Za-z0-9][A-Za-z0-9_.:+=-]*@[A-Za-z0-9][A-Za-z0-9._-]*$";
    let mut v = Vec::new();
    for d in crate::compat::glob_dirs(&sh::path(&[astate, b"/links"])) {
        let h = sh::basename_dir(&d);
        if !(sh::is_file(&sh::path(&[&d, b"on"])) && lup.get(&h).map(|x| x.as_slice()) == Some(b"1") && m(super::HOST_RE, &h)) {
            continue;
        }
        // head -n 50 | while IFS=$'\t' read -r id f t n c || [[ -n $id ]] (read drops NULs)
        let data = std::fs::read(sh::os(&sh::path(&[&d, b"intros"]))).unwrap_or_default();
        for l in sh::mapfile(&data).into_iter().take(50) {
            let l: Bytes = l.into_iter().filter(|&c| c != 0).collect();
            let r = sh::read_ws(&l, 5, b"\t");
            if r[0].is_empty() {
                // the last line, with no newline and nothing in its first field: read failed
                continue;
            }
            if m("^[0-9a-f]{32}$", &r[0]) && m(NRE, &r[1]) && m(NRE, &r[2]) && m("^[0-9]{1,6}$", &r[3]) && m("^[0-9]{1,12}$", &r[4]) {
                v.push([h.clone(), r[0].clone(), r[1].clone(), r[2].clone()]);
            }
        }
    }
    v
}

impl G {
    /// intros_look -> INTROS: who waits for access (G), each introduction's sender
    pub fn intros_look(&mut self) -> Vec<Bytes> {
        let mut v = Vec::new();
        for d in crate::compat::glob_dirs(&sh::path(&[&self.astate, b"/intros"])) {
            let f = sh::path(&[&d, b"from"]);
            if sh::is_file(&f) {
                if let Some(x) = read_ok(&f) {
                    v.push(x);
                }
            }
        }
        // And on a linked computer whose link works (remote_intros): its sender as NAME@LINK,
        // for its row there, when just one of that computer's panes has that name (the
        // computer's name for itself in it isn't the link's).
        for [h, _, f, _] in remote_intros(&self.astate, &self.lup) {
            // ${f%@*}
            let f = match f.iter().rposition(|&c| c == b'@') {
                Some(i) => f[..i].to_vec(),
                None => f,
            };
            let k = (0..self.p.host.len()).filter(|&i| self.p.host[i] == h && self.p.name.get(i) == Some(&f)).count();
            if k == 1 {
                v.push(cat(&[&f, b"@", &h]));
            }
        }
        v
    }

    /// messages -> MSG, MOLD, MWAIT, INTRO_ON: the message center's lines
    pub fn messages(&mut self) -> (Vec<Bytes>, i64, i64, Bytes) {
        let mut msg: Vec<Bytes> = Vec::new();
        let mut wait: Vec<Bytes> = Vec::new();
        let mut oldm: Vec<Bytes> = Vec::new();
        let mut asks_d: Vec<Bytes> = Vec::new();
        let mut asks: HashSet<Bytes> = HashSet::new();
        let mut shown: HashSet<Bytes> = HashSet::new();
        let mut intro_on = b"0".to_vec();
        for d in crate::compat::glob_dirs(&sh::path(&[&self.astate, b"/intros"])) {
            if !sh::is_file(&sh::path(&[&d, b"from"])) {
                continue;
            }
            intro_on = b"1".to_vec();
            asks_d.push(d.clone());
            let c = sh::head1(&sh::path(&[&d, b"created"]));
            if m("^[0-9]{1,12}$", &c) {
                asks.insert(c);
            }
        }
        // And on a linked computer: G lists those too.
        if !remote_intros(&self.astate, &self.lup).is_empty() {
            intro_on = b"1".to_vec();
        }
        const HRE: &str = "^## \\[([^ ]+) -> ([^ ]+) ([^]]+)\\] #([^ ]+)(.*)$";
        if sh::is_file(&self.amail) {
            let data = std::fs::read(sh::os(&self.amail)).unwrap_or_default();
            // tail -n 600 | awk '/^## \[/{h=$0; getline b; print h "\t" b}' | tail -n 40
            let ls = sh::split_lines(sh::tail_n(&data, 600));
            let mut pairs: Vec<Bytes> = Vec::new();
            let mut b: &[u8] = b"";
            let mut i = 0;
            while i < ls.len() {
                if ls[i].starts_with(b"## [") {
                    let h = ls[i];
                    if i + 1 < ls.len() {
                        b = ls[i + 1];
                        i += 1;
                    }
                    pairs.push(cat(&[h, b"\t", b]));
                }
                i += 1;
            }
            let start = pairs.len().saturating_sub(40);
            let (mut hh, mut bs): (Vec<Bytes>, Vec<Bytes>) = (Vec::new(), Vec::new());
            let mut last: HashMap<Bytes, usize> = HashMap::new();
            for p in &pairs[start..] {
                // IFS=$'\t' read -r h b
                let f = sh::read_ws(p, 2, b"\t");
                let (h, b) = (clean(&f[0]), clean(&f[1]));
                let Some(mm) = re(HRE).matches(&h) else { continue };
                let k = cat(&[&mm[1], b" ", &mm[2], b" ", &mm[4]]);
                if let Some(&j) = last.get(&k) {
                    hh[j] = Vec::new(); // superseded
                }
                last.insert(k, hh.len());
                hh.push(h);
                bs.push(b);
            }
            for i in 0..hh.len() {
                if hh[i].is_empty() {
                    continue;
                }
                let Some(mm) = re(HRE).matches(&hh[i]) else { continue };
                let (from, to, when, id, rest, b) = (&mm[1], &mm[2], &mm[3], &mm[4], &mm[5], &bs[i]);
                // Written in UTC (agent-say's date -u): shown in this computer's time.
                let when = match crate::collect::agents::iso_epoch(when) {
                    Some(e) => strftime(b"%H:%M", e),
                    None => substr(when, 11, Some(5)).unwrap_or_default(),
                };
                // c=${id#h} c=${c%%.*} c=${c:-x}
                let c = id.strip_prefix(b"h").unwrap_or(id);
                let c = match c.iter().position(|&x| x == b'.') {
                    Some(p) => &c[..p],
                    None => c,
                };
                let c: Bytes = if c.is_empty() { b"x".to_vec() } else { c.to_vec() };
                let arrow = "→".as_bytes();
                if rest.as_slice() == b" (held: waiting for access)" && asks.contains(&c) {
                    shown.insert(c);
                    wait.push(cat(&[GRY, &when, R, b" ", B, BYEL, BLINK, "⚑".as_bytes(), R, b" ", B, BMAG, b"waiting for [G]rant access", R, b" ", BWHT, from, R, GRY, arrow, R, BWHT, to, R, b" ", GRY, "· ".as_bytes(), b, R]));
                } else if sh::contains(rest, b"NOT DELIVERED") {
                    // why=${rest#*NOT DELIVERED: } why=${why%)}
                    let p = rest.windows(15).position(|w| w == b"NOT DELIVERED: ");
                    let mut why: Bytes = match p {
                        Some(i) => rest[i + 15..].to_vec(),
                        None => rest.to_vec(),
                    };
                    if why.ends_with(b")") {
                        why.pop();
                    }
                    if sh::contains(&why, b"has changed since it was given permission") {
                        let t = match to.iter().rposition(|&x| x == b'@') {
                            Some(i) => &to[..i],
                            None => &to[..],
                        };
                        why = cat(&[t, b" has changed since it was allowed"]);
                    }
                    let why = substr(&why, 0, Some(60)).unwrap_or_default();
                    msg.push(cat(&[GRY, &when, R, b" ", BRED, "✗".as_bytes(), R, b" ", BWHT, from, R, GRY, arrow, R, BWHT, to, R, b" ", BRED, b"not delivered: ", &why, R, b" ", GRY, "· ".as_bytes(), b, R]));
                } else if rest.starts_with(b" (held") {
                    msg.push(cat(&[GRY, &when, R, b" ", BYEL, "⏸".as_bytes(), R, b" ", BWHT, from, R, GRY, arrow, R, BWHT, to, R, b" ", BYEL, "held ·".as_bytes(), R, b" ", GRY, b, R]));
                } else {
                    msg.push(cat(&[GRY, &when, R, b" ", BGRN, "✉".as_bytes(), R, b" ", BWHT, from, R, GRY, arrow, R, BWHT, to, R, b" ", GRY, b, R]));
                }
            }
            if msg.len() > 4 {
                let k = msg.len() - 4;
                oldm = msg[..k].to_vec();
                msg = msg[k..].to_vec();
            }
        }
        // One waiting whose held rows are older than the ones read: from its introduction instead.
        for d in &asks_d {
            let c = sh::head1(&sh::path(&[d, b"created"]));
            if !c.is_empty() && shown.contains(&c) {
                continue;
            }
            let f = clean(&sh::head1(&sh::path(&[d, b"from"])));
            let t = clean(&sh::head1(&sh::path(&[d, b"to"])));
            let b = clean(&sh::cmdsub(&sh::head_c(&sh::path(&[d, b"intro"]), 200)));
            let when = if m("^[0-9]{1,12}$", &c) {
                // printf -v when '%(%H:%M)T' "$c": this computer's time
                strftime(b"%H:%M", n(&c))
            } else {
                b"--:--".to_vec()
            };
            let tail = if b.is_empty() { Vec::new() } else { cat(&[b" ", GRY, "· ".as_bytes(), &b, R]) };
            wait.push(cat(&[GRY, &when, R, b" ", B, BYEL, BLINK, "⚑".as_bytes(), R, b" ", B, BMAG, b"waiting for [G]rant access", R, b" ", BWHT, &f, R, GRY, "→".as_bytes(), R, BWHT, &t, R, &tail]));
        }
        if wait.len() > 3 {
            let more = wait.len() - 2;
            wait.truncate(2);
            wait.push(cat(&[B, BYEL, BLINK, "⚑".as_bytes(), R, b" ", B, BMAG, more.to_string().as_bytes(), b" more waiting for [G]rant access", R]));
        }
        if wait.is_empty() && msg.is_empty() {
            msg.push(cat(&[GRY, b" no messages yet \xc2\xb7 ask an agent to use agent-say", R]));
        }
        let mold = oldm.len() as i64;
        let mwait = if wait.is_empty() { -1 } else { mold };
        let mut all = oldm;
        all.extend(wait);
        all.extend(msg);
        // Approved: allow lines within their day.
        let mut ttl = sh::env("AGENT_SAY_SESSION_TTL").filter(|v| !v.is_empty()).unwrap_or_else(|| b"86400".to_vec());
        if !m("^[1-9][0-9]{0,9}$", &ttl) {
            ttl = b"86400".to_vec();
        }
        // with a minute left, as G lists them
        let c = self.now() - n(&ttl) + 59;
        // awk '$6 ~ /^[0-9]+$/ && $6 > c {n += $1 == "allow"; d += $1 == "deny"} END {print n + 0, d + 0}' grants
        // Declined ones too: G lists them, to clear one.
        let (mut gn, mut dn) = (0i64, 0i64);
        if let Ok(d) = std::fs::read(sh::os(&sh::path(&[&self.astate, b"/grants"]))) {
            for l in sh::split_lines(&d) {
                let f: Vec<&[u8]> = l.split(|x| *x == b' ' || *x == b'\t').filter(|x| !x.is_empty()).collect();
                let k = f.first().copied().unwrap_or_default();
                if k == b"allow" || k == b"deny" {
                    if let Some(s6) = f.get(5) {
                        if m("^[0-9]+$", s6) && std::str::from_utf8(s6).ok().and_then(|x| x.parse::<f64>().ok()).is_some_and(|v| v > c as f64) {
                            if k == b"allow" {
                                gn += 1;
                            } else {
                                dn += 1;
                            }
                        }
                    }
                }
            }
        }
        if dn != 0 {
            intro_on = b"1".to_vec();
        }
        if gn != 0 {
            intro_on = b"1".to_vec();
            all.push(cat(&[BGRN, "✓".as_bytes(), R, b" ", GRY, gn.to_string().as_bytes(), " approved · ".as_bytes(), R, BBLU, b"[", B, BYEL, b"G", R, BBLU, b"]", R, GRY, b" to see", R]));
        }
        // Only ones still being tried: their process rewrites msg.X.err every 2 s, and one a
        // reboot or logout ended (nothing touched in 5 minutes) is no longer waiting.
        // find "$ASTATE/queue" -maxdepth 1 -name 'msg.*' -mmin -5, msg.X and msg.X.err as one
        let mut live: HashSet<Bytes> = HashSet::new();
        if let Ok(rd) = std::fs::read_dir(sh::os(&sh::path(&[&self.astate, b"/queue"]))) {
            for e in rd.flatten() {
                let nm = e.file_name().into_encoded_bytes();
                let fresh = e.metadata().ok().and_then(|md| md.modified().ok()).is_some_and(|t| t.elapsed().map_or(true, |age| age.as_secs() < 300));
                if nm.starts_with(b"msg.") && fresh {
                    live.insert(nm.strip_suffix(b".err").unwrap_or(&nm).to_vec());
                }
            }
        }
        let qn = live.len();
        if qn != 0 {
            all.push(cat(&[BYEL, "⧗ ".as_bytes(), qn.to_string().as_bytes(), b" queued, waiting for a busy pane", R]));
        }
        (all, mold, mwait, intro_on)
    }

    /// links_saves -> SIDE: saves, then links
    pub fn links_saves(&mut self) -> Vec<Bytes> {
        let mut side: Vec<Bytes> = Vec::new();
        // last=$(cd -P "$DIR/last" && pwd)
        let lp = sh::path(&[&self.dir, b"/last"]);
        let last: Bytes = if sh::is_dir(&lp) { std::fs::canonicalize(sh::os(&lp)).map(|p| p.into_os_string().into_encoded_bytes()).unwrap_or_default() } else { Vec::new() };
        // The folders in snapshots/ (dot ones too, no links)
        let mut cnt = 0;
        if let Ok(rd) = std::fs::read_dir(sh::os(&sh::path(&[&self.dir, b"/snapshots"]))) {
            for e in rd.flatten() {
                let p = e.path();
                if p.is_dir() && !p.is_symlink() {
                    cnt += 1;
                }
            }
        }
        let iv = sh::opt(b"@revive-interval", b"60");
        let sj = sh::path(&[&last, b"/state.json"]);
        if !last.is_empty() && sh::is_file(&sj) {
            let d = std::fs::read(sh::os(&sj)).unwrap_or_default();
            let l = super::jq::saved(&d).unwrap_or_default();
            let first = l.split('\n').next().unwrap_or("").as_bytes().to_vec();
            let f = sh::read_ws(&first, 2, b"\t");
            let (at, reason) = (clean(&f[0]), clean(&f[1]));
            side.push(cat(&[BCYN, "▓ SAVED".as_bytes(), R, b" ", BWHT, &substr(&at, 11, Some(8)).unwrap_or_default(), R, b" ", GRY, b"(", &reason, b")", R]));
        } else {
            side.push(cat(&[BCYN, "▓ SAVED".as_bytes(), R, b" ", GRY, b" never", R]));
        }
        side.push(cat(&[GRY, b"  ", cnt.to_string().as_bytes(), " kept · every ".as_bytes(), &iv, "s · on detach".as_bytes(), R]));
        for d in crate::compat::glob_dirs(&sh::path(&[&self.astate, b"/links"])) {
            if !sh::is_file(&sh::path(&[&d, b"on"])) {
                continue;
            }
            let h = sh::basename_dir(&d);
            let up = self.lup.get(&h).map(|v| v.as_slice()) == Some(b"1");
            let h = clean(&h);
            // names=$(grep -c . "$d/names")
            let names: Bytes = match std::fs::read(sh::os(&sh::path(&[&d, b"names"]))) {
                Ok(x) => sh::split_lines(&x).iter().filter(|l| !l.is_empty()).count().to_string().into_bytes(),
                Err(_) => Vec::new(),
            };
            let mut mode: Bytes = Vec::new();
            if sh::is_file(&sh::path(&[&d, b"read-only"])) {
                mode.extend(cat(&[b" ", BYEL, "· read-only".as_bytes(), R]));
            }
            let al_f = sh::path(&[&d, b"allow"]);
            if sh::is_file(&al_f) {
                // al=$(head -c 200 allow | paste -sd, -)
                let raw = sh::head_c(&al_f, 200);
                let al = clean(&sh::split_lines(&raw).join(&b','));
                mode.extend(cat(&[b" ", BYEL, "· only ".as_bytes(), &substr(&al, 0, Some(40)).unwrap_or_default(), R]));
            }
            // Access waiting on that computer, as its check-in last counted it (agent-say's poller
            // writes it): a count here, only while linked; G lists them (remote_intros).
            // Right after the name, so a narrow panel cuts the rest, not it.
            // read -r wn <"$d/waiting"; [[ $wn =~ ^[1-9][0-9]{0,5}$ ]] || wn=""
            let wn = sh::read_ws(&sh::read_line(&sh::path(&[&d, b"waiting"])).unwrap_or_default(), 1, b" \t\n").remove(0);
            let wn_ok = wn.len() <= 6 && crate::render::panes::all_digits(&wn) && wn[0] != b'0';
            let wait: Bytes = if wn_ok { cat(&[b" ", BYEL, "· ⚑ ".as_bytes(), &wn, b" awaiting approval", R]) } else { Vec::new() };
            // Working or not, as gather found it (LUP, as the heading in PANES says). Not: B makes
            // it again, and its list says why it isn't.
            if up {
                let nm = if names.is_empty() { b"0".to_vec() } else { names };
                side.push(cat(&[BGRN, "●".as_bytes(), R, b" ", BWHT, &h, R, &wait, &mode, b" ", GRY, "· linked · ".as_bytes(), &nm, b" names", R]));
            } else {
                side.push(cat(&[BRED, "●".as_bytes(), R, b" ", BWHT, &h, R, &mode, b" ", GRY, "· not connected ·".as_bytes(), R, b" ", BBLU, b"[", B, BYEL, b"B", R, BBLU, b"]", R, BWHT, b"ridge", R]));
            }
        }
        for d in crate::compat::glob_dirs(&sh::path(&[&self.astate, b"/peers"])) {
            if !sh::is_dir(&d) {
                continue;
            }
            let h = clean(&sh::basename_dir(&d));
            if self.young(&sh::path(&[&d, b"alive"])) {
                side.push(cat(&[BGRN, "◌".as_bytes(), R, b" ", BWHT, &h, R, b" ", GRY, "· checks in here".as_bytes(), R]));
            }
        }
        // ssh connections in panes that aren't linked yet: offered for linking with B.
        let mut seen: Vec<Bytes> = Vec::new();
        let ridge = |h: &[u8], w: &[u8]| cat(&[BYEL, "◇".as_bytes(), R, b" ", BWHT, h, R, b" ", GRY, "· ssh in ".as_bytes(), w, " ·".as_bytes(), R, b" ", BBLU, b"[", B, BYEL, b"B", R, BBLU, b"]", R, BWHT, b"ridge?", R]);
        let linked = |g: &G, h: &[u8]| sh::is_file(&sh::path(&[&g.astate, b"/links/", h, b"/on"]));
        for i in 0..self.p.ssh.len() {
            let h = self.p.ssh[i].clone();
            if h.is_empty() || seen.contains(&h) {
                continue;
            }
            seen.push(h.clone());
            if linked(self, &h) {
                continue;
            }
            let w = if self.p.name[i].is_empty() { self.p.loc[i].clone() } else { self.p.name[i].clone() };
            side.push(ridge(&h, &w));
        }
        for i in 0..self.x_ssh.len() {
            let h = self.x_ssh[i].clone();
            if seen.contains(&h) {
                continue;
            }
            seen.push(h.clone());
            if linked(self, &h) {
                continue;
            }
            side.push(ridge(&h, &self.x_where[i]));
        }
        if side.len() <= 2 {
            side.push(cat(&[GRY, "  no links · ssh to a host and press B".as_bytes(), R]));
        }
        side
    }
}

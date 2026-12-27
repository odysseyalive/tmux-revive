//! The question: scripts/panel.sh draw_question, qhi and question_parts (plan Phase 1.3, step
//! 6). The screen and its coloured capture come from the snapshot, as bash's pane_screen gives
//! them under REVIVE_PANEL_SNAP; while answering, from QL.

use super::panes::sub;
use super::*;
use crate::compat::{blen, clean, itoa, re, read_split, Bytes};

/// The tab bar's line: `^[[:space:]]*←.*→[[:space:]]*$`
const TABBAR: &str = "^[[:space:]]*←.*→[[:space:]]*$";
/// An OpenCode choice, in its box's ┃: qhi's `oc`
const OC_CHOICE: &str = r"^([[:space:]]*┃[[:space:]]*)([0-9]+\.[[:space:]]+)[^[:space:]]";

/// fg_at COLOURED-LINE A B -> (FGA, FGB): the text colour (its SGR codes, empty for the default)
/// at characters A and B of the line's text; "?" and "!" when the text is shorter
pub fn fg_at(line: &[u8], a: i64, b: i64) -> (Bytes, Bytes) {
    let sgr = re("^\x1b\\[([0-9;:]*)m");
    let mut s: Bytes = line.to_vec();
    let (mut pos, mut fg) = (0i64, Bytes::new());
    let (mut fga, mut fgb) = (b"?".to_vec(), b"!".to_vec());
    while !s.is_empty() && pos <= b {
        if let Some(m) = sgr.matches(&s) {
            s = sub(&s, blen(&m[0]), None);
            let codes: &[u8] = if m[1].is_empty() { b"0" } else { &m[1] };
            let mut p = read_split(codes, b';');
            if p.is_empty() {
                p = vec![b"0".to_vec()];
            }
            let at = |c: usize| -> Bytes { p.get(c).cloned().unwrap_or_default() };
            let mut c = 0usize;
            while c < p.len() {
                let pc = p[c].as_slice();
                match pc {
                    b"" | b"0" | b"39" => fg.clear(),
                    b"30" | b"31" | b"32" | b"33" | b"34" | b"35" | b"36" | b"37" | b"90" | b"91" | b"92" | b"93" | b"94" | b"95" | b"96" | b"97" => fg = pc.to_vec(),
                    _ if pc.starts_with(b"38:") => fg = pc.to_vec(),
                    b"38" => {
                        if at(c + 1) == b"5" {
                            fg = cat(&[b"38;5;", &at(c + 2)]);
                            c += 2;
                        } else if at(c + 1) == b"2" {
                            fg = cat(&[b"38;2;", &at(c + 2), b";", &at(c + 3), b";", &at(c + 4)]);
                            c += 4;
                        }
                    }
                    b"48" | b"58" => {
                        if at(c + 1) == b"5" {
                            c += 2;
                        } else if at(c + 1) == b"2" {
                            c += 4;
                        }
                    }
                    _ => {}
                }
                c += 1;
            }
        } else {
            let first = sub(&s, 0, Some(1));
            if first == b"\x1b" {
                s = sub(&s, 1, None); // any other escape: not text
                continue;
            }
            if pos == a {
                fga = fg.clone();
            }
            if pos == b {
                fgb = fg.clone();
            }
            s = sub(&s, 1, None);
            pos += 1;
        }
    }
    (fga, fgb)
}

impl Ctx {
    /// draw_question LINES: only the dialog at the bottom of its screen, bright
    pub fn draw_question(&mut self, lines: i64) {
        let id = self.p.sel_id();
        let name = self.p.sel_name();
        let host = self.p.sel_host();
        // Focused, or answering, its title says so; its band stays magenta, the asking colour.
        let ft: &[u8] = if self.p.wf == 1 { "▸ ".as_bytes() } else { b"" };
        let title = cat(&[ft, "QUESTION · ".as_bytes(), &name]);
        let keys = if self.p.answering != 0 {
            // [Enter] picks the choice the cursor is on, but on an empty free-text choice it opens
            // the box to type the answer in (Claude Code would take it as declining). On the
            // free-text choice, empty or not, [E]dit opens that box too.
            let ek = if self.p.qon != 0 && self.p.qempty != 0 {
                self.kcs(&[b"Enter", b" type", b"E", b"dit"])
            } else if self.p.qon != 0 {
                self.kcs(&[b"Enter", b" select", b"E", b"dit"])
            } else {
                self.kcs(&[b"Enter", b" select"])
            };
            let kc = self.kcs(&[b"Esc", b" or", b"Ctrl-]", b" leaves"]);
            // Short of room, "keys go to" goes first (the title names the pane), then how to
            // leave (the key bar says it too). While keys are on their way to a linked computer
            // (QSPIN), the spinner and where they're going stand in its place, then the spinner
            // alone.
            let a = self.vlen(&self.tab(&title, Some(b"5")));
            let fits = if self.p.qspin.is_empty() {
                vec![cat(&[B, BMAG, b"keys go to ", &name, R, b"  ", &ek, b"  ", &kc]), cat(&[&ek, b"  ", &kc])]
            } else {
                let sp = cat(&[B, BMAG, "⟳ sending to ".as_bytes(), &self.p.qspin, "…".as_bytes(), R]);
                vec![cat(&[&sp, b"  ", &ek, b"  ", &kc]), cat(&[&sp, b"  ", &ek]), cat(&[B, BMAG, "⟳".as_bytes(), R, b"  ", &ek])]
            };
            fits.into_iter().find(|k| self.vlen(k) <= self.w - 8 - a).unwrap_or(ek)
        } else if !host.is_empty() {
            self.kcs(&[b"Enter", b" answer"])
        } else {
            self.kcs(&[b"Enter", b" answer", b"O", b" open the chat"])
        };
        let (wb, wk) = (self.p.wb[1].clone(), self.p.wk[1].clone());
        self.sectk(&title, &keys, Some(b"5"), Some(&wb), Some(&wk));
        if self.p.answering != 0 {
            self.p.l = self.p.list("QL"); // answer() has just read it
        } else if !host.is_empty() {
            self.remote_peek(60);
        } else if !id.is_empty() {
            self.p.l = self.pane_screen(&id, false).iter().map(|l| clean(l)).collect();
        } else {
            // L is draw_peek's local, empty
            self.p.l = Vec::new();
        }
        self.question_parts();
        self.p.qhi.clear();
        if host.is_empty() && !id.is_empty() {
            self.qhi(&id);
        }
        self.peek_rows(lines, BMAG, true, BMAG);
    }

    /// qhi %ID -> QHI[i]="START LENGTH": on a question's tab bar, the tab Claude Code highlights
    /// (by a background colour only), read from the pane's coloured capture
    pub fn qhi(&mut self, id: &[u8]) {
        self.p.qhi.clear();
        let tb = re(TABBAR);
        let oc = re(OC_CHOICE);
        let l = self.p.l.clone();
        // for i in "${!L[@]}"; do ... && break; done; [[ ${L[i]:-} =~ ... ]] || return 0
        if !l.iter().any(|x| tb.is_match(x) || oc.is_match(x)) {
            return;
        }
        let e = self.pane_screen(id, true);
        let sgr = re("^\x1b\\[([0-9;:]*)m");
        for (i, line) in l.iter().enumerate() {
            if !tb.is_match(line) {
                continue;
            }
            let mut s: Bytes = e.get(i).cloned().unwrap_or_default();
            let (mut pos, mut st, mut en, mut on) = (0i64, -1i64, -1i64, 0);
            while !s.is_empty() {
                if let Some(m) = sgr.matches(&s) {
                    s = sub(&s, blen(&m[0]), None);
                    let codes: &[u8] = if m[1].is_empty() { b"0" } else { &m[1] };
                    let mut p = read_split(codes, b';');
                    if p.is_empty() {
                        p = vec![b"0".to_vec()];
                    }
                    let mut c = 0usize;
                    while c < p.len() {
                        // p=${P[c]%%:*}
                        let pc: &[u8] = match p[c].iter().position(|&x| x == b':') {
                            Some(k) => &p[c][..k],
                            None => &p[c],
                        };
                        let nxt = |c: usize| -> &[u8] { p.get(c + 1).map(|v| v.as_slice()).unwrap_or(b"") };
                        match pc {
                            b"" | b"0" | b"27" | b"49" => on = 0,
                            b"7" | b"40" | b"41" | b"42" | b"43" | b"44" | b"45" | b"46" | b"47" | b"100" | b"101" | b"102" | b"103" | b"104" | b"105" | b"106" | b"107" => on = 1,
                            b"48" => {
                                on = 1;
                                if nxt(c) == b"5" {
                                    c += 2;
                                }
                                if nxt(c) == b"2" {
                                    c += 4;
                                }
                            }
                            b"38" | b"58" => {
                                if nxt(c) == b"5" {
                                    c += 2;
                                }
                                if nxt(c) == b"2" {
                                    c += 4;
                                }
                            }
                            _ => {}
                        }
                        c += 1;
                    }
                } else {
                    let first = sub(&s, 0, Some(1));
                    if first == b"\x1b" {
                        s = sub(&s, 1, None); // any other escape: not text
                        continue;
                    }
                    if on != 0 && (first != b" " || st >= 0) {
                        if st < 0 {
                            st = pos;
                        }
                        if first != b" " {
                            en = pos;
                        }
                    }
                    s = sub(&s, 1, None);
                    pos += 1;
                }
            }
            if st >= 0 && en >= st {
                self.p.qhi.insert(i as i64, cat(&[&itoa(st), b" ", &itoa(en - st + 1)]));
            }
        }
        // OpenCode's highlighted choice: its number in its label's colour, the one choice so.
        let (mut n, mut hit) = (0, 0usize);
        for (i, line) in l.iter().enumerate() {
            let Some(m) = oc.matches(line) else { continue };
            let a = blen(&m[1]);
            let (fga, fgb) = fg_at(e.get(i).map(|v| v.as_slice()).unwrap_or(b""), a, a + blen(&m[2]));
            if fga == fgb {
                n += 1;
                hit = i;
            }
        }
        if n != 1 {
            return;
        }
        let line = &l[hit];
        let a = oc.matches(line).map(|m| blen(&m[1])).unwrap_or(0);
        // ${L[hit]%"${L[hit]##*[![:space:]]}"}
        let end = line.iter().rposition(|&x| unsafe { libc::isspace(x as libc::c_int) == 0 }).map(|k| k + 1).unwrap_or(0);
        self.p.qhi.insert(hit as i64, cat(&[&itoa(a), b" ", &itoa(blen(&line[..end]) - a)]));
    }

    /// question_parts -> QSTYLE[i]: a colour for each line of L by what it is
    pub fn question_parts(&mut self) {
        self.p.qstyle.clear();
        let l = &self.p.l;
        let n = l.len() as i64;
        let at = |i: i64| -> &[u8] { if i >= 0 { l.get(i as usize).map(|v| v.as_slice()).unwrap_or(b"") } else { l.get((n + i) as usize).map(|v| v.as_slice()).unwrap_or(b"") } };
        let (mut first, mut top, mut last) = (-1i64, -1i64, -1i64);
        let rule = re("^[[:space:]]*[─━═╌]{8,}");
        let blank = re("^[[:space:]]*$");
        let hint = re(r"(Esc to|Enter to|to navigate|to cancel|[Ee]nter (select|confirm|submit|choose|toggle|edit|done)|[Ee]sc (back|cancel|close|dismiss)|escape/ctrl\+c cancel)");
        let mut i = n - 1;
        while i >= 0 {
            if hint.is_match(at(i)) {
                last = i;
                break;
            }
            i -= 1;
        }
        // Pi's own dialogs number nothing: over their key hint ("escape/ctrl+c cancel") and the
        // blank line on it, a run of choices, "→" on the highlighted one, or "> typed".
        if last > 0 && crate::collect::sh::contains(at(last), b"escape/ctrl+c cancel") {
            let mut i = last - 1;
            while i >= 0 && blank.is_match(at(i)) {
                i -= 1;
            }
            while i >= 0 && !blank.is_match(at(i)) {
                first = i;
                i -= 1;
            }
            if first >= 0 {
                let mut i = first - 1;
                while i >= 0 {
                    if rule.is_match(at(i)) {
                        top = i;
                        break;
                    }
                    i -= 1;
                }
                if top < 0 {
                    top = if first > 6 { first - 6 } else { 0 };
                }
                let mut qs: BTreeMap<i64, Bytes> = BTreeMap::new();
                for i in 0..n {
                    let s = at(i);
                    let st: Bytes = if i < top {
                        cat(&[GRY, DIM])
                    } else if rule.is_match(s) {
                        MAG.to_vec()
                    } else if i < first {
                        cat(&[B, BYEL])
                    } else if i >= last {
                        GRY.to_vec()
                    } else if re(r"^[[:space:]]*\([0-9]+/[0-9]+\)[[:space:]]*$").is_match(s) {
                        GRY.to_vec()
                    } else if re("^( → |>( |$))").is_match(s) {
                        cat(&[QBAND, B, BWHT])
                    } else if i > first && re("^ [^[:space:]]").is_match(s) {
                        qs.get(&(i - 1)).cloned().unwrap_or_default()
                    } else {
                        BWHT.to_vec()
                    };
                    qs.insert(i, st);
                }
                self.p.qstyle = qs;
                return;
            }
        }
        last = -1;
        let mut i = n - 1;
        while i >= 0 {
            if re(r"^[[:space:]│┃]*([❯›][[:space:]]*|>[[:space:]]+)?1\.[[:space:]]").is_match(at(i)) {
                first = i;
                break;
            }
            i -= 1;
        }
        if first < 0 {
            return;
        }
        // OpenCode's dialog has no rule over it: its box's ┃ runs down its left side from the top.
        let bar = re("^[[:space:]]*┃");
        if bar.is_match(at(first)) {
            top = first;
            while top > 0 && bar.is_match(at(top - 1)) {
                top -= 1;
            }
        }
        let mut i = first - 1;
        while top < 0 && i >= 0 && i >= first - 20 {
            if rule.is_match(at(i)) {
                top = i;
                break;
            }
            i -= 1;
        }
        if top < 0 {
            let mut i = first - 1;
            while i > 0 && blank.is_match(at(i)) {
                i -= 1;
            }
            while i > 0 && i >= first - 10 {
                // ${L[i - 1]}: i - 1 is 0 at least here
                if blank.is_match(at(i)) && blank.is_match(at(i - 1)) {
                    top = i;
                    break;
                }
                i -= 1;
            }
        }
        if top < 0 {
            top = if first > 6 { first - 6 } else { 0 };
        }
        let mut i = n - 1;
        while i > first {
            if re("(Esc to|Enter to|to navigate|to cancel|[Ee]nter (select|confirm|submit|choose|toggle|edit|done)|[Ee]sc (back|cancel|close|dismiss))").is_match(at(i)) {
                last = i;
                break;
            }
            i -= 1;
        }
        let mut qs = BTreeMap::new();
        for i in 0..n {
            let s = at(i);
            let st: Bytes = if i < top {
                cat(&[GRY, DIM])
            } else if rule.is_match(s) {
                MAG.to_vec()
            } else if i < first {
                cat(&[B, BYEL])
            } else if last >= 0 && i >= last {
                GRY.to_vec()
            } else if re(r"^[[:space:]│┃]*([❯›]|>[[:space:]]+[0-9]+\.).*\[[^[:space:]]\]").is_match(s) {
                cat(&[QBAND, B, BGRN])
            } else if re(r"^[[:space:]│┃]*([❯›]|>[[:space:]]+[0-9]+\.)").is_match(s) {
                cat(&[QBAND, B, BWHT])
            } else if re(r"^[[:space:]│┃]*[0-9]+\.[[:space:]]*\[[^[:space:]]\]").is_match(s) {
                cat(&[B, BGRN])
            } else if re(r"^[[:space:]│┃]*(\[.\][[:space:]]*)?[0-9]+\.").is_match(s) {
                BWHT.to_vec()
            } else if re("^[[:space:]│┃]*(Next|Submit)[[:space:]]*$").is_match(s) {
                BWHT.to_vec()
            } else {
                GRY.to_vec()
            };
            qs.insert(i, st);
        }
        self.p.qstyle = qs;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::collect::gather::tests::{bash_fn, piq_fixtures};
    use crate::compat::tests::{bash, setup};

    /// question_parts, colour for colour, against bash's own: Pi 1.12's dialogs (test/panel.sh's
    /// captures, its highlighted choice wrapped too), Claude Code's, Codex's, OpenCode's, none
    #[test]
    fn question_parts_as_bash() {
        setup();
        let mut cases: Vec<String> = piq_fixtures().into_iter().map(|(_, s)| s).collect();
        let long = cases.iter().find(|s| s.contains("(1/14)")).unwrap().clone();
        cases.push(long.replace("\n → Option 1:", "\n   Option 1:").replace("\n   Option 3:", "\n → Option 3:"));
        // Its text box with nothing typed yet: the bare ">" is on the band too.
        let empty = cases.iter().find(|s| s.contains("\n> typed")).unwrap().replace("\n> typed", "\n>");
        let mut x = Ctx::new();
        x.p.l = crate::collect::sh::here(empty.as_bytes());
        x.question_parts();
        let at = x.p.l.iter().position(|l| l == b">").unwrap() as i64;
        assert_eq!(x.p.qstyle[&at], cat(&[QBAND, B, BWHT]));
        cases.push(empty);
        let rule = "─".repeat(50);
        for c in [
            format!("history\n{rule}\n←  ☐ Fruit  ✔ Submit  →\n\n Do you want to proceed?\n\n ❯ 1. Yes\n      what it does\n   2. [✔] No\n   3. Type something.\n\n Enter to select · ↑/↓ to navigate · Esc to cancel"),
            "■ limit\n\n\n  Switch model?\n\n› 1. Switch\n  2. Keep\n\n  enter select · esc back".to_string(),
            "  ┃  Which one?\n  ┃  1. a\n  ┃     first\n  ┃  2. b\n  ┃\n  ┃  ↑↓ select  enter submit  esc dismiss".to_string(),
            "> 1. quoted\n> notes\n  2. two\nEsc to cancel".to_string(),
            "plain shell $".to_string(),
            String::new(),
        ] {
            cases.push(c);
        }
        let f = format!("{}\n{}", crate::render::prim::tests::bash_prims(), bash_fn("question_parts"));
        for c in &cases {
            let theirs = bash(&format!("{}\nL=(); [[ -n $1 ]] && mapfile -t L <<<\"$1\"; question_parts; for i in \"${{!L[@]}}\"; do printf '%s|%s\\n' \"${{QSTYLE[i]}}\" \"${{L[i]}}\"; done", f), &[c.as_bytes()]);
            let mut x = Ctx::new();
            x.p.l = if c.is_empty() { Vec::new() } else { crate::collect::sh::here(c.as_bytes()) };
            x.question_parts();
            let mut ours: Bytes = Vec::new();
            for (i, l) in x.p.l.iter().enumerate() {
                ours.extend_from_slice(x.p.qstyle.get(&(i as i64)).map(|v| v.as_slice()).unwrap_or(b""));
                ours.push(b'|');
                ours.extend_from_slice(l);
                ours.push(b'\n');
            }
            assert_eq!(String::from_utf8_lossy(&ours), String::from_utf8_lossy(&theirs), "{:?}", c);
        }
    }
}

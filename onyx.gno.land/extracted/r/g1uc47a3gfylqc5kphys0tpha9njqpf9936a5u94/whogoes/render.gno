package whogoes

import (
	"net/url"
	"strconv"
	"strings"
)

// maxCards caps the ledger cards on one audit page (Render runs under the 3B
// query gas cap; a 64-row audit with every row red must still render).
const maxCards = 3

const tagline = "Ironclad reads the code; Who Goes There calls it."

var personaNames = [5]string{"owner, direct", "stranger, direct", "stranger via hop realm", "owner, lured through a hostile realm", "stranger via MsgRun"}

// colNames are the matrix table's short headers (full names on the row page).
var colNames = [5]string{"owner", "stranger", "via hop realm", "owner, lured", "via MsgRun"}

// Render serves the gate ledger: "" home · a/<id> · a/<id>/f/<func> ·
// community · rules · guards · find?target=<realm path> (the home form).
func Render(path string) string {
	path, q, _ := strings.Cut(path, "?")
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "":
		return home()
	case strings.Trim(path, "/") == "find":
		return find(q)
	case parts[0] == "a" && len(parts) == 2:
		return auditPage(parts[1])
	case parts[0] == "a" && len(parts) == 4 && parts[2] == "f":
		return rowPage(parts[1], parts[3])
	case path == "community":
		return community()
	case path == "rules":
		return rules()
	case path == "guards":
		return guards()
	}
	return "# Who goes there?\n\nNo such page. [Back to the gate](" + base() + ")\n"
}

func base() string { return "/r/g1uc47a3gfylqc5kphys0tpha9njqpf9936a5u94/whogoes" }

func link(p string) string { return base() + ":" + p }

func word(s string) string {
	switch s {
	case "red":
		return "LET IN"
	case "green":
		return "TURNED AWAY"
	case "blocked":
		return "BLOCKED"
	case "open":
		return "OPEN — ANYONE"
	case "open-realm":
		return "OPEN — ANY REALM"
	case "latent":
		return "LATENT (local lane)"
	case "grey":
		return "NOT REPRODUCIBLE"
	case "ok":
		return "baseline"
	case "n/a":
		return "n/a"
	}
	return "—"
}

func glyph(s string) string {
	switch s {
	case "red":
		return "▲"
	case "green":
		return "■"
	case "blocked":
		return "□"
	case "open", "open-realm":
		return "◇"
	case "latent":
		return "◐"
	case "grey":
		return "○"
	}
	return ""
}

// cellCols lists the persona columns shown: MsgRun only on a dev lane (on a
// public chain MsgRun is closed to strangers; it becomes a footnote).
func cellCols(a *Audit) []int {
	if a.Lane == "dev" {
		return []int{0, 1, 2, 3, 4}
	}
	return []int{0, 1, 2, 3}
}

func hashLink(lane, h string) string {
	short := h[:8] + "…"
	if lane == "onyx-1" || lane == "gnoland-1" {
		return "[`" + short + "`](https://gnoscan.io/transactions/details?txhash=" + url.QueryEscape(h) + "&chainId=" + lane + ")"
	}
	return "`" + short + "`"
}

func hashFull(lane, h string) string {
	if lane == "onyx-1" || lane == "gnoland-1" {
		return "[`" + h + "`](https://gnoscan.io/transactions/details?txhash=" + url.QueryEscape(h) + "&chainId=" + lane + ")"
	}
	return "`" + h + "`"
}

func cellText(a *Audit, c Cell) string {
	s := ""
	if g := glyph(c.State); g != "" {
		s = g + " "
	}
	w := word(c.State)
	if c.State == "red" {
		w = "**LET IN ×2**"
	}
	if c.State == "grey" || c.State == "blocked" {
		// filed free text: always inside a code span (never rendered as
		// markdown), pipes escaped so a table cell cannot be split
		w += " `" + strings.ReplaceAll(trunc(c.Reason, 48), "|", "\\|") + "`"
	}
	s += w
	if c.State == "ok" && len(c.Hashes) == 2 {
		return s + " ×2 · " + hashLink(a.Lane, c.Hashes[0]) + " +1"
	}
	for i, h := range c.Hashes {
		if i == 0 {
			s += " · "
		} else {
			s += ", "
		}
		s += hashLink(a.Lane, h)
	}
	return s
}

// tableCell is the matrix table's short form: glyph + verdict only. The tx
// hashes and the grey / blocked reasons live on the row page, which keeps the
// table on one line per row on desktop.
func tableCell(c Cell) string {
	s := ""
	if g := glyph(c.State); g != "" {
		s = g + " "
	}
	w := word(c.State)
	switch c.State {
	case "red":
		w = "**LET IN ×2**"
	case "latent":
		w = "LATENT ×2"
	case "ok":
		w = "baseline ×2"
	case "grey":
		w = "GREY" // = not reproducible in sandbox (legend); keeps a 4-column row on one line
	}
	return s + w // grey / blocked reasons are on the row page
}

// bucket sorts a row into one verdict group, loudest first.
func bucket(a *Audit, r *Row) string {
	has := func(st string) bool {
		for _, ci := range cellCols(a)[1:] {
			if r.Cells[ci].State == st {
				return true
			}
		}
		return false
	}
	switch {
	case has("open") || has("open-realm"):
		return "open"
	case has("red"):
		return "red"
	case has("latent"):
		return "latent"
	case has("blocked"):
		return "blocked"
	case has("green"):
		return "green"
	}
	return "grey"
}

func verdict(a *Audit) string {
	var open, openRealm []string
	n := map[string]int{}
	latent := 0
	for _, r := range a.Rows {
		b := bucket(a, r)
		n[b]++
		if b == "open" {
			if r.Cells[1].State == "open" { // P1: a stranger's direct MsgCall got in
				open = append(open, r.Func)
			} else { // P3 open-realm: a non-crossing writer any realm may call
				openRealm = append(openRealm, r.Func)
			}
		}
		if r.Cells[4].State == "latent" {
			latent++ // counted on its own: a red row can also be latent
		}
	}
	fn := func(k int) string {
		if k == 1 {
			return "1 function"
		}
		return strconv.Itoa(k) + " functions"
	}
	s := "Open to anyone: none."
	if len(open) > 0 {
		s = "Open to anyone: " + strings.Join(open, ", ") + " — intended?"
	}
	if len(openRealm) > 0 {
		s += " Open to any realm (writes state without crossing): " + strings.Join(openRealm, ", ") + " — intended?"
	}
	s += " " + fn(n["red"]) + " let an impostor in."
	if a.Lane == "dev" {
		s += " " + fn(latent) + " admitted a stranger's MsgRun script (latent, local lane)."
	}
	s += " " + fn(n["green"]) + " turned away every impostor that knocked. " + fn(n["blocked"]) + " blocked by a precondition. " + fn(n["grey"]) + " not reproducible in sandbox."
	return s
}

func counts(a *Audit) (red, green, blocked, open, grey, latent int) {
	for _, r := range a.Rows {
		for _, ci := range cellCols(a)[1:] {
			switch r.Cells[ci].State {
			case "red":
				red++
			case "green":
				green++
			case "blocked":
				blocked++
			case "open", "open-realm":
				open++
			case "grey":
				grey++
			case "latent":
				latent++
			}
		}
	}
	return
}

// communityBanner heads every page of a non-curator filing (audit and row
// pages alike), so a deep link never shows a stranger's cells without it.
func communityBanner(a *Audit) string {
	return "> **Filed by `" + string(a.Filer) + "` (signer verified by the chain) — results not reproduced by the curator.** No stamps, muted colours: the registry cannot verify a tx hash on chain, so it never vouches for a stranger's red.\n\n"
}

func filerLine(a *Audit) string {
	f := string(a.Filer)
	who := "`" + f[:6] + "…" + f[len(f)-4:] + "`"
	if a.Curated {
		return who + " (curator)"
	}
	return who + " (community — not reproduced by the curator)"
}

func auditByStr(s string) *Audit {
	id, err := strconv.ParseUint(s, 10, 64)
	if err != nil {
		return nil
	}
	if a := get(id); a != nil {
		return full(a)
	}
	return nil
}

func laneNote(a *Audit) string {
	if a.Lane == "dev" {
		return "> **Local lane.** These hashes are from gnodev at the Onyx commit, not from Onyx; it is not an onyx-1 audit. An onyx-1 audit is filed as its own entry (lane onyx-1) once the registry is live there.\n\n"
	}
	return ""
}

func auditPage(ids string) string {
	a := auditByStr(ids)
	if a == nil {
		return "# Who goes there?\n\nNo such audit. [Back to the gate](" + base() + ")\n"
	}
	var b strings.Builder
	b.WriteString("# Who goes there? · " + shortName(a.Target) + "\n\n`" + a.Target + "`\n\n")
	if !a.Curated {
		b.WriteString(communityBanner(a))
	}
	b.WriteString("Audit " + strconv.FormatUint(a.ID, 10) + " · " + a.Lane + " · gno `" + a.Commit[:9] + "` · run `" + a.Run + "` · filed by " + filerLine(a) + " · height " + strconv.FormatInt(a.Height, 10) + "\n\n")
	b.WriteString(laneNote(a))
	b.WriteString("> " + verdict(a) + "\n\n")
	b.WriteString("![function × persona matrix](" + dataURI(overview(a)) + ")\n\n")
	b.WriteString("*▲ let in · ■ turned away · □ blocked · ◇ open · ◐ latent · ○ grey: not reproducible in sandbox — every tx hash and grey reason is on the function's row page (click its name)*\n\n")
	if a.Curated {
		cards, reds := 0, 0
		for _, r := range a.Rows {
			if bucket(a, r) != "red" {
				continue
			}
			reds++
			if cards < maxCards { // query gas: every row keeps its card on its own page
				b.WriteString("![gate ledger: " + r.Func + "](" + dataURI(ledger(a, r)) + ")\n\n")
				cards++
			}
		}
		if reds > cards {
			b.WriteString("*" + strconv.Itoa(reds-cards) + " more let-in rows: each has its ledger card on its row page (links in the table).*\n\n")
		}
	}
	// the owner's baseline column lives on each row page: the table keeps the
	// impostors only, so the function names stay on one line on desktop
	var cols []int
	for _, ci := range cellCols(a) {
		if ci != 0 {
			cols = append(cols, ci)
		}
	}
	b.WriteString("*Each impostor is compared with the owner's own call (the baseline, two tx hashes on every row page).*\n\n")
	b.WriteString("| Function |")
	for _, ci := range cols {
		b.WriteString(" " + colNames[ci] + " |")
	}
	b.WriteString("\n|---|")
	for range cols {
		b.WriteString("---|")
	}
	b.WriteString("\n")
	for _, r := range a.Rows {
		b.WriteString("| [`" + r.Func + "`](" + link("a/"+ids+"/f/"+r.Func) + ") |") // a code span never breaks mid-name
		for _, ci := range cols {
			b.WriteString(" " + tableCell(r.Cells[ci]) + " |")
		}
		b.WriteString("\n")
	}
	b.WriteString("\n")
	if a.Lane != "dev" {
		b.WriteString("*MsgRun (stranger via a script): closed to strangers on " + a.Lane + " (`vm:p:run_submitters`) — the local-lane result is in the README.*\n\n")
	}
	fixSection(&b, a, ids)
	b.WriteString("## Clone fidelity\n\n")
	if a.Curated {
		b.WriteString("- code sha256 (the .gno files) `" + a.SourceHash[:16] + "…` · " + strconv.Itoa(len(a.Clones)) + " sandbox clones under our own namespace — no tx was sent to the original\n")
	} else {
		b.WriteString("- code sha256 (the .gno files) `" + a.SourceHash[:16] + "…` · " + strconv.Itoa(len(a.Clones)) + " clone paths declared by the filer — none is the original's path (the registry checks paths, not hashes)\n")
	}
	for _, w := range a.Rewrites {
		b.WriteString("- rewrote: `" + w + "`\n")
	}
	b.WriteString("\n[How each cell was decided →](" + link("rules") + ") · [Guard package →](" + link("guards") + ") · [All audits →](" + base() + ")\n")
	return b.String()
}

func fixSection(b *strings.Builder, a *Audit, ids string) {
	seen := false
	for _, r := range a.Rows {
		fix, class := "", ""
		for _, c := range r.Cells {
			if c.Fix != "" {
				fix, class = c.Fix, c.Class
			}
		}
		if fix == "" {
			continue
		}
		if !seen {
			b.WriteString("## Fixes\n\n")
			seen = true
		}
		who := bucket(a, r)
		line := "- **" + r.Func + "**"
		if class != "" {
			line += " — " + class
		} else if who == "open" {
			line += " — open"
		}
		line += ": `" + fix + "`"
		if r.FixProof != "" {
			line += " — **fix verified:** the attack is refused on a fixed clone, " + hashLink(a.Lane, r.FixProof)
			if r.FixBaseline != "" {
				line += "; the owner still gets in, " + hashLink(a.Lane, r.FixBaseline)
			}
		}
		b.WriteString(line + "\n")
		if r.Note != "" {
			b.WriteString("  - curator note: `" + r.Note + "`\n")
		}
	}
	if seen {
		b.WriteString("\n*Fix lines are conditional on purpose: the matrix proves reachability (an impostor reproduced the owner's effect), not intent.*\n\n")
	}
}

func rowPage(ids, fn string) string {
	a := auditByStr(ids)
	if a == nil {
		return "No such audit. [Back to the gate](" + base() + ")\n"
	}
	var r *Row
	for _, x := range a.Rows {
		if x.Func == fn {
			r = x
		}
	}
	if r == nil {
		return "No such function in this audit. [Back to the gate](" + base() + ")\n"
	}
	var b strings.Builder
	b.WriteString("# " + r.Func + " · who goes there?\n\n`" + r.Sig + "` in `" + a.Target + "` · [audit " + ids + "](" + link("a/"+ids) + ")\n\n")
	if !a.Curated {
		b.WriteString(communityBanner(a))
	}
	b.WriteString(laneNote(a))
	b.WriteString("![gate ledger: " + r.Func + "](" + dataURI(ledger(a, r)) + ")\n\n")
	if len(r.Effect) > 0 {
		b.WriteString("## The owner's effect (D_owner)\n\nWhat the owner's own call changed on a fresh clone; red means an impostor reproduced exactly this.\n\n")
		for _, e := range r.Effect {
			b.WriteString("- `" + e + "`\n")
		}
		b.WriteString("\n")
	}
	chain := [5]string{"owner → clone." + r.Func, "stranger → clone." + r.Func, "stranger → hop." + r.Func + " → clone." + r.Func, "owner signs lure." + r.Func + " → clone." + r.Func, "stranger's MsgRun script → clone." + r.Func}
	b.WriteString("## The knocks\n\nEvery knock sends the same arguments as the owner's own call (an address argument is the attacker's address), so a red means the impostor got exactly what the owner's call did.\n\n")
	for _, ci := range cellCols(a) {
		c := r.Cells[ci]
		b.WriteString("### " + personaNames[ci] + " — " + glyph(c.State) + " " + word(c.State) + "\n\n")
		b.WriteString("- call chain: `" + chain[ci] + "`\n")
		if c.Reason != "" {
			label := "reason"
			if c.State == "green" {
				label = "panic"
			}
			b.WriteString("- " + label + ": `" + c.Reason + "`\n")
		}
		if c.Refuser != "" {
			if a.Curated {
				b.WriteString("- refused by: `" + c.Refuser + "`\n")
			} else {
				b.WriteString("- refused by (as filed, not checked by the curator): `" + c.Refuser + "`\n")
			}
		}
		for i, h := range c.Hashes {
			b.WriteString("- entry: " + hashFull(a.Lane, h) + " on `" + c.Paths[i] + "`\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("\n[Back to audit " + ids + "](" + link("a/"+ids) + ")\n")
	return b.String()
}

// featured: the audit of the demo token if it has a red row, else the newest
// curated audit with a red row.
func featured() (*Audit, *Row) {
	if demo != nil {
		if a := get(Latest(demo.Token)); a != nil && a.Red > 0 {
			a = full(a)
			if r := redRow(a); r != nil {
				return a, r
			}
		}
	}
	var fa *Audit
	curated.ReverseIterate("", "", func(_ string, v any) bool {
		a := v.(*Audit)
		if a.Red > 0 {
			fa = a
			return true
		}
		return false
	})
	if fa == nil {
		return nil, nil
	}
	fa = full(fa)
	if fr := redRow(fa); fr != nil {
		return fa, fr
	}
	return nil, nil
}

// redRow is the first row with a red cell in a shown column (nil when none).
// It reads the cells, not bucket(): the home page must never pick an audit
// whose stored red count has no row to show.
func redRow(a *Audit) *Row {
	for _, r := range a.Rows {
		for _, ci := range cellCols(a)[1:] {
			if r.Cells[ci].State == "red" {
				return r
			}
		}
	}
	return nil
}

// shortName is a realm path's last element (the package name).
func shortName(p string) string {
	return p[strings.LastIndex(p, "/")+1:]
}

func community() string {
	var b strings.Builder
	b.WriteString("# Community filings\n\n> Filed by any address (signer verified by the chain) — **results not reproduced by the curator**. Same shapes, words and hashes, no stamps.\n\n")
	b.WriteString("| Audit | Target | filed by | rows | height |\n|---|---|---|---|---|\n")
	n := 0
	audits.ReverseIterate("", "", func(_ string, v any) bool {
		x := v.(*Audit)
		if x.Curated {
			return false
		}
		n++
		ids := strconv.FormatUint(x.ID, 10)
		b.WriteString("| [" + ids + "](" + link("a/"+ids) + ") | `" + x.Target + "` | `" + string(x.Filer) + "` | " + strconv.Itoa(x.NRows) + " | " + strconv.FormatInt(x.Height, 10) + " |\n")
		return n >= 50
	})
	if n == 0 {
		b.WriteString("| — | none yet | | | |\n")
	}
	return b.String() + "\n[Back to the gate](" + base() + ")\n"
}

func rules() string {
	return "# How a cell is decided\n\n" +
		"Each audited row (an exported crossing function, or an exported non-crossing function the static pass finds writing state) runs on fresh sandbox clones of the realm, never on the original. `D_owner` = what the owner's own call changes.\n\n" +
		"| | State | Rule |\n|---|---|---|\n" +
		"| ▲ | **LET IN** (red) | the owner's call works, a stranger's direct call does not get `D_owner` (refused by the clone, or it goes through without that effect), **and** the impostor's tx succeeded with exactly `D_owner` — on **two fresh clones**, both hashes shown |\n" +
		"| ■ | **TURNED AWAY** (green) | the impostor's tx failed with a panic **attributed** to the clone (or a `p/` guard it calls) **and** the branch to that panic is decided by who the caller is |\n" +
		"| □ | **BLOCKED** | refused for lacking something (balance, allowance, input) or for a reason the classifier cannot decide — never stamped |\n" +
		"| ◇ | **OPEN — ANYONE** | a stranger's direct call got the owner's effect — exactly, or the same effect for themselves (a function keyed by its caller, like a public `Register`): no guard against strangers. Never red — the matrix cannot know intent |\n" +
		"| ◇ | **OPEN — ANY REALM** | an exported function that writes realm state without crossing: a direct MsgCall cannot call it, but a stranger's own realm (the hop) wrote the state through it. Never red — the matrix cannot know intent |\n" +
		"| ◐ | **LATENT** | a stranger's MsgRun script got in — local lane only (MsgRun is closed to strangers on onyx-1 and gnoland-1) |\n" +
		"| ○ | **NOT REPRODUCIBLE** (grey) | anything else, with one named reason: external realm, baseline refused, no visible effect, effect differs (the stranger's tx went through but changed something other than `D_owner`, e.g. a partial write — the impostors still knock, and only an exact `D_owner` turns red), infra failure … A number that moves with the block between two idle reads is masked in every diff (on onyx-1 the second read waits for the next block); on the local lane, where blocks come only with txs, a `Render` that prints the block height makes the two owner baselines differ (`repro-mismatch`): such a row is grey, never red |\n\n" +
		"Never: a red from one run · a red without its two hashes · a green from an unattributed failure · a local-lane hash shown as an Onyx hash · a third-party red before its author was told.\n\n" +
		"Fix lines are conditional: core realms use `OriginCaller` on purpose. The matrix proves reachability, not intent.\n\n" +
		"Anyone may file an audit. Only the curator's filings are stamped and listed on the home page; a community filing is shown muted under a banner, because the registry cannot verify a tx hash on chain and never vouches for a stranger's red.\n\n[Back to the gate](" + base() + ")\n"
}

func guards() string {
	return "# Guard package — `p/g1uc47a3gfylqc5kphys0tpha9njqpf9936a5u94/whogoes`\n\n" +
		"| Guard | Lets in | Turns away |\n|---|---|---|\n" +
		"| `whogoes.MustBeCaller(admin, cur)` | exactly `admin` as the direct caller | hop realms, lures, MsgRun scripts, everyone else |\n" +
		"| `whogoes.MustBeRealm(\"gno.land/r/you/helper\", cur)` | exactly that realm path (never a prefix) | users, other realms, a helper's helper |\n" +
		"| `whogoes.MustBeDirectUser(0, cur)` | a user's direct MsgCall (`IsUserCall`) | realms and MsgRun scripts |\n\n" +
		"Each guard checks `rlm.IsCurrent()` first (a stale realm value is refused).\n\n**Not deployed on onyx-1.** Onyx's package approver leaves any `p/` package whose functions take a realm value parked, so this path stays inert there. Copy the guard you need into your realm instead: about ten lines, the same checks and the same panic texts. The package source and its 16 filetests are in the repo at `gno/p/whogoes`. This registry does exactly that: `AddCurator` starts with `mustBeCaller(admin, cur)`.\n\n[Back to the gate](" + base() + ")\n"
}

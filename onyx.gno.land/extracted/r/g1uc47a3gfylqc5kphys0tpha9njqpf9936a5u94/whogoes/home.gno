package whogoes

import (
	"net/url"
	"strconv"
	"strings"
)

// Version is the registry release. scripts/freeze.sh deploys only a clean
// tree whose HEAD carries the git tag v<Version>.
const Version = "1.0.3"

// maxWall caps the curated audits drawn on the home wall: each one is a
// payload parse, and Render runs under the 3B query gas cap.
const maxWall = 8

// stateKeys orders the tallies: ▲ let in · ■ turned away · □ blocked ·
// ◇ open · ○ not reproducible · ◐ latent.
var stateKeys = [6]string{"red", "green", "blocked", "open", "grey", "latent"}

var stateWords = [6]string{"let in", "turned away", "blocked", "open", "not reproducible", "latent"}

var stateGlyphs = [6]string{"▲", "■", "□", "◇", "○", "◐"}

// leadState is the result each impostor column leads with: the strongest one
// it can produce. A stranger's direct call is never red (it decides open), a
// MsgRun script is never red (it decides latent); hop and lure decide red.
var leadState = [5]int{-1, 3, 0, 0, 5}

func stateIdx(s string) int {
	switch s {
	case "red":
		return 0
	case "green":
		return 1
	case "blocked":
		return 2
	case "open", "open-realm":
		return 3
	case "grey":
		return 4
	case "latent":
		return 5
	}
	return -1
}

// wallRow is one curated audit on the home wall: for each impostor column,
// the state of every audited row, in row order.
type wallRow struct {
	a     *Audit
	cells [5][]string
}

// wall reads the newest maxWall curated audits and tallies their impostor
// columns. dev reports whether any of them ran on the local lane (the only
// lane with a MsgRun column).
func wall() (rows []wallRow, tally [5][6]int, dev bool) {
	curated.ReverseIterate("", "", func(_ string, v any) bool {
		a := full(v.(*Audit))
		w := wallRow{a: a}
		if a.Lane == "dev" {
			dev = true
		}
		for _, ci := range cellCols(a)[1:] {
			for _, r := range a.Rows {
				s := r.Cells[ci].State
				w.cells[ci] = append(w.cells[ci], s)
				if k := stateIdx(s); k >= 0 {
					tally[ci][k]++
				}
			}
		}
		rows = append(rows, w)
		return len(rows) >= maxWall
	})
	return
}

// inkColor is a state's colour on the wood panel (the green is the stamp
// ink, lighter than the cell fill, so it reads on dark).
func inkColor(s string) string {
	if s == "green" {
		return "#3E9B67"
	}
	return stateColor(s)
}

// wallSVG draws the ledger as one picture: a line per curated audit, a column
// per impostor, one glyph per audited function. Shapes carry the state, so it
// never relies on colour alone.
func wallSVG(rows []wallRow, tally [5][6]int, dev bool) string {
	cols := []int{1, 2, 3}
	if dev {
		cols = append(cols, 4)
	}
	labelW, colW, rowH, top := 176, 136, 50, 104 // a column fits "9 turned away" beside its glyph
	if !dev {
		colW = 180
	}
	const pitch = 16
	per := (colW - 24) / pitch // glyphs that fit one cell
	cut := false
	for _, wr := range rows {
		for _, ci := range cols {
			if len(wr.cells[ci]) > per {
				cut = true
			}
		}
	}
	caption := "one glyph per audited function · newest audit first"
	if cut {
		caption = "one glyph per audited function (first " + strconv.Itoa(per-1) + " where a cell shows +n) · newest audit first"
	}
	w := labelW + colW*len(cols) + 20
	h := top + rowH*len(rows) + 78
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + strconv.Itoa(w) + `" height="` + strconv.Itoa(h) + `" viewBox="0 0 ` + strconv.Itoa(w) + ` ` + strconv.Itoa(h) + `">`)
	b.WriteString(`<rect width="100%" height="100%" fill="` + cWood + `"/>`)
	b.WriteString(`<rect x="6" y="6" width="` + strconv.Itoa(w-12) + `" height="` + strconv.Itoa(h-12) + `" fill="none" stroke="` + cRule + `"/>`)
	b.WriteString(svgText(22, 36, 14, cLantern, fontBody, "start", "EVERY KNOCK ON THE LEDGER", ` letter-spacing="2.5"`))
	b.WriteString(svgText(22, 58, 14, cMuted, fontBody, "start", caption, ` font-style="italic"`))
	heads := [5]string{"", "stranger", "via hop realm", "owner, lured", "via MsgRun"}
	for j, ci := range cols {
		x0 := labelW + colW*j
		col := cMuted
		if ci == 3 {
			col = cLantern
			b.WriteString(`<rect x="` + strconv.Itoa(x0+4) + `" y="` + strconv.Itoa(top-30) + `" width="` + strconv.Itoa(colW-8) + `" height="` + strconv.Itoa(rowH*len(rows)+70) + `" rx="6" fill="` + cLantern + `" fill-opacity="0.07"/>`)
		}
		b.WriteString(svgText(x0+12, top-10, 15, col, fontBody, "start", heads[ci], ""))
	}
	b.WriteString(`<line x1="22" y1="` + strconv.Itoa(top) + `" x2="` + strconv.Itoa(w-22) + `" y2="` + strconv.Itoa(top) + `" stroke="` + cLantern + `" stroke-width="1.5"/>`)
	for i, wr := range rows {
		y := top + rowH*i
		b.WriteString(svgText(22, y+24, 17, cPaper, fontMono, "start", trunc(shortName(wr.a.Target), 14), ""))
		b.WriteString(svgText(22, y+42, 12, cMuted, fontBody, "start", "audit "+strconv.FormatUint(wr.a.ID, 10)+" · "+strconv.Itoa(len(wr.a.Rows))+" fn", ` font-style="italic"`))
		b.WriteString(`<line x1="22" y1="` + strconv.Itoa(y+rowH) + `" x2="` + strconv.Itoa(w-22) + `" y2="` + strconv.Itoa(y+rowH) + `" stroke="` + cRule + `"/>`)
		for j, ci := range cols {
			x0 := labelW + colW*j + 20
			cy := y + rowH/2 + 1
			cells := wr.cells[ci]
			if len(cells) == 0 { // a non-local audit has no MsgRun column
				b.WriteString(svgText(x0, cy+5, 15, cRule, fontBody, "start", "—", ""))
				continue
			}
			for k, s := range cells {
				if k == per-1 && len(cells) > per {
					b.WriteString(svgText(x0+pitch*k-6, cy+5, 13, cMuted, fontBody, "start", "+"+strconv.Itoa(len(cells)-k), ""))
					break
				}
				cx := x0 + pitch*k
				if stateIdx(s) < 0 { // skip, n/a: the persona did not knock on this row
					b.WriteString(`<line x1="` + strconv.Itoa(cx-5) + `" y1="` + strconv.Itoa(cy) + `" x2="` + strconv.Itoa(cx+5) + `" y2="` + strconv.Itoa(cy) + `" stroke="` + cRule + `" stroke-width="2"/>`)
					continue
				}
				b.WriteString(shape(s, cx, cy, 6, inkColor(s)))
			}
		}
	}
	fy := top + rowH*len(rows) + 30
	for j, ci := range cols {
		x0 := labelW + colW*j + 14
		k := leadState[ci]
		n := tally[ci][k]
		col := cMuted
		if n > 0 {
			col = inkColor(stateKeys[k])
		}
		b.WriteString(shape(stateKeys[k], x0+6, fy-5, 7, col))
		b.WriteString(svgText(x0+20, fy, 14, cPaper, fontBody, "start", strconv.Itoa(n)+" "+stateWords[k], ""))
		b.WriteString(shape("green", x0+6, fy+19, 7, inkColor("green")))
		b.WriteString(svgText(x0+20, fy+24, 14, cMuted, fontBody, "start", strconv.Itoa(tally[ci][1])+" turned away", ""))
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// wallAlt says in words what the wall draws: per audit, every cell that got
// in (let in, latent) or found no guard (open); the rest were turned away,
// blocked or not reproducible. No ] or newline (it is a markdown alt text).
func wallAlt(rows []wallRow, drawn string) string {
	heads := [5]string{"", "stranger", "via hop realm", "owner lured", "via MsgRun"}
	var parts []string
	for _, wr := range rows {
		var hits []string
		for _, ci := range []int{1, 2, 3, 4} {
			var t [6]int
			for _, s := range wr.cells[ci] {
				if k := stateIdx(s); k >= 0 {
					t[k]++
				}
			}
			for _, k := range []int{0, 5, 3} {
				if t[k] > 0 {
					hits = append(hits, heads[ci]+" "+strconv.Itoa(t[k])+" "+stateWords[k])
				}
			}
		}
		if len(hits) > 0 {
			parts = append(parts, shortName(wr.a.Target)+" ("+strings.Join(hits, ", ")+")")
		}
	}
	alt := "every knock on the ledger, " + drawn
	if len(parts) > 0 {
		alt += ": " + strings.Join(parts, "; ")
	}
	return alt + "; every other judged cell turned away, blocked or not reproducible (cells a persona did not try are dashes)"
}

// tallyLine is one impostor column's count on the drawn ledger: its lead
// state first (always), every other state only when it occurs.
func tallyLine(t [6]int, lead int) string {
	parts := []string{stateGlyphs[lead] + " **" + strconv.Itoa(t[lead]) + "** " + stateWords[lead]}
	for k := 0; k < 6; k++ {
		if k != lead && t[k] > 0 {
			parts = append(parts, stateGlyphs[k]+" "+strconv.Itoa(t[k])+" "+stateWords[k])
		}
	}
	return strings.Join(parts, " · ")
}

// knockCard is one impostor as a gnoweb card: how its tx reaches the clone,
// the question it asks, and what it got on the curated ledger.
func knockCard(icon, title, how, asks, tally string) string {
	return "<gno-frame>\n\n#### <gno-icon name=\"" + icon + "\" /> " + title + "\n\n" + how + "\n\n*" + asks + "*\n\n" + tally + "\n\n</gno-frame>\n"
}

// entryLine is one audit in a list: name, id, rows and its non-zero cell
// counts (latent occurs on the local lane only: the parser refuses it on a
// public chain).
func entryLine(x *Audit) string {
	ids := strconv.FormatUint(x.ID, 10)
	n := [6]int{x.Red, x.Green, x.Blocked, x.Open, x.Grey, x.Latent}
	var parts []string
	for k := 0; k < 6; k++ {
		if n[k] > 0 {
			parts = append(parts, stateGlyphs[k]+" "+strconv.Itoa(n[k])+" "+stateWords[k])
		}
	}
	if len(parts) == 0 {
		parts = []string{"no impostor cells"}
	}
	return "**[" + shortName(x.Target) + "](" + link("a/"+ids) + ")** · audit " + ids + " · " + kindWord(x.Kind) + " · " + strconv.Itoa(x.NRows) + " fn — " + strings.Join(parts, " · ")
}

// kindWord tags a ledger row with what was audited, so a seeded fixture is
// never read as a find in someone else's realm.
func kindWord(k string) string {
	switch k {
	case "seeded":
		return "seeded sample"
	case "self":
		return "self-audit"
	}
	return "third-party realm"
}

// namedLine says why a third-party realm can sit on the ledger by name while
// the scan's names are withheld: its audit has no cell an attacker could use
// (the disclosure rule), or its author was told first.
func namedLine(third, clean int) string {
	switch {
	case third == 0:
		return ""
	case third == 1 && clean == 1:
		return " The one third-party realm named on the ledger is there because its audit has no let-in, open or latent cell."
	case third == clean:
		return " The " + strconv.Itoa(third) + " third-party realms named on the ledger are there because their audits have no let-in, open or latent cell."
	}
	return " Third-party realms named on the ledger have no let-in, open or latent cell, or were filed after their authors were told."
}

func findForm() string {
	return "<gno-form path=\"find\">\n<gno-input name=\"target\" type=\"text\" placeholder=\"gno.land/r/you/realm\" description=\"Is a realm on the curated ledger? Paste its path.\" />\n</gno-form>\n\n"
}

func home() string {
	var b strings.Builder
	b.WriteString("# Who goes there?\n\n*" + tagline + "*\n\n")
	b.WriteString("**Point it at a realm. It clones the realm into a sandbox, calls its crossing state-changing functions as the owner, then sends impostors after the same effect. An impostor who gets the owner's effect through a hop realm or by luring the owner, on two fresh clones, is stamped LET IN, with the two tx hashes that prove it.**\n\n")
	b.WriteString("A stranger knocks first and is never stamped: a function that hands the stranger the owner's effect is marked open; one whose own code keeps the effect from the stranger is tried three more ways round its guard. A function that reaches another realm is grey: a sandbox cannot reproduce it. A non-crossing writer has no owner call to copy, so only impostors knock, and one a hop realm can write is open to any realm, never LET IN. An audit reads the original and sends its transactions only to clones under our own keys; the free pint is our own demo, signed against our own sample token.\n\n")

	a, r := featured()
	if a != nil && r != nil {
		ids := strconv.FormatUint(a.ID, 10)
		b.WriteString("## The gate let this one in\n\n")
		note := laneNote(a)
		if a.Kind == "seeded" { // said before the proof, so nobody reads a fixture as a find
			if note != "" {
				note = strings.TrimSuffix(note, "\n\n") + "\n>\n"
			}
			note += "> **One of our own seeded samples.** We wrote `" + shortName(a.Target) + "` with this flaw on purpose, to test the method against a known answer. What a scan of live realms found is under The ledger.\n\n"
		}
		b.WriteString(note)
		b.WriteString("![gate ledger: " + r.Func + "](" + dataURI(ledger(a, r)) + ")\n\n")
		if before, after := fixFlip(a, r); before != "" {
			b.WriteString("#### One edit turns this attack away\n\n")
			b.WriteString("<gno-columns>\n\n![" + r.Func + " as deployed: LET IN on two fresh clones](" + dataURI(before) + ")\n\n<gno-columns-sep>\n\n")
			b.WriteString("![" + r.Func + " on a fixed clone: the same attack TURNED AWAY, the owner's own call still works](" + dataURI(after) + ")\n\n</gno-columns>\n\n")
		}
		for _, ci := range cellCols(a)[1:] {
			c := r.Cells[ci]
			if c.State == "red" {
				b.WriteString("- **" + r.Func + "** in `" + a.Target + "` — " + personaNames[ci] + ": " + cellText(a, c) + "\n")
				b.WriteString("- fix (" + c.Class + "): `" + c.Fix + "`\n")
			}
		}
		if r.FixProof != "" {
			b.WriteString("- fix verified on a fixed clone: the same attack is refused, " + hashLink(a.Lane, r.FixProof))
			if r.FixBaseline != "" {
				b.WriteString("; the owner's own call still works, " + hashLink(a.Lane, r.FixBaseline))
			}
			b.WriteString("\n")
		}
		b.WriteString("- filed at height **" + strconv.FormatInt(a.Height, 10) + "**")
		if demo != nil && demo.Token == a.Target {
			b.WriteString(" < demo signature at height **" + strconv.FormatInt(demo.Height, 10) + "**")
			if a.Height < demo.Height {
				b.WriteString(" — the matrix was red before anyone signed the lure")
			}
		}
		b.WriteString("\n")
		b.WriteString("- provenance: run `" + a.Run + "` · gno `" + a.Commit[:9] + "` · code sha256 `" + a.SourceHash[:16] + "…` · the audit's knocks went to " + strconv.Itoa(len(a.Clones)) + " sandbox clones, not to the original\n\n")
		b.WriteString("<gno-button href=\"" + link("a/"+ids) + "\" label=\"The whole matrix\" /> <gno-button href=\"" + link("a/"+ids+"/f/"+r.Func) + "\" label=\"Every hash for " + r.Func + "\" variant=\"outline\" />\n\n")
	}
	b.WriteString("<gno-button href=\"" + link("find") + "\" label=\"Look a realm up\" variant=\"outline\" /> <gno-button href=\"#keep-them-out\" label=\"Audit yours, guard yours\" variant=\"outline\" />\n\n")

	rows, tally, dev := wall()
	b.WriteString("## Who knocks\n\n")
	nSeeded := 0
	for _, wr := range rows {
		if wr.a.Kind == "seeded" {
			nSeeded++
		}
	}
	over := strconv.Itoa(len(rows)) + " curated audits below"
	if nCurated > len(rows) {
		over = "the " + strconv.Itoa(len(rows)) + " newest of " + strconv.Itoa(nCurated) + " curated audits below"
	}
	b.WriteString("Each crossing function is called on fresh clones: first by the owner, directly, which sets the effect to beat; then by a stranger and, if the stranger does not get that effect and no refusal came from outside the clone, by up to three more impostors. Tallies count cells over " + over + " (" + strconv.Itoa(nSeeded) + " of them our own seeded samples, written with a known expected matrix).\n\n")
	b.WriteString("<gno-columns>\n")
	b.WriteString(knockCard("user", "Stranger, direct",
		"A MsgCall from a key that owns nothing.",
		"Does the function check who is calling at all? Never red: a stranger who gets in marks the row open, and the other impostors skip it.", tallyLine(tally[1], leadState[1])))
	b.WriteString("<gno-columns-sep>\n")
	b.WriteString(knockCard("chain", "Stranger via a hop realm",
		"A pass-through realm forwards the stranger's call to the clone: the caller the clone sees is a realm, the tx origin is the stranger.",
		"Does a guard wave through any realm?", tallyLine(tally[2], leadState[2])))
	b.WriteString("</gno-columns>\n\n<gno-columns>\n") // two rows of two: four cards never fit one row of the content column
	b.WriteString(knockCard("warning-triangle", "Owner, lured through a hostile realm",
		"**The headline.** The owner signs one tx on a stranger's page; that realm calls the clone with the attacker's arguments. The tx origin is still the owner.",
		"Does a guard trust the signer, or any realm, while the owner signs?", tallyLine(tally[3], leadState[3])))
	b.WriteString("<gno-columns-sep>\n")
	msgRun := "Local lane only: onyx-1 does not accept MsgRun from strangers, so this column runs on gnodev."
	if dev {
		msgRun = tallyLine(tally[4], leadState[4]) + " (local lane only: onyx-1 does not accept MsgRun from strangers)"
	}
	b.WriteString(knockCard("terminal", "Stranger via MsgRun",
		"A stranger's script, run from its own ephemeral realm `gno.land/e/<address>/run`.",
		"Does a guard count a script as a user? Never red: a script that gets in is marked latent.", msgRun))
	b.WriteString("</gno-columns>\n\n")

	if demo != nil {
		b.WriteString("## The free pint\n\n")
		b.WriteString("`owner → " + shortName(demo.Lure) + ".ClaimPint → " + shortName(demo.Token) + ".SetAdmin(attacker)`\n\n")
		b.WriteString("| | admin |\n|---|---|\n| before the signature | `" + string(demo.AdminBefore) + "` |\n| after (height " + strconv.FormatInt(demo.Height, 10) + ") | `" + string(demo.AdminAfter) + "` |\n\n")
		b.WriteString("The owner signed one tx on a stranger's tavern page — " + hashLink(demo.Lane, demo.Hash) + " — and lost admin. ")
		b.WriteString("Snapshot recorded by the curator at height " + strconv.FormatInt(demo.FiledAt, 10) + ", so it survives any later reset of the token. ")
		b.WriteString("Live state: [the token](/" + strings.TrimPrefix(demo.Token, "gno.land/") + ") · [the Crooked Latch](/" + strings.TrimPrefix(demo.Lure, "gno.land/") + ")\n\n")
		b.WriteString("```\ngnokey maketx call \\\n  -pkgpath " + demo.Lure + " \\\n  -func ClaimPint … <the token admin's key>\n```\n\n")
	}

	seeded, self, third, thirdClean := 0, 0, 0, 0
	curated.Iterate("", "", func(_ string, v any) bool {
		x := v.(*Audit)
		switch x.Kind {
		case "seeded":
			seeded++
		case "self":
			self++
		default:
			third++
			if x.Red+x.Open+x.Latent == 0 {
				thirdClean++
			}
		}
		return false
	})
	b.WriteString("## The ledger\n\n")
	if len(rows) > 0 {
		drawn := strconv.Itoa(len(rows)) + " curated audits"
		if nCurated > len(rows) {
			drawn = "the " + strconv.Itoa(len(rows)) + " newest of " + strconv.Itoa(nCurated) + " curated audits"
		}
		b.WriteString("![" + wallAlt(rows, drawn) + "](" + dataURI(wallSVG(rows, tally, dev)) + ")\n\n")
	}
	// non-zero buckets only, and the community filings beside them, so the
	// line adds up to the footer's Count()
	var kinds []string
	for _, k := range []struct {
		n    int
		word string
	}{{seeded, "seeded samples"}, {self, "self-audit"}, {third, "third-party"}, {Count() - nCurated, "non-curator (unverified)"}} {
		if k.n > 0 {
			kinds = append(kinds, strconv.Itoa(k.n)+" "+k.word)
		}
	}
	if len(kinds) > 0 {
		b.WriteString("Filed: " + strings.Join(kinds, " · ") + ".\n\n")
	}
	// a list, not a table: one line per audit reads at 390 px too
	curated.ReverseIterate("", "", func(_ string, v any) bool {
		b.WriteString("- " + entryLine(v.(*Audit)) + "\n")
		return false
	})
	b.WriteString("\n*▲ let in · ■ turned away · □ blocked · ◇ open · ◐ latent (local lane) · ○ not reproducible. Lane and heights on each audit page.*\n\n")
	if coverage != "" {
		if covHead != "" {
			b.WriteString("**Real realms.** " + covHead + " Names withheld until their authors are told." + namedLine(third, thirdClean) + "\n\n")
		}
		b.WriteString("<gno-details summary=\"The full scan of live onyx-1 realms\">\n\n" + coverage + "\n\n</gno-details>\n\n")
	}

	b.WriteString("## Keep them out\n\n")
	b.WriteString("#### <gno-icon name=\"shield-check\" /> Guard the function\n\n")
	b.WriteString("```go\nfunc SetAdmin(cur realm, a address) {\n\tmustBeCaller(admin, cur) // the direct caller, never the tx origin\n\tadmin = a\n}\n\nfunc mustBeCaller(want address, rlm realm) {\n\tif !rlm.IsCurrent() {\n\t\tpanic(\"whogoes: refused: stale realm value\")\n\t}\n\tif rlm.Previous().Address() != want {\n\t\tpanic(\"whogoes: refused: not the caller\")\n\t}\n}\n```\n\n")
	b.WriteString("Three guards, each checking `rlm.IsCurrent()` first. On Onyx they go inside your realm: its package approver leaves a `p/` package that takes a realm value parked. This registry's own `AddCurator` uses one.\n\n")
	b.WriteString("#### <gno-icon name=\"terminal\" /> Audit your realm\n\n")
	b.WriteString("```bash\nwgt audit gno.land/r/you/realm \\\n  --lane local --source onyx \\\n  --out ~/wgt-runs/realm\n```\n\n")
	b.WriteString("Reads the source on onyx-1, probes clones on a local gnodev chain at the Onyx commit and writes the matrix (run.json + every raw receipt) to the `--out` directory, outside the repo; no transaction goes to the original. Setup (gno at the Onyx commit, six local keys) is in the repo's README. Filing here is the curator's: `wgt file` publishes our own realms and third-party runs cleared by the disclosure rule. Any address can still call `FileAudit`; such a filing is listed, unverified, under community filings.\n\n")

	b.WriteString("<gno-button href=\"" + link("guards") + "\" label=\"Guard package\" /> <gno-button href=\"" + link("rules") + "\" label=\"How a cell is decided\" variant=\"outline\" />")
	if Count() > nCurated { // the button only when a non-curator filing exists
		b.WriteString(" <gno-button href=\"" + link("community") + "\" label=\"Community filings\" variant=\"outline\" />")
	}
	b.WriteString("\n\n")
	b.WriteString("---\n\n*registry v" + Version + " · " + strconv.Itoa(Count()) + " audits filed · " + strconv.Itoa(nCurated) + " by the curator · code: [github.com/edycutjong/whogoes](https://github.com/edycutjong/whogoes)*\n")
	return b.String()
}

// find answers the home form: the newest curated audit of a realm path. Only
// a realm path (isRealmPath: no backtick, no markup) is echoed back, so the
// query cannot inject markdown.
func find(q string) string {
	var b strings.Builder
	b.WriteString("# Who goes there?\n\n## Look a realm up\n\n")
	vals, _ := url.ParseQuery(q)
	t := strings.TrimSpace(vals.Get("target"))
	if strings.HasPrefix(t, "/r/") || strings.HasPrefix(t, "r/") {
		t = "gno.land/" + strings.TrimPrefix(t, "/")
	}
	switch {
	case t == "":
		b.WriteString("Paste a realm path, like `gno.land/r/you/realm`.\n\n")
	case !isRealmPath(t):
		b.WriteString("That is not a realm path. A realm path looks like `gno.land/r/you/realm`: letters, digits and `_ - . /`.\n\n")
	default:
		if id := Latest(t); id != 0 {
			x := get(id)
			b.WriteString("`" + t + "` is on the curated ledger.\n\n")
			b.WriteString("- " + entryLine(x) + "\n\n")
			b.WriteString("<gno-button href=\"" + link("a/"+strconv.FormatUint(id, 10)) + "\" label=\"Open the matrix\" />\n\n")
		} else {
			b.WriteString("No curated audit of `" + t + "` on this ledger yet. The curator files its own runs only; a third-party realm's red is published only after its author has been told.\n\n")
			b.WriteString("Audit it yourself (it reads the original and sends no transaction to it):\n\n```bash\nwgt audit " + t + " \\\n  --lane local --source onyx \\\n  --out ~/wgt-runs/" + shortName(strings.TrimSuffix(t, "/")) + "\n```\n\n")
			b.WriteString("Filings by other addresses are listed, unverified, under [community filings](" + link("community") + ").\n\n")
		}
	}
	b.WriteString(findForm())
	b.WriteString("[Back to the gate](" + base() + ")\n")
	return b.String()
}

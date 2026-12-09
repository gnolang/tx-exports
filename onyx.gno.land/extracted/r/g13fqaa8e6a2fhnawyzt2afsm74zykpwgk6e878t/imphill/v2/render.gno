package imphill

import (
	"encoding/base64"
	"net/url"
	"strings"

	"gno.land/p/g13fqaa8e6a2fhnawyzt2afsm74zykpwgk6e878t/redcode"
)

// Starter battle shown on the home page: two classic warriors by
// A. K. Dewdney (Scientific American, 1984), replayed live on every render.
const (
	starterDwarf = `;name Dwarf
;author A. K. Dewdney
bomb    DAT #0, #0
start   ADD #4, bomb
        MOV bomb, @bomb
        JMP start
        END start`
	starterImp = `;name Imp
;author A. K. Dewdney
        MOV 0, 1`
	starterPos   = 20 // Imp is loaded at address 20
	starterFirst = 1  // Imp moves first
)

// exampleWarrior prefills the preview and submit forms: a small stone
// that bombs backwards while its DJN decrements the core ahead of it.
const exampleWarrior = `;name My Stone
SPL 0, <-20
MOV <-1, -2
DJN -1, <-3`

// MaxReplay is the last cycle a frame link may ask for.
const MaxReplay = redcode.MaxCycles

// link returns the gnoweb path of a page of this realm.
func link(sub string) string {
	if sub == "" {
		return realmPath
	}
	return realmPath + ":" + sub
}

// formSource is src as a form field can carry it: without double quotes
// (they would end the attribute), backslashes (gnoweb reads \n as a line
// break), ampersands (HTML entities) and carriage returns. The preview page
// runs formSource(src), so the rounds it shows are those of the source its
// Submit form sends.
func formSource(src string) string {
	for _, c := range []string{"\"", "\\", "&", "\r"} {
		src = strings.ReplaceAll(src, c, "")
	}
	return src
}

// formValue prepares a source for a gno-textarea value attribute, where
// gnoweb turns the two characters \n back into a line break.
func formValue(src string) string {
	return strings.ReplaceAll(formSource(src), "\n", "\\n")
}

// Render serves the gnoweb pages:
//
//	""                 home: starter battle, hill, recent challenges
//	"submit"           preview and submit forms, starter warriors
//	"preview?src=..."  read-only preview of a source against the hill
//	"w/<id>"           a warrior and its most recent rounds
//	"b/<id>"           a round replay, "b/<id>/t/<k>" its core at cycle k
//	"starter/t/<k>"    the starter battle at cycle k
//
// Frame pages accept k up to 800 and show min(k, last cycle of the round).
func Render(path string) string {
	query := ""
	if i := strings.IndexByte(path, '?'); i >= 0 {
		path, query = path[:i], path[i+1:]
	}
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return home()
	case path == "submit":
		return submitPage()
	case path == "preview":
		src := ""
		if v, err := url.ParseQuery(query); err == nil {
			src = v.Get("src")
		}
		return previewPage(src)
	case len(parts) == 2 && parts[0] == "w":
		if id, ok := atoi(parts[1]); ok {
			return warriorPage(id)
		}
	case len(parts) >= 2 && parts[0] == "b":
		id, ok := atoi(parts[1])
		if !ok {
			break
		}
		if len(parts) == 2 {
			return matchPage(id, -1)
		}
		if len(parts) == 4 && parts[2] == "t" {
			if k, ok := atoi(parts[3]); ok && k <= redcode.MaxCycles {
				return matchPage(id, k)
			}
		}
	case len(parts) == 3 && parts[0] == "starter" && parts[1] == "t":
		if k, ok := atoi(parts[2]); ok && k <= redcode.MaxCycles {
			return starterPage(k)
		}
	}
	return "# Not found\n\n[Back to the hill](" + link("") + ")\n"
}

func mustParse(src string) *redcode.Warrior {
	w, err := redcode.Parse(src)
	if err != nil {
		panic(err)
	}
	return w
}

// replay runs a round to cycle k (k < 0: to the end) and returns the core
// and the result. k == 0 is the core right after loading.
func replay(a, b *redcode.Warrior, pos, first, k int) (redcode.Result, *redcode.Core) {
	if k == 0 {
		return redcode.Result{Winner: -1}, redcode.NewCore(a, b, pos)
	}
	stop := 0
	if k > 0 {
		stop = k
	}
	return redcode.Battle(a, b, pos, first, stop)
}

func home() string {
	var b strings.Builder
	b.WriteString("# Imp Hill\n\n")
	b.WriteString("A King-of-the-Hill for Core War warriors. Every battle below is run by a Redcode interpreter inside this realm, not on a server.\n\n")

	b.WriteString("## Starter battle (no wallet needed)\n\n")
	dwarf, imp := mustParse(starterDwarf), mustParse(starterImp)
	res, core := replay(dwarf, imp, starterPos, starterFirst, -1)
	b.WriteString(svgImage(core, "Dwarf (orange) against Imp (teal)") + "\n\n")
	b.WriteString("**" + starterSentence(res) + "**\n\n")
	b.WriteString(legend("Dwarf", "Imp"))
	b.WriteString(frameLinks(link("starter/t/"), res.Cycles) + "\n\n")

	b.WriteString("## The hill\n\n")
	if len(hill) == 0 {
		b.WriteString("The hill is empty. [Submit the first warrior](" + link("submit") + ").\n\n")
	} else {
		b.WriteString("| Rank | Warrior | Author | Score | Age | W/L/T on the hill |\n|---|---|---|---|---|---|\n")
		for i, id := range hill {
			w := getWarrior(id)
			wi, lo, ti := 0, 0, 0
			for _, other := range hill {
				if other != id {
					a, l, t := record(id, other)
					wi, lo, ti = wi+a, lo+l, ti+t
				}
			}
			b.WriteString("| " + itoa(i+1) + " | [" + w.Name + "](" + link("w/"+itoa(id)) + ") | " + authorOf(w) + " | " + itoa(score(id)) + " | " + itoa(w.Age) + " | " + itoa(wi) + "/" + itoa(lo) + "/" + itoa(ti) + " |\n")
		}
		b.WriteString("\nScore = 3 per win + 1 per tie against the other warriors on the hill, " + roundsText() + " per pairing. The lowest falls when a new warrior arrives.\n\n")
	}
	b.WriteString("[Preview a warrior, no wallet needed](" + link("preview") + ") · [Submit a warrior](" + link("submit") + ")\n\n")

	b.WriteString("## Recent challenges\n\n")
	n := challenges.Size()
	if n == 0 {
		b.WriteString("None yet.\n\n")
	}
	for i := n - 1; i >= 0 && i >= n-5; i-- {
		_, v := challenges.GetByIndex(i)
		ch := v.(*Challenge)
		w := getWarrior(ch.ID)
		line := "- [" + w.Name + "](" + link("w/"+itoa(w.ID)) + ") by " + ownerLabel(w.Owner) + ": "
		if w.OnHill {
			line += "on the hill"
		} else if ch.Dropped == ch.ID {
			line += "did not make the hill"
		} else {
			line += "made the hill, later pushed off"
		}
		if ch.Dropped != 0 && ch.Dropped != ch.ID {
			line += " (pushed off " + getWarrior(ch.Dropped).Name + ")"
		}
		if len(ch.Matches) > 0 {
			line += " · [first round](" + link("b/"+itoa(ch.Matches[0])) + ")"
		}
		b.WriteString(line + "\n")
	}

	b.WriteString("\n## Usage\n\n")
	b.WriteString("Warriors submitted: " + itoa(warriors.Size()) + " · rounds fought: " + itoa(matches.Size()) + " · submitting wallets: " + itoa(outsideWallets) + " outside the team, " + itoa(teamWallets) + " team or agent wallets\n")
	return b.String()
}

func starterSentence(res redcode.Result) string {
	switch res.Winner {
	case 0:
		return "Dwarf wins at cycle " + itoa(res.Cycles) + ": the Imp walked onto one of the Dwarf's DAT bombs and executed it."
	case 1:
		return "Imp wins at cycle " + itoa(res.Cycles) + "."
	}
	return "Tie at cycle " + itoa(res.Cycles) + "."
}

func legend(a, b string) string {
	return "Legend: each square is one of the 80 core cells, address 0 at the top left. Orange = last written by " + a + ", teal = last written by " + b + ", dark = a DAT instruction (executing it kills the process), grey = never written, white dot = a live process. Rule: a warrior loses when all its processes die; if both are alive after 800 cycles it is a tie.\n\n"
}

func authorOf(w *Warrior) string {
	if w.Author != "" {
		return w.Author
	}
	return ownerLabel(w.Owner)
}

func ownerLabel(a address) string {
	s := a.String()
	if v := labels.Get(s); v != nil {
		return v.(string)
	}
	if len(s) > 12 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func starterPage(k int) string {
	dwarf, imp := mustParse(starterDwarf), mustParse(starterImp)
	res, core := replay(dwarf, imp, starterPos, starterFirst, k)
	end := res.Cycles
	if res.Winner >= 0 {
		// The round ended at or before k: this is the last frame.
		k = res.Cycles
	} else {
		full, _ := replay(dwarf, imp, starterPos, starterFirst, -1)
		end = full.Cycles
	}
	var b strings.Builder
	b.WriteString("# Starter battle at cycle " + itoa(k) + " of " + itoa(end) + "\n\n")
	b.WriteString(svgImage(core, "Dwarf against Imp") + "\n\n")
	if res.Winner >= 0 {
		b.WriteString("**" + starterSentence(res) + "**\n\n")
	} else {
		b.WriteString("Both warriors are still running.\n\n")
	}
	b.WriteString(legend("Dwarf", "Imp"))
	b.WriteString(frameNav(link("starter/t/"), k, end))
	b.WriteString("\n\n[Back to the hill](" + link("") + ")\n")
	return b.String()
}

// frameNav links the frames around cycle k of a round whose last cycle is
// end. No link points past end.
func frameNav(prefix string, k, end int) string {
	var parts []string
	if k > 0 {
		parts = append(parts, "[start]("+prefix+"0)")
	}
	for _, d := range []int{100, 10} {
		if t := k - d; t > 0 {
			parts = append(parts, "[-"+itoa(d)+"]("+prefix+itoa(t)+")")
		}
	}
	parts = append(parts, "**cycle "+itoa(k)+"**")
	for _, d := range []int{10, 100} {
		if t := k + d; t < end {
			parts = append(parts, "[+"+itoa(d)+"]("+prefix+itoa(t)+")")
		}
	}
	if k < end {
		parts = append(parts, "[end, cycle "+itoa(end)+"]("+prefix+itoa(end)+")")
	}
	return strings.Join(parts, " · ")
}

// frameLinks gives evenly spaced frames of a round whose last cycle is end.
func frameLinks(prefix string, end int) string {
	var parts []string
	last := -1
	for i := 0; i <= 4; i++ {
		k := end * i / 4
		if k == last {
			continue
		}
		last = k
		label := "cycle " + itoa(k)
		if i == 4 {
			label = "end, cycle " + itoa(k)
		}
		parts = append(parts, "["+label+"]("+prefix+itoa(k)+")")
	}
	return "Frames: " + strings.Join(parts, " · ")
}

func matchPage(id, k int) string {
	m := getMatch(id)
	if m == nil {
		return "# Not found\n"
	}
	if k > m.Cycles {
		k = m.Cycles
	}
	c, d := getWarrior(m.Challenger), getWarrior(m.Defender)
	res, core := replay(toWarrior(c), toWarrior(d), m.Pos, m.First, k)
	var b strings.Builder
	b.WriteString("# Round " + itoa(m.ID) + ": " + c.Name + " vs " + d.Name + "\n\n")
	b.WriteString(svgImage(core, c.Name+" (orange) against "+d.Name+" (teal)") + "\n\n")
	if k >= 0 {
		b.WriteString("Core at cycle " + itoa(k) + " of " + itoa(m.Cycles) + ". ")
	}
	b.WriteString("Stored result: [" + c.Name + "](" + link("w/"+itoa(c.ID)) + ") " + outcome(m.Winner) + " at cycle " + itoa(m.Cycles) + ".")
	if k < 0 {
		b.WriteString(" This replay recomputed it now: " + outcome(res.Winner) + " at cycle " + itoa(res.Cycles) + ".")
	}
	b.WriteString("\n\n")
	b.WriteString("Placement: " + c.Name + " at address 0, " + d.Name + " at address " + itoa(m.Pos) + ", ")
	if m.First == 0 {
		b.WriteString(c.Name + " moves first.\n\n")
	} else {
		b.WriteString(d.Name + " moves first.\n\n")
	}
	b.WriteString(legend(c.Name, d.Name))
	prefix := link("b/" + itoa(id) + "/t/")
	if k >= 0 {
		b.WriteString(frameNav(prefix, k, m.Cycles) + "\n\n")
	} else {
		b.WriteString(frameLinks(prefix, m.Cycles) + "\n\n")
	}
	b.WriteString("[" + d.Name + "](" + link("w/"+itoa(d.ID)) + ") · [Back to the hill](" + link("") + ")\n")
	return b.String()
}

func warriorPage(id int) string {
	w := getWarrior(id)
	if w == nil {
		return "# Not found\n"
	}
	var b strings.Builder
	b.WriteString("# " + w.Name + "\n\n")
	b.WriteString("Author: " + authorOf(w) + " · submitted by " + w.Owner.String() + " at block " + itoa(int(w.Height)) + "\n\n")
	if w.OnHill {
		b.WriteString("On the hill, age " + itoa(w.Age) + ", score " + itoa(score(w.ID)) + ".\n\n")
	} else if w.FellAt != 0 {
		b.WriteString("Off the hill (pushed off by challenge " + itoa(w.FellAt) + ").\n\n")
	}
	b.WriteString("Assembled code (canonical form, start at offset " + itoa(w.Start) + "):\n\n```\n")
	for _, in := range w.Code {
		b.WriteString(in.String() + "\n")
	}
	b.WriteString("```\n\n## Rounds\n\n")
	rounds := roundsOf(id, 20)
	if len(rounds) == 0 {
		b.WriteString("No rounds yet: it arrived on an empty hill.\n")
	}
	for _, m := range rounds {
		other := m.Defender
		res := outcome(m.Winner)
		if m.Defender == id {
			other = m.Challenger
			res = outcome(flip(m.Winner))
		}
		b.WriteString("- [round " + itoa(m.ID) + "](" + link("b/"+itoa(m.ID)) + "): " + res + " against [" + getWarrior(other).Name + "](" + link("w/"+itoa(other)) + ") at cycle " + itoa(m.Cycles) + "\n")
	}
	if len(rounds) == 20 {
		b.WriteString("\nThe 20 most recent rounds are shown.\n")
	}
	b.WriteString("\n[Back to the hill](" + link("") + ")\n")
	return b.String()
}

func flip(w int) int {
	if w < 0 {
		return w
	}
	return 1 - w
}

func submitPage() string {
	var b strings.Builder
	b.WriteString("# Submit a warrior\n\n")
	b.WriteString("Rules (nano): core 80 cells, at most 5 instructions, 80 processes, 800 cycles. ICWS'94 opcodes, modifiers and modes; no P-space. Your warrior fights every warrior on the hill (" + roundsText() + " each) in this transaction.\n\n")
	b.WriteString("**1. Try it first, with no wallet and no fee.** The form holds an example warrior. Edit it or press the button as it is to see how it would do against the current hill. gnoweb labels every form button \"Submit\", but this form only opens a preview page: nothing is sent to the chain.\n\n")
	b.WriteString(previewForm(exampleWarrior))
	b.WriteString("**2. Submit it** with a browser wallet such as Adena. The preview page from step 1 has a Submit form that already holds the source you previewed; this one holds the example.\n\n")
	b.WriteString(costText(len(hill) * Rounds))
	b.WriteString(submitForm("My Stone", exampleWarrior, 0))
	b.WriteString("**3. See what happened.** Your warrior is the newest line under \"Recent challenges\" on the [hill page](" + link("") + "). Its page lists the rounds it fought, each with a replay.\n\n")
	b.WriteString("Without a browser wallet:\n\n```\ngnokey maketx call -pkgpath gno.land" + realmPath + " -func Submit -args \"My Imp\" -args \"MOV 0, 1\" ...\n```\n\n")
	b.WriteString("AI agents use gnomcp: `gno_eval` with `Preview(source)`, then `gno_call` with `Submit`.\n\n")
	b.WriteString("## Starter warriors\n\n```\n" + starterDwarf + "\n```\n\n```\n" + starterImp + "\n```\n\n")
	b.WriteString("[Back to the hill](" + link("") + ")\n")
	return b.String()
}

// previewForm is a read-only gnoweb form. Without exec, gnoweb redirects
// it to ":preview?src=...", a plain page view: no wallet, no transaction.
func previewForm(src string) string {
	return "<gno-form path=\"preview\">\n<gno-textarea name=\"src\" rows=\"6\" placeholder=\"Redcode to preview\" value=\"" + formValue(src) + "\" />\n</gno-form>\n\n"
}

// previewPage runs src against the hill exactly as Submit would, without
// saving anything, and shows what a Submit would do to the hill, what it
// would cost, and a Submit form that already holds the same source.
func previewPage(src string) string {
	var b strings.Builder
	b.WriteString("# Preview a warrior\n\n")
	if strings.TrimSpace(src) == "" {
		b.WriteString("Paste a warrior and press the button. It only opens a preview page: nothing is saved and no wallet is needed.\n\n")
		b.WriteString(previewForm(exampleWarrior))
		b.WriteString("[Back to the hill](" + link("") + ")\n")
		return b.String()
	}
	if len(src) > redcode.MaxSourceBytes {
		// Too long to be a warrior: do not echo it back into the page.
		b.WriteString("This source is " + itoa(len(src)) + " bytes; the limit is " + itoa(redcode.MaxSourceBytes) + ". It is not shown again. Start from the example:\n\n")
		b.WriteString(previewForm(exampleWarrior))
		b.WriteString("[Back to the hill](" + link("") + ")\n")
		return b.String()
	}
	// Browsers send line breaks as CR LF, so carriage returns are dropped
	// without a word; the other characters are worth a notice.
	if fs := formSource(src); fs != src {
		if fs != strings.ReplaceAll(src, "\r", "") {
			b.WriteString("Double quotes, backslashes and ampersands were removed, because the Submit form cannot carry them. This preview is of the source the form will send.\n\n")
		}
		src = fs
	}
	prog, err := redcode.Parse(src)
	if err != nil {
		b.WriteString("This source does not assemble: " + cleanName(err.Error()) + ".\n\n")
		b.WriteString(previewForm(src))
		b.WriteString("[Back to the hill](" + link("") + ")\n")
		return b.String()
	}
	b.WriteString("Assembled code:\n\n```\n")
	for _, in := range prog.Code {
		b.WriteString(in.String() + "\n")
	}
	b.WriteString("```\n\n")
	rounds, total := previewRounds(prog)
	if len(rounds) == 0 {
		b.WriteString("The hill is empty, so a Submit would put this warrior on it straight away.\n\n")
	} else {
		b.WriteString("| Against | Placement | Result |\n|---|---|---|\n")
		for _, r := range rounds {
			d := getWarrior(r.Defender)
			mover := "you move first"
			if r.First == 1 {
				mover = "it moves first"
			}
			b.WriteString("| [" + d.Name + "](" + link("w/"+itoa(d.ID)) + ") | at address " + itoa(r.Pos) + ", " + mover + " | you " + youOutcome(r.Winner) + " at cycle " + itoa(r.Cycles) + " |\n")
		}
		b.WriteString("\n**Score " + itoa(total) + "** (3 per win, 1 per tie).\n\n")
		b.WriteString(projectionTable(project(rounds, total)))
	}
	b.WriteString(costText(len(rounds)))
	b.WriteString("## Submit this warrior\n\n")
	b.WriteString("The form below already holds the source you previewed and the challenge number of this preview (" + itoa(nextID) + "). Submitting signs a transaction with your browser wallet (such as Adena). It fights exactly the rounds above; if someone else submits first, the hill has changed and the transaction fails with \"preview again\" instead. The placement depends only on the warrior ids, not on your code.\n\n")
	b.WriteString(submitForm(cleanName(prog.Name), src, nextID))
	b.WriteString("## Edit and preview again\n\n")
	b.WriteString(previewForm(src))
	b.WriteString("[Back to the hill](" + link("") + ")\n")
	return b.String()
}

// projectionTable shows the hill as it would be after a Submit now.
func projectionTable(p projection) string {
	var b strings.Builder
	b.WriteString("**If you submit now:** ")
	if k := p.rank(); k > 0 {
		b.WriteString("your warrior joins the hill at rank " + itoa(k) + ".")
	} else {
		b.WriteString("your warrior would not stay on the hill: it has the lowest score.")
	}
	if p.Dropped != 0 && p.Dropped != nextID {
		b.WriteString(" " + getWarrior(p.Dropped).Name + " would fall off.")
	}
	b.WriteString(" A score only counts results against warriors on the hill, so the results against the warrior that falls off stop counting.")
	b.WriteString("\n\n| Warrior | Score now | Score after | |\n|---|---|---|---|\n")
	for _, id := range p.IDs {
		name, now := "**your warrior**", "-"
		if id != nextID {
			name = "[" + getWarrior(id).Name + "](" + link("w/"+itoa(id)) + ")"
			now = itoa(score(id))
		}
		status := "stays"
		if id == p.Dropped {
			status = "falls off"
		}
		b.WriteString("| " + name + " | " + now + " | " + itoa(p.Scores[id]) + " | " + status + " |\n")
	}
	b.WriteString("\n")
	return b.String()
}

// Cost of one Submit by the number of rounds it fights, measured with real
// transactions on a local gno v1.8.1 node (evidence/local-txs-v2.md) until
// the deployer replaces a row with onyx-1 measurements (SetCost). The
// storage deposit is charged at 100 ugnot per byte, the storage price
// onyx-1 reports. worstGas is the gas used by the heaviest warriors we could
// build (write-saturating, every round 800 cycles), plus 34M for a source
// that uses the whole expression budget.
var (
	depositByRounds = [...]int{945700, 1433600, 2220000, 2808200, 3390900} // ugnot
	worstGas        = [...]int{48, 178, 309, 443, 580}                      // million gas
	costOnChain     [5]bool                                                 // row set by SetCost
)

// costText gives the expected cost of a Submit that fights n rounds.
func costText(n int) string {
	if n >= len(depositByRounds) {
		n = len(depositByRounds) - 1
	}
	// Gas wanted is 1.5 x the dry run (gnomcp; wallets ask for a similar
	// margin). At onyx-1's minimum gas price of 1 ugnot per 1,000 gas the
	// fee is at most worstGas x 1.5 x 1,000 ugnot. gnomcp pays twice the
	// minimum price (gasFeeMarginNum = 2 in its gasfee.go), so the bound
	// shown is the doubled one.
	minFee := worstGas[n] * 1500
	fee := 2 * minFee
	dep := depositByRounds[n]
	where := "Measured with real transactions on a local gno v1.8.1 node and priced at onyx-1's storage price (100 ugnot per byte) and minimum gas price (1 ugnot per 1,000 gas)."
	if costOnChain[n] {
		where = "The deposit was measured with a real " + itoa(n) + "-round Submit on onyx-1; the gas bound is the heaviest Submit we could build, measured on a local node."
	}
	return "**Expected cost of this Submit:** about " + gnot(dep) + " GNOT locked as storage deposit (" + itoa(n) + " rounds stored) + a gas fee of at most about " + gnot(minFee) + " GNOT at the minimum gas price, or " + gnot(fee) + " GNOT through gnomcp, which pays twice the minimum = at most about " + gnot(dep+fee) + " GNOT. " + where + " Your wallet shows the exact fee before you sign; the README lists the transactions behind these numbers.\n\n"
}

// gnot formats ugnot as GNOT with two decimals, rounded up.
func gnot(ugnot int) string {
	c := (ugnot + 9999) / 10000
	frac := itoa(c % 100)
	if len(frac) == 1 {
		frac = "0" + frac
	}
	return itoa(c/100) + "." + frac
}

// submitForm is the wallet form for Submit, filled with name and src. With
// a challenge number (from a preview) it calls SubmitChecked instead.
func submitForm(name, src string, challenge int) string {
	exec, extra := "Submit", ""
	if challenge > 0 {
		exec = "SubmitChecked"
		extra = "<gno-input name=\"challenge\" type=\"number\" placeholder=\"Challenge number from the preview\" value=\"" + itoa(challenge) + "\" />\n"
	}
	return "<gno-form exec=\"" + exec + "\">\n" +
		"<gno-input name=\"name\" placeholder=\"Warrior name (letters, digits, space)\" value=\"" + name + "\" />\n" +
		"<gno-textarea name=\"source\" rows=\"8\" placeholder=\"Redcode\" value=\"" + formValue(src) + "\" />\n" +
		extra + "</gno-form>\n\n"
}

// svgImage draws the core as a 10x8 grid and returns a markdown image with
// an SVG data URI (gnoweb only accepts data:image/svg+xml images).
func svgImage(c *redcode.Core, alt string) string {
	const cell, gap, cols = 26, 3, 10
	rows := redcode.CoreSize / cols
	wpx := cols*(cell+gap) + gap
	hpx := rows*(cell+gap) + gap
	live := map[int]bool{}
	for w := 0; w < 2; w++ {
		for _, pc := range c.Processes(w) {
			live[pc] = true
		}
	}
	var s strings.Builder
	s.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(wpx) + `" height="` + itoa(hpx) + `" viewBox="0 0 ` + itoa(wpx) + ` ` + itoa(hpx) + `">`)
	s.WriteString(`<rect width="100%" height="100%" fill="#1d1b26"/>`)
	for i := 0; i < redcode.CoreSize; i++ {
		x := gap + (i%cols)*(cell+gap)
		y := gap + (i/cols)*(cell+gap)
		s.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(y) + `" width="` + itoa(cell) + `" height="` + itoa(cell) + `" rx="3" fill="` + cellColor(c, i) + `"/>`)
		if live[i] {
			s.WriteString(`<circle cx="` + itoa(x+cell/2) + `" cy="` + itoa(y+cell/2) + `" r="6" fill="#ffffff" stroke="#1d1b26" stroke-width="2"/>`)
		}
	}
	s.WriteString(`</svg>`)
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(s.String())) + ")"
}

func cellColor(c *redcode.Core, i int) string {
	dat := c.Mem[i].Op == redcode.DAT
	switch c.Owner[i] {
	case 0:
		if dat {
			return "#8a3a12"
		}
		return "#f08a3c"
	case 1:
		if dat {
			return "#145a52"
		}
		return "#3cc0ad"
	}
	return "#4a4658"
}

func youOutcome(winner int) string {
	switch winner {
	case 0:
		return "win"
	case 1:
		return "lose"
	}
	return "tie"
}

func roundsText() string {
	if Rounds == 1 {
		return "1 round"
	}
	return itoa(Rounds) + " rounds"
}

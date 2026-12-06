package crossnotes

import (
	"math"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/bridging"
)

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", renderHome)
	router.HandleFunc("note/{id}", renderNote)
	router.HandleFunc("rater/{addr}", renderRater)
	router.HandleFunc("how", renderHow)
	router.HandleFunc("all", renderAll)
	router.HandleFunc("all/{page}", renderAll)
}

// Render draws the realm's pages in gnoweb.
func Render(path string) string {
	return router.Render(path)
}

func statusWord(st bridging.Status) string {
	switch st {
	case bridging.CurrentlyHelpful:
		return "Shown"
	case bridging.CurrentlyNotHelpful:
		return "Not shown (rated not helpful)"
	}
	return "Needs more ratings"
}

func statusIcon(st bridging.Status) string {
	switch st {
	case bridging.CurrentlyHelpful:
		return "🟢"
	case bridging.CurrentlyNotHelpful:
		return "⚪"
	}
	return "🟡"
}

func short(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return strings.TrimSpace(string(r[:n])) + "…"
}

// mdSafe keeps note text from becoming markdown links, headings or html.
func mdSafe(s string) string {
	r := strings.NewReplacer("<", "&lt;", ">", "&gt;", "[", "(", "]", ")", "*", "∗", "_", "\\_", "#", "＃", "|", "¦", "\n", " ")
	return r.Replace(s)
}

func counts() (shown, notShown, nmr int) { return shownCount, notShownCount, needsMoreCount }

// edge returns up to k notes that need more ratings, closest to being shown first.
func edge(k int) []*Note {
	// keep the k highest intercepts among notes that need more ratings (scores only, no parsing)
	ids, ins := []string{}, []float64{}
	for _, id := range allIDs() {
		in, f, st := score(id)
		if st != bridging.NeedsMoreRatings || ratingCount(id) < bridging.MinRatings || math.Abs(f) >= model.MaxFactor {
			continue
		}
		j := len(ids)
		ids, ins = append(ids, id), append(ins, in)
		for ; j > 0 && ins[j] > ins[j-1]; j-- {
			ids[j], ids[j-1], ins[j], ins[j-1] = ids[j-1], ids[j], ins[j-1], ins[j]
		}
		if len(ids) > k {
			ids, ins = ids[:k], ins[:k]
		}
	}
	out := make([]*Note, len(ids))
	for i, id := range ids {
		out[i] = mustNote(id)
	}
	return out
}

func noteLine(n *Note) string {
	return ufmt.Sprintf("%s **%s** · [open](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1:note/%s)\n> %s\n\n",
		statusIcon(n.Status), statusWord(n.Status), n.ID, mdSafe(short(n.Text, 160)))
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	shown, notShown, nmr := counts()
	var b strings.Builder
	b.WriteString("# Crossnotes\n\n")
	b.WriteString("**A note on a post is shown only when people who usually disagree both rate it helpful.**\n\n")
	b.WriteString("These are real notes written on X, with their real ratings, scored by X's own open-source rule inside this realm. ")
	b.WriteString("The realm has no owner: nobody can edit or delete a note, a rating or a result.\n\n")
	b.WriteString(ufmt.Sprintf("🟢 %d shown · 🟡 %d need more ratings · ⚪ %d rated not helpful · %d ratings from gno.land · %d status changes caused here\n\n",
		shown, nmr, notShown, ratings, flips))
	if statHeldOut > 0 {
		b.WriteString(ufmt.Sprintf("> Tested on %d real notes it never saw, against X's own status. When this rule shows a note, X shows it too %s%% of the time. Counting votes: %s%%. [How it was measured](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1:how)\n\n",
			statHeldOut, statRealmPrec, statBasePrec))
	}
	b.WriteString("## One rating away\n\n")
	b.WriteString("These notes need more ratings and are closest to being shown. A helpful rating counts most when it comes from the side that usually disagrees with the note's supporters.\n\n")
	for _, n := range edge(5) {
		b.WriteString(noteLine(n))
	}
	b.WriteString("## Start here\n\n")
	b.WriteString(ufmt.Sprintf("Rate %d notes so the realm can place you on the axis; after that your ratings move notes. Each rating is one transaction.\n\n", PlaceAfter))
	k := 0
	for _, id := range allIDs() {
		n := mustNote(id)
		if n.Calibrate && k < 3 {
			b.WriteString(noteLine(n))
			k++
		}
	}
	b.WriteString("[All notes](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1:all) · [How it works](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1:how) · ")
	b.WriteString("[Add a note](" + txlink.Call("AddNote") + ")\n\n")
	b.WriteString("---\n*Data: X Community Notes public data (" + statSource + "). Scoring rule: github.com/twitter/communitynotes (Apache-2.0).*\n")
	res.Write(b.String())
}

const PageSize = 40

func renderAll(res *mux.ResponseWriter, req *mux.Request) {
	page, _ := strconv.Atoi(req.GetVar("page"))
	ids := allIDs()
	pages := (len(ids) + PageSize - 1) / PageSize
	if page < 0 || page >= pages {
		page = 0
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# All notes\n\nPage %d of %d · [Home](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1)\n\n", page+1, pages))
	end := (page + 1) * PageSize
	if end > len(ids) {
		end = len(ids)
	}
	for _, id := range ids[page*PageSize : end] {
		b.WriteString(noteLine(mustNote(id)))
	}
	if page > 0 {
		b.WriteString(ufmt.Sprintf("[Previous page](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1:all/%d) ", page-1))
	}
	if page+1 < pages {
		b.WriteString(ufmt.Sprintf("[Next page](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1:all/%d)", page+1))
	}
	res.Write(b.String())
}

// axisChart draws who rated the note helpful (green, up) and not helpful (grey, down)
// across the rater axis.
func axisChart(n *Note) string {
	const W, H, pad = 640, 220, 20
	c := svg.NewCanvas(W, H)
	c.AddStyle("text", "font-family:sans-serif;font-size:13px;fill:#57606a")
	max := 1
	for i := 0; i < Bins; i++ {
		if n.Helpful[i] > max {
			max = n.Helpful[i]
		}
		if n.Unhelpful[i] > max {
			max = n.Unhelpful[i]
		}
	}
	mid := H / 2
	bw := (W - 2*pad) / Bins
	c.Append(svg.NewRectangle(pad, mid, W-2*pad, 1, "#d0d7de"))
	for i := 0; i < Bins; i++ {
		x := pad + i*bw + 4
		hh := n.Helpful[i] * (mid - 30) / max
		uh := n.Unhelpful[i] * (mid - 30) / max
		if hh > 0 {
			c.Append(svg.NewRectangle(x, mid-hh, bw-8, hh, "#2da44e"))
		}
		if uh > 0 {
			c.Append(svg.NewRectangle(x, mid+1, bw-8, uh, "#afb8c1"))
		}
	}
	c.Append(svg.NewText(pad, 16, "rated helpful ↑", "#2da44e"))
	c.Append(svg.NewText(pad, H-6, "← one side of the axis", "#57606a"))
	c.Append(svg.NewText(W-pad-150, H-6, "the other side →", "#57606a"))
	return c.Render("Who rated this note, by where they sit on the axis")
}

// meter draws the agreement score against the bar for being shown.
func meter(n *Note) string {
	const W, H = 640, 54
	c := svg.NewCanvas(W, H)
	c.AddStyle("text", "font-family:sans-serif;font-size:13px;fill:#57606a")
	lo, hi := 0.0, 1.0 // agreement shown as Mu + intercept: the rating a neutral rater is expected to give
	pos := func(v float64) int {
		if v < lo {
			v = lo
		}
		if v > hi {
			v = hi
		}
		return 20 + int((v-lo)/(hi-lo)*float64(W-40))
	}
	c.Append(svg.NewRectangle(20, 24, W-40, 8, "#eaeef2"))
	fill := "#d4a72c"
	if n.Status == bridging.CurrentlyHelpful {
		fill = "#2da44e"
	} else if n.Status == bridging.CurrentlyNotHelpful {
		fill = "#afb8c1"
	}
	x0 := pos(0)
	x1 := pos(agreement(n.Intercept))
	if x1 >= x0 {
		c.Append(svg.NewRectangle(x0, 24, x1-x0+1, 8, fill))
	} else {
		c.Append(svg.NewRectangle(x1, 24, x0-x1+1, 8, fill))
	}
	bar := pos(agreement(model.HelpfulMin))
	c.Append(svg.NewRectangle(bar, 14, 2, 28, "#1f2328"))
	c.Append(svg.NewText(bar-34, 12, "shown at "+bridging.Fmt2(agreement(model.HelpfulMin)), "#1f2328"))
	c.Append(svg.NewText(20, 52, "agreement across sides: "+bridging.Fmt2(agreement(n.Intercept)), "#57606a"))
	return c.Render("Agreement score against the bar for being shown")
}

func renderNote(res *mux.ResponseWriter, req *mux.Request) {
	id := req.GetVar("id")
	n := getNote(id)
	if n == nil {
		res.Write("# Not found\n\nNo note " + mdSafe(id) + ". [Home](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1)")
		return
	}
	s := combined(n)
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s %s\n\n", statusIcon(n.Status), statusWord(n.Status)))
	b.WriteString("> " + mdSafe(n.Text) + "\n\n")
	b.WriteString("Note on [this post](" + n.PostURL + ")")
	if n.Seeded {
		b.WriteString(" · written on X, note " + n.ID)
	} else {
		b.WriteString(" · added on gno.land by " + n.Author.String())
	}
	b.WriteString("\n\n")
	b.WriteString(meter(n) + "\n\n")
	b.WriteString(axisChart(n) + "\n\n")
	lean := "both sides rate it alike"
	if n.Factor > 0.15 {
		lean = "liked more by one side (right of the axis)"
	} else if n.Factor < -0.15 {
		lean = "liked more by one side (left of the axis)"
	}
	b.WriteString(ufmt.Sprintf("%d ratings (%d from gno.land). Lean: %s (%s). ", s.N, n.Live.N, lean, bridging.Fmt(n.Factor)))
	if n.Status != bridging.CurrentlyHelpful {
		b.WriteString(ufmt.Sprintf("Needs %s more agreement to be shown.", bridging.Fmt2(model.GapToShown(n.Intercept))))
	}
	b.WriteString("\n\n")
	if n.Seeded {
		same := "the same as"
		if bridging.ParseStatus(n.XStatus) != n.Status {
			same = "different from"
		}
		b.WriteString(ufmt.Sprintf("X's own result for this note: **%s**, %s this realm's.\n\n",
			statusWord(bridging.ParseStatus(n.XStatus)), same))
	}
	b.WriteString("## Rate it\n\n")
	b.WriteString("[Helpful](" + txlink.Call("Rate", "noteID", n.ID, "level", "helpful") + ") · ")
	b.WriteString("[Somewhat helpful](" + txlink.Call("Rate", "noteID", n.ID, "level", "somewhat") + ") · ")
	b.WriteString("[Not helpful](" + txlink.Call("Rate", "noteID", n.ID, "level", "not") + ")\n\n")
	if n.Height > 0 {
		b.WriteString("Status last changed at block " + strconv.FormatInt(n.Height, 10) + ".\n\n")
	}
	b.WriteString("[Home](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1) · [How it works](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1:how)\n")
	res.Write(b.String())
}

func renderRater(res *mux.ResponseWriter, req *mux.Request) {
	a := address(req.GetVar("addr"))
	r := GetRater(a)
	var b strings.Builder
	b.WriteString("# Rater " + mdSafe(short(a.String(), 14)) + "\n\n")
	if len(r.Notes) == 0 {
		b.WriteString("No ratings yet. [Start here](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1)\n")
		res.Write(b.String())
		return
	}
	if !r.Placed {
		b.WriteString(ufmt.Sprintf("Rated %d of %d notes needed to be placed.\n\n", len(r.Notes), PlaceAfter))
	} else {
		b.WriteString(ufmt.Sprintf("Placed at %s on the axis (left is negative). Your ratings now move notes.\n\n", bridging.Fmt(r.Factor)))
	}
	for i, id := range r.Notes {
		n := mustNote(id)
		b.WriteString(ufmt.Sprintf("- %s [%s](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1:note/%s): you said %s\n", statusIcon(n.Status), mdSafe(short(n.Text, 60)), id, levelWord(r.Values[i])))
	}
	res.Write(b.String())
}

func levelWord(v float64) string {
	if v >= bridging.Helpful {
		return "helpful"
	}
	if v >= bridging.SomewhatHelpful {
		return "somewhat helpful"
	}
	return "not helpful"
}

func renderHow(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(`# How it works

Every rating is modelled as: **rating ≈ note's agreement score + rater's generosity + rater's position × note's lean.** A note's agreement score is the rating a rater with average generosity, sitting in the middle of the axis, is expected to give it (0 = not helpful, 1 = helpful).

Position and lean are one number each, on the one axis that best explains how raters disagree. If only one side likes a note, the model explains that with the note's lean, and its agreement score stays low. If people on both sides like it, only a high agreement score explains it. A note is **shown** when its agreement score reaches **` + bridging.Fmt2(agreement(model.HelpfulMin)) + `** and its lean stays under ` + bridging.Fmt2(model.MaxFactor) + `. X uses the same rule; its thresholds were re-chosen for this data (see the repository's README).

**What runs here.** The rule and the solver are the package [bridging](/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/bridging). With the raters' positions fixed, a note's score is the exact solution of a 2×2 equation built from five running totals, so a rating costs the same gas however many ratings a note has. A new account is placed on the axis from its first ` + strconv.Itoa(PlaceAfter) + ` ratings, with the notes' scores fixed. Raters from X keep the positions learned offline from all their ratings in the slice.

**Where the data comes from.** Notes and ratings are X's public Community Notes data (` + statSource + `). Positions of X raters and the base value were learned offline with the same solver (alternating least squares), on notes kept apart from the ones used to measure agreement. Scripts: the repository's data folder.

**How well it matches X.** On ` + strconv.Itoa(statHeldOut) + ` real notes it never saw, when this rule shows a note X shows it too ` + statRealmPrec + `% of the time; a rule that counts votes, tuned on the same data and given the same ratings, gets ` + statBasePrec + `% (difference, 95% interval: ` + statPrecCI + ` points). Overall agreement across X's three statuses is about the same for both (balanced accuracy ` + statRealmBal + `% vs ` + statBaseBal + `%).

**What it is not.** X runs more models (topic and group models, tag filters) on top of this core; this realm runs the core only, so some results differ from X's.

[Home](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1)`)
}

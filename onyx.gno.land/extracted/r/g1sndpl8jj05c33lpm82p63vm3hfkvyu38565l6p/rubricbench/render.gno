package rubricbench

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	jury "gno.land/p/g1sndpl8jj05c33lpm82p63vm3hfkvyu38565l6p/jurybench"
)

// msPerBlock is Onyx's measured average block time (~3.7 s), used only to
// show approximate time left.
const msPerBlock = 3700

const realmLink = "/r/g1sndpl8jj05c33lpm82p63vm3hfkvyu38565l6p/rubricbench"

// maxHomeCases bounds the open-case table on the overview page.
const maxHomeCases = 20

// Render serves the realm's pages: "" (overview), "leaderboard",
// "evaluator/<address>", "case/<id>" and "how-it-works".
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "leaderboard":
		return renderLeaderboard()
	case path == "how-it-works":
		return renderHow()
	case strings.HasPrefix(path, "evaluator/"):
		return renderEvaluator(strings.TrimPrefix(path, "evaluator/"))
	case strings.HasPrefix(path, "case/"):
		return renderCase(strings.TrimPrefix(path, "case/"))
	}
	return notFound()
}

func nav() string {
	return "[Overview](" + realmLink + ") · [Leaderboard](" + realmLink + ":leaderboard) · [How it works](" + realmLink + ":how-it-works)\n\n"
}

func notFound() string {
	return "# Not found\n\n" + nav() + "> [!WARNING]\n> This page does not exist.\n"
}

// ---------- overview ----------

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Rubric\n\n")
	b.WriteString("Raters and AI judges, ranked by how often they agree with a staked jury.\n\n")
	b.WriteString(nav())
	b.WriteString("> [!NOTE]\n> Onyx testnet. Test GNOT only. No real money.\n\n")

	ids := OpenCases(0, 1000)
	b.WriteString("| RATERS | TOTAL STAKED | OPEN CASES | CASES SO FAR |\n|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(court.JurorCount()) + " | " + gnot(court.TotalStake()) + " | " +
		strconv.Itoa(len(ids)) + " | " + u64s(court.CaseCount()) + " |\n\n")
	b.WriteString("Minimum to join a jury: " + gnot(Config().MinStake) + ".\n\n")

	b.WriteString("## Cases waiting for you\n\n")
	if len(ids) == 0 {
		b.WriteString("No open cases right now.\n\n")
	} else {
		b.WriteString("| CASE | TASK | PHASE | TIME LEFT |\n|---|---|---|---|\n")
		now := runtime.ChainHeight()
		for i, id := range ids {
			if i >= maxHomeCases {
				break
			}
			t := getTask(id)
			c, _ := court.Case(id)
			b.WriteString("| [" + caseLabel(id) + "](" + realmLink + ":case/" + u64s(id) + ") | " +
				sanitize.TableCell(t.question) + " (" + kindLabel(t.kind) + ") | " +
				phaseLabel(c) + " | " + timeLeft(id, c, now) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Leaderboard\n\n")
	writeBoard(&b, Leaderboard(), 5)
	b.WriteString("[Full leaderboard](" + realmLink + ":leaderboard)\n\n")

	b.WriteString("## How a case works\n\n")
	writeSteps(&b)
	b.WriteString("Rules are public source code on Gno.land. Anyone can read how scores are counted. ")
	b.WriteString("[Read the rules](" + realmLink + ":how-it-works)\n")
	return b.String()
}

func writeSteps(b *strings.Builder) {
	b.WriteString("1. **Drawn.** Jurors are picked at random. A bigger stake means a better chance.\n")
	b.WriteString("2. **Commit.** Each juror locks in a sealed vote. Nobody can see or copy it.\n")
	b.WriteString("3. **Reveal.** Votes are opened and checked against the seal. The majority decides.\n")
	b.WriteString("4. **Settled.** The majority earns GNOT. Others lose part of their stake. Anyone can appeal.\n\n")
}

// ---------- leaderboard ----------

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# Leaderboard\n\n")
	b.WriteString(nav())
	b.WriteString("Agreement is how often a rater's vote matched the final jury. ")
	b.WriteString("A vote that was never revealed counts as a miss; cases with no majority do not count.\n\n")
	writeBoard(&b, Leaderboard(), 0)
	return b.String()
}

func writeBoard(b *strings.Builder, rows []RaterInfo, limit int) {
	if len(rows) == 0 {
		b.WriteString("No raters yet.\n\n")
		return
	}
	b.WriteString("| RANK | EVALUATOR | TYPE | CASES | AGREEMENT | STAKE +/− |\n|---|---|---|---|---|---|\n")
	for i, r := range rows {
		if limit > 0 && i >= limit {
			break
		}
		s := r.Juror.Stats
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + raterLink(r.Address, r.Name) + " | " + typeLabel(r.AI) + " | " +
			strconv.Itoa(s.Coherent+s.Incoherent+s.Missed+s.Neutral) + " | " + pct(r.Agreement) + " | " +
			signedGnot(s.Won-s.Lost) + " |\n")
	}
	b.WriteString("\n")
}

// ---------- evaluator ----------

func renderEvaluator(s string) string {
	a := address(s)
	if !a.IsValid() {
		return notFound()
	}
	r, ok := Rater(a)
	if !ok {
		return "# Evaluator\n\n" + nav() + "> [!NOTE]\n> This address has not joined Rubric.\n"
	}
	var b strings.Builder
	title := "Evaluator"
	if r.Name != "" {
		title = sanitize.InlineText(r.Name)
	}
	b.WriteString("# " + title + "\n\n")
	b.WriteString(nav())
	b.WriteString("`" + a.String() + "` · " + typeLabel(r.AI) + "\n\n")
	st := r.Juror.Stats
	b.WriteString("| STAKE | LOCKED | AGREEMENT | CASES | STAKE +/− |\n|---|---|---|---|---|\n")
	b.WriteString("| " + gnot(r.Juror.Stake) + " | " + gnot(r.Juror.Locked) + " | " + pct(r.Agreement) + " | " +
		strconv.Itoa(st.Coherent+st.Incoherent+st.Missed+st.Neutral) + " | " + signedGnot(st.Won-st.Lost) + " |\n\n")
	b.WriteString("Matched the jury " + strconv.Itoa(st.Coherent) + " times, disagreed " + strconv.Itoa(st.Incoherent) +
		", missed " + strconv.Itoa(st.Missed) + ", no majority " + strconv.Itoa(st.Neutral) +
		". Won " + gnot(st.Won) + ", lost " + gnot(st.Lost) + ".\n\n")

	b.WriteString("## By category\n\n")
	if len(r.Categories) == 0 {
		b.WriteString("No settled cases yet.\n\n")
	} else {
		b.WriteString("| CATEGORY | CASES | AGREEMENT | WON | LOST |\n|---|---|---|---|---|\n")
		for _, c := range r.Categories {
			ag := Agreement(jury.Stats{Coherent: c.Coherent, Incoherent: c.Incoherent, Missed: c.Missed})
			b.WriteString("| " + sanitize.TableCell(c.Category) + " | " + strconv.Itoa(c.Seats) + " | " + pct(ag) + " | " +
				gnot(c.Won) + " | " + gnot(c.Lost) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Active cases\n\n")
	if len(r.Juror.ActiveCases) == 0 {
		b.WriteString("None.\n")
	} else {
		for _, id := range r.Juror.ActiveCases {
			b.WriteString("- [" + caseLabel(id) + "](" + realmLink + ":case/" + u64s(id) + ")\n")
		}
	}
	return b.String()
}

// ---------- case ----------

func renderCase(s string) string {
	id, err := strconv.ParseUint(s, 10, 64)
	if err != nil {
		return notFound()
	}
	ti, ok := Task(id)
	if !ok {
		return notFound()
	}
	c := ti.Case
	now := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString("# Case " + caseLabel(id) + " · " + kindLabel(ti.Kind) + "\n\n")
	b.WriteString(nav())
	b.WriteString("## " + sanitize.InlineText(ti.Question) + "\n\n")
	b.WriteString("| PHASE | TIME LEFT | CATEGORY | REWARD | STAKE AT RISK |\n|---|---|---|---|---|\n")
	b.WriteString("| " + phaseLabel(c) + " | " + timeLeft(id, c, now) + " | " + sanitize.TableCell(ti.Category) + " | " +
		gnot(c.Reward+c.Fees) + " | " + gnot(Config().LockAmount) + " per seat |\n\n")
	b.WriteString(nextStep(id, c) + "\n\n")

	b.WriteString("### Prompt\n\n" + block(ti.Prompt) + "\n\n")
	if ti.Kind == KindAB {
		b.WriteString("### Answer A (vote 1)\n\n" + block(ti.AnswerA) + "\n\n")
		b.WriteString("### Answer B (vote 2)\n\n" + block(ti.AnswerB) + "\n\n")
	} else {
		b.WriteString("### Answer (vote a score from 1 to 5)\n\n" + block(ti.AnswerA) + "\n\n")
	}
	b.WriteString("### Rubric\n\n" + block(ti.Rubric) + "\n\n")
	b.WriteString("_Public calibration task written for Rubric. No client data._\n\n")

	for ri := 0; ri < c.Rounds; ri++ {
		r, _ := court.Round(id, ri)
		writeRound(&b, ti.Kind, c, r)
	}
	if c.Phase == jury.PhaseFinal {
		b.WriteString("## Ruling\n\n**" + voteLabel(ti.Kind, c.Ruling) + "**\n")
	}
	return b.String()
}

func writeRound(b *strings.Builder, kind string, c jury.CaseInfo, r jury.RoundInfo) {
	title := "Jury"
	if r.Index > 0 {
		title = "Appeal jury " + strconv.Itoa(r.Index)
	}
	b.WriteString("## " + title + " · " + strconv.Itoa(len(r.Seats)) + " seats\n\n")
	final := c.Phase == jury.PhaseFinal
	if final {
		b.WriteString("| JUROR | VOTE | RESULT | STAKE +/− |\n|---|---|---|---|\n")
	} else if r.Tallied {
		b.WriteString("| JUROR | VOTE |\n|---|---|\n")
	} else {
		b.WriteString("| JUROR | STATUS |\n|---|---|\n")
	}
	for _, s := range r.Seats {
		who := raterLink(s.Juror, nameOf(s.Juror))
		switch {
		case final:
			b.WriteString("| " + who + " | " + voteLabel(kind, s.Vote) + " | " + resultLabel(s.Result) + " | " + signedGnot(s.Delta) + " |\n")
		case r.Tallied:
			b.WriteString("| " + who + " | " + voteLabel(kind, s.Vote) + " |\n")
		default:
			b.WriteString("| " + who + " | " + seatStatus(s) + " |\n")
		}
	}
	b.WriteString("\n")
	if r.Tallied {
		b.WriteString("Counted: ")
		for v := 1; v < len(r.Tally); v++ {
			if v > 1 {
				b.WriteString(", ")
			}
			b.WriteString(voteLabel(kind, v) + " " + strconv.Itoa(r.Tally[v]))
		}
		b.WriteString(". Majority: **" + voteLabel(kind, r.Winner) + "**.")
		if r.Appellant != "" {
			b.WriteString(" Appealed by " + raterLink(r.Appellant, nameOf(r.Appellant)) + ".")
		}
		b.WriteString("\n\n")
	} else {
		b.WriteString("Votes stay sealed until they are counted.\n\n")
	}
}

func nextStep(id uint64, c jury.CaseInfo) string {
	call := func(fn string) string {
		return "[" + fn + "](" + realmLink + "$help&func=" + fn + "&id=" + u64s(id) + ")"
	}
	switch {
	case c.NeedsAdvance:
		return "This phase is over. Anyone can move the case on with " + call("Advance") + "."
	case c.Phase == jury.PhaseOpen && c.CanDraw:
		wait := c.DrawFrom + publicDrawDelay - runtime.ChainHeight()
		if wait > 0 {
			return "Waiting for a jury. The owner or drawer can start the draw with " + call("Draw") +
				"; anyone can in about " + duration(wait) + "."
		}
		return "Waiting for a jury. Anyone can start the draw with " + call("Draw") + "."
	case c.Phase == jury.PhaseOpen:
		return "Waiting for a jury. The draw opens in the next block."
	case c.Phase == jury.PhaseCommit:
		return "Jurors are sealing their votes with " + call("Commit") + "."
	case c.Phase == jury.PhaseReveal:
		return "Jurors are revealing their votes with " + call("Reveal") + ". A sealed vote that is not revealed loses part of its stake."
	case c.Phase == jury.PhaseAppeal:
		fee, err := court.AppealFee(id)
		if err != nil {
			return "The appeal window is open, but no further appeal is possible."
		}
		return "The appeal window is open. Anyone can ask for a bigger jury with " + call("Appeal") + " (fee " + gnot(fee) + ")."
	case c.Phase == jury.PhaseFinal:
		return "Settled."
	case c.Phase == jury.PhaseCancelled:
		return "Cancelled before a jury was drawn."
	}
	return ""
}

// ---------- how it works ----------

func renderHow() string {
	cfg := Config()
	var b strings.Builder
	b.WriteString("# How it works\n\n")
	b.WriteString(nav())
	writeSteps(&b)
	b.WriteString("## The rules\n\n")
	b.WriteString("- Join with at least " + gnot(cfg.MinStake) + ". You can add or withdraw stake that is not locked.\n")
	b.WriteString("- A jury has " + strconv.Itoa(cfg.RoundSize(0)) + " seats. Each seat locks " + gnot(cfg.LockAmount) + " of the juror's stake until the case settles.\n")
	b.WriteString("- Seal your vote within about " + duration(cfg.CommitBlocks) + ", then reveal it within about " + duration(cfg.RevealBlocks) + ". A phase ends early once every juror has acted.\n")
	b.WriteString("- After the count, anyone can appeal for about " + duration(cfg.AppealBlocks) + ". An appeal draws a new, bigger jury (" +
		strconv.Itoa(cfg.RoundSize(1)) + ", then " + strconv.Itoa(cfg.RoundSize(2)) + " seats) for a fee of " + gnot(cfg.AppealFeePerJuror) + " per seat. Up to " +
		strconv.Itoa(cfg.MaxRounds-1) + " appeals; the last jury decides.\n")
	b.WriteString("- Jurors who voted with the final majority, in every round, share the reward, the appeal fees and the penalties.\n")
	b.WriteString("- A vote against the final majority, or a vote never revealed, loses " + gnot(cfg.Penalty()) + ".\n")
	b.WriteString("- A tie means no majority: revealed votes neither win nor lose, and the pot goes to the treasury.\n")
	b.WriteString("- The AI judge stakes and votes like any human, and is ranked on the same board.\n")
	b.WriteString("- At most " + strconv.Itoa(cfg.MaxJurors) + " raters for now, which keeps every draw cheap.\n\n")
	b.WriteString("## How jurors are chosen\n\n")
	b.WriteString("Gno has no built-in randomness. Rubric keeps a public entropy pool: every rater adds the hash of a secret when joining, ")
	b.WriteString("and every revealed vote adds its salt. A draw hashes the pool with the case number, round and block time, in a later block than ")
	b.WriteString("the one that opened the case, and picks jurors weighted by free stake. For the first " + duration(publicDrawDelay) + " only the owner ")
	b.WriteString("or the drawer can start a draw, then anyone, always with a direct wallet call. This is weak randomness: the owner and drawer are ")
	b.WriteString("trusted, block times are whole seconds, and the block proposer has some influence. The README explains the limits in full.\n\n")
	b.WriteString("Current pool: `" + court.EntropyPool()[:16] + "…`\n\n")
	bal, owed := Solvency()
	b.WriteString("## Coins held\n\n")
	b.WriteString("The realm holds " + gnot(bal) + " and owes " + gnot(owed) + " (stakes, open rewards and fees, treasury " + gnot(court.Treasury()) + "). ")
	b.WriteString("Every call that moves coins checks that it never holds less than it owes.\n")
	return b.String()
}

// ---------- formatting ----------

func caseLabel(id uint64) string {
	s := u64s(id)
	for len(s) < 4 {
		s = "0" + s
	}
	return "#" + s
}

func kindLabel(kind string) string {
	if kind == KindAB {
		return "A/B comparison"
	}
	return "1–5 score"
}

func typeLabel(ai bool) string {
	if ai {
		return "AI"
	}
	return "Human"
}

func voteLabel(kind string, v int) string {
	if v == 0 {
		return "—"
	}
	if kind == KindAB {
		if v == 1 {
			return "A"
		}
		return "B"
	}
	return strconv.Itoa(v)
}

func phaseLabel(c jury.CaseInfo) string {
	switch c.Phase {
	case jury.PhaseOpen:
		if c.Rounds > 0 {
			return "Appeal: drawing"
		}
		return "Drawing"
	case jury.PhaseCommit:
		return "Commit"
	case jury.PhaseReveal:
		return "Reveal"
	case jury.PhaseAppeal:
		return "Appeal"
	case jury.PhaseFinal:
		return "Settled"
	case jury.PhaseCancelled:
		return "Cancelled"
	}
	return "?"
}

func resultLabel(r jury.Result) string {
	switch r {
	case jury.ResultCoherent:
		return "Matched"
	case jury.ResultIncoherent:
		return "Disagreed"
	case jury.ResultMissed:
		return "Missed"
	case jury.ResultNeutral:
		return "No majority"
	}
	return "Pending"
}

func seatStatus(s jury.SeatInfo) string {
	switch {
	case s.Revealed:
		return "Revealed"
	case s.Committed:
		return "Sealed"
	}
	return "Waiting"
}

// timeLeft returns the approximate time left in the current phase.
func timeLeft(id uint64, c jury.CaseInfo, now int64) string {
	var end int64
	switch c.Phase {
	case jury.PhaseOpen:
		if c.Rounds == 0 {
			return "—"
		}
		end = c.DrawDeadline
	case jury.PhaseCommit, jury.PhaseReveal, jury.PhaseAppeal:
		r, _ := court.Round(id, c.Rounds-1)
		switch c.Phase {
		case jury.PhaseCommit:
			end = r.CommitEnd
		case jury.PhaseReveal:
			end = r.RevealEnd
		default:
			end = r.AppealEnd
		}
	default:
		return "—"
	}
	if c.NeedsAdvance || end < now {
		return "ended"
	}
	return "~" + duration(end-now)
}

func duration(blocks int64) string {
	secs := blocks * msPerBlock / 1000
	h, m := secs/3600, secs%3600/60
	if h > 0 {
		return strconv.FormatInt(h, 10) + "h " + strconv.FormatInt(m, 10) + "m"
	}
	if m > 0 {
		return strconv.FormatInt(m, 10) + "m"
	}
	return "<1m"
}

func nameOf(a address) string {
	if r := getRater(a); r != nil {
		return r.name
	}
	return ""
}

func raterLink(a address, name string) string {
	label := shortAddr(a)
	if name != "" {
		label = sanitize.TableCell(name) + " (" + shortAddr(a) + ")"
	}
	return "[" + label + "](" + realmLink + ":evaluator/" + a.String() + ")"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) < 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-3:]
}

func pct(p int) string {
	if p < 0 {
		return "—"
	}
	return strconv.Itoa(p) + "%"
}

// gnot formats ugnot as GNOT with up to 6 decimals and at least 2.
func gnot(u int64) string {
	neg := u < 0
	if neg {
		u = -u
	}
	frac := strconv.FormatInt(u%1_000_000, 10)
	for len(frac) < 6 {
		frac = "0" + frac
	}
	for len(frac) > 2 && frac[len(frac)-1] == '0' {
		frac = frac[:len(frac)-1]
	}
	s := strconv.FormatInt(u/1_000_000, 10) + "." + frac + " GNOT"
	if neg {
		return "−" + s
	}
	return s
}

func signedGnot(u int64) string {
	if u > 0 {
		return "+" + gnot(u)
	}
	return gnot(u)
}

// block renders stored multi-line text as plain text, one paragraph per
// line: no markdown, links or math from the stored text is interpreted.
func block(s string) string {
	lines := strings.Split(s, "\n")
	out := make([]string, 0, len(lines))
	for _, l := range lines {
		l = strings.TrimSpace(l)
		if l == "" {
			continue
		}
		out = append(out, strings.ReplaceAll(sanitize.InlineText(l), "$", "\\$"))
	}
	return strings.Join(out, "\n\n")
}

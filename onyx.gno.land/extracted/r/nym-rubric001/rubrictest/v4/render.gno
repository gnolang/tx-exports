package rubrictest

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	jury "gno.land/p/nym-rubric001/jurytest/v3"
)

// msPerBlock is Onyx's measured average block time (~3.7 s), used only to
// show approximate time left.
const msPerBlock = 3700

const realmLink = "/r/nym-rubric001/rubrictest/v4"

// maxHomeCases bounds the open-case table on the overview page, homeBoard
// and boardPage the leaderboard rows.
const (
	maxHomeCases = 20
	homeBoard    = 5
	boardPage    = 25
)

// Render serves the realm's pages: "" (overview), "leaderboard" and
// "leaderboard/<page>", "evaluator/<address>", "evaluator/<address>/card",
// "case/<id>" and "how-it-works".
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "leaderboard":
		return renderLeaderboard(1)
	case strings.HasPrefix(path, "leaderboard/"):
		n, err := strconv.Atoi(strings.TrimPrefix(path, "leaderboard/"))
		if err != nil || n < 1 || n > 1_000_000 {
			return notFound()
		}
		return renderLeaderboard(n)
	case path == "how-it-works":
		return renderHow()
	case strings.HasPrefix(path, "evaluator/") && strings.HasSuffix(path, "/card"):
		return renderCard(strings.TrimSuffix(strings.TrimPrefix(path, "evaluator/"), "/card"))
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
	writeBoard(&b, Leaderboard(0, homeBoard), 0)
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

func renderLeaderboard(page int) string {
	pages := (LeaderboardSize() + boardPage - 1) / boardPage
	if page > 1 && page > pages {
		return notFound()
	}
	var b strings.Builder
	b.WriteString("# Leaderboard\n\n")
	b.WriteString(nav())
	b.WriteString("Agreement is how often a rater's vote matched the final jury. ")
	b.WriteString("A vote that was never revealed counts as a miss; abstentions and cases with no majority do not count.\n\n")
	first := (page - 1) * boardPage
	writeBoard(&b, Leaderboard(first, boardPage), first)
	if pages > 1 {
		b.WriteString("Page " + strconv.Itoa(page) + " of " + strconv.Itoa(pages))
		if page > 1 {
			b.WriteString(" · [Previous](" + realmLink + ":leaderboard/" + strconv.Itoa(page-1) + ")")
		}
		if page < pages {
			b.WriteString(" · [Next](" + realmLink + ":leaderboard/" + strconv.Itoa(page+1) + ")")
		}
		b.WriteString("\n")
	}
	return b.String()
}

// writeBoard writes rows, ranked from first+1.
func writeBoard(b *strings.Builder, rows []RaterInfo, first int) {
	if len(rows) == 0 {
		b.WriteString("No raters yet.\n\n")
		return
	}
	b.WriteString("| RANK | EVALUATOR | TYPE | CASES | AGREEMENT | STAKE +/− |\n|---|---|---|---|---|---|\n")
	for i, r := range rows {
		s := r.Juror.Stats
		b.WriteString("| " + strconv.Itoa(first+i+1) + " | " + raterLink(r.Address, r.Name) + " | " + typeLabel(r.AI, r.Model) + " | " +
			strconv.Itoa(settledSeats(s)) + " | " + pct(r.Agreement) + " | " +
			signedGnot(s.Won-s.Lost) + " |\n")
	}
	b.WriteString("\n")
}

// settledSeats counts the seats of finished cases.
func settledSeats(s jury.Stats) int {
	return s.Coherent + s.Incoherent + s.Missed + s.Neutral + s.Abstained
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
	b.WriteString("`" + a.String() + "` · " + typeLabel(r.AI, r.Model) + " · [Shareable card](" + realmLink + ":evaluator/" + a.String() + "/card)\n\n")
	st := r.Juror.Stats
	b.WriteString("| STAKE | LOCKED | AGREEMENT | CASES | STAKE +/− |\n|---|---|---|---|---|\n")
	b.WriteString("| " + gnot(r.Juror.Stake) + " | " + gnot(r.Juror.Locked) + " | " + pct(r.Agreement) + " | " +
		strconv.Itoa(settledSeats(st)) + " | " + signedGnot(st.Won-st.Lost) + " |\n\n")
	b.WriteString("Matched the jury " + strconv.Itoa(st.Coherent) + " times, disagreed " + strconv.Itoa(st.Incoherent) +
		", missed " + strconv.Itoa(st.Missed) + ", no majority " + strconv.Itoa(st.Neutral) +
		", abstained " + strconv.Itoa(st.Abstained) + ". Won " + gnot(st.Won) + ", lost " + gnot(st.Lost) + ".\n\n")

	now := runtime.ChainHeight()
	if r.Juror.Pending > 0 {
		b.WriteString(gnot(r.Juror.Pending) + " added recently counts in draws in about " + duration(r.Juror.PendingAt-now) + ".\n\n")
	}
	if r.Juror.Withdrawing > 0 {
		when := "can be taken now"
		if now < r.Juror.WithdrawAt {
			when = "can be taken in about " + duration(r.Juror.WithdrawAt-now)
		}
		b.WriteString("Withdrawal of " + gnot(r.Juror.Withdrawing) + " requested: it " + when + ".\n\n")
	}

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
	if ti.Kind == KindRank {
		b.WriteString("### Answers to put in order, best first\n\n")
		b.WriteString("**A** " + block(ti.AnswerA) + "\n\n**B** " + block(ti.AnswerB) + "\n\n**C** " + block(ti.AnswerC) + "\n\n")
		if ti.AnswerD != "" {
			b.WriteString("**D** " + block(ti.AnswerD) + "\n\n")
		}
		b.WriteString("_Vote with the number of your ordering: see jury.PermutationOf._\n\n")
	} else if ti.Kind == KindAB {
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
		ruling := "No majority"
		if c.Ruling != 0 {
			ruling = voteLabel(ti.Kind, c.Ruling)
		}
		b.WriteString("## Ruling\n\n**" + ruling + "**\n")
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
		if r.Abstained > 0 {
			b.WriteString(", abstained " + strconv.Itoa(r.Abstained))
		}
		majority := "none"
		if r.Winner != 0 {
			majority = voteLabel(kind, r.Winner)
		}
		b.WriteString(". Majority: **" + majority + "**.")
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
		return "Waiting for a jury. A drawer starts the draw with a secret fixed in advance; nobody else can."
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
	b.WriteString("- Join with at least " + gnot(cfg.MinStake) + ". New stake counts in draws after about " + duration(cfg.ActivationBlocks) +
		". To withdraw, ask first and take the coins about " + duration(cfg.ActivationBlocks) + " later; stake locked in a case stays until it settles.\n")
	b.WriteString("- A jury has " + strconv.Itoa(cfg.RoundSize(0)) + " seats. Each seat locks " + gnot(cfg.LockAmount) + " of the juror's stake until the case settles.\n")
	b.WriteString("- Seal your vote within about " + duration(cfg.CommitBlocks) + ", then reveal it within about " + duration(cfg.RevealBlocks) + ". A phase ends early once every juror has acted.\n")
	b.WriteString("- After the count, anyone can appeal for about " + duration(cfg.AppealBlocks) + ". An appeal draws a new, bigger jury (" +
		strconv.Itoa(cfg.RoundSize(1)) + ", then " + strconv.Itoa(cfg.RoundSize(2)) + " seats) for a fee of " + gnot(cfg.AppealFeePerJuror) + " per seat. Up to " +
		strconv.Itoa(cfg.MaxRounds-1) + " appeals; the last jury decides.\n")
	b.WriteString("- Jurors who voted with the final majority, in every round, share the reward, the appeal fees and the penalties.\n")
	b.WriteString("- A vote against the final majority, or a vote never revealed, loses " + gnot(cfg.Penalty()) + ".\n")
	b.WriteString("- A tie means no majority: revealed votes neither win nor lose, and the pot goes to the treasury.\n")
	b.WriteString("- AI judges stake and vote like any human, and are ranked on the same board. An AI judge may also abstain, " +
		"for example when its verdict changes with the order of the answers: that seat is not counted, rewarded or penalized.\n")
	b.WriteString("- At most " + strconv.Itoa(cfg.MaxJurors) + " raters for now, which keeps every draw cheap.\n\n")
	b.WriteString("## How jurors are chosen\n\n")
	b.WriteString("Gno has no built-in randomness. A draw hashes a public entropy pool (every rater adds the hash of a secret when joining, ")
	b.WriteString("and every revealed vote adds its salt) with the case number, round and block time, in a later block than the one that opened ")
	b.WriteString("the case, and picks jurors weighted by free stake. Joins, added stake, withdrawals and new entropy only count after about " +
		duration(cfg.ActivationBlocks) + ". ")
	b.WriteString("Only a drawer registered by the owner can start a draw, and it must add the next secret of a hash chain fixed in advance, ")
	b.WriteString("so nobody else can predict the jury. There is no public draw: a requester whose case is not drawn within about 3 days of approval ")
	b.WriteString("can take back the reward and deposit. The requester and approver of a task are never on its jury. Every draw is a direct wallet call. ")
	b.WriteString("This is not perfect randomness: the drawer is trusted, block times are whole seconds, and the block proposer has some influence. ")
	b.WriteString("The README explains the limits in full.\n\n")
	b.WriteString("Current pool: `" + court.EntropyPool()[:16] + "…`\n\n")
	for _, d := range Drawers() {
		b.WriteString("Drawer `" + d.Address.String() + "` anchor: `" + sanitize.InlineText(d.Anchor) + "`\n\n")
	}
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

func typeLabel(ai bool, model string) string {
	if !ai {
		return "Human"
	}
	if model != "" {
		return "AI · " + sanitize.TableCell(model)
	}
	return "AI"
}

func voteLabel(kind string, v int) string {
	if v == 0 {
		return "—"
	}
	if v == jury.VoteAbstain {
		return "Abstained"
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
	case jury.ResultAbstained:
		return "Abstained"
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

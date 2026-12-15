// Package pickledger is PercentSide's public pick ledger on Gno.land.
//
// PercentSide (percentside.com) publishes daily short-term crypto picks
// (virtual, not orders) and scores each one 24 hours later. Its rule has
// always been "published picks and scores are never edited, deleted or
// backdated". This realm turns that promise into something anyone can check:
//
//   - Commit records a pick with the chain's block time and height.
//     There is no edit and no delete function. A pick id can be committed once.
//   - Settle records the outcome of a committed pick exactly once.
//   - Only the publisher (the address that deployed the realm) can write.
//     Everyone can read, through Render on gnoweb or the query functions.
//   - Each pick shows whether it reached the chain BEFORE its scoring window
//     closed (createdAt + holdHours). A pick committed before that moment
//     could not have been chosen with hindsight of its result.
//
// Guards panic: returning an error does not revert state in Gno.
package pickledger

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	maxText       = 64
	maxPercentX100 = int64(100000) // 1000.00%
)

// Pick is one published pick. Percentages are stored ×100 (2.5% = 250).
type Pick struct {
	ID            int64
	PickDate      string // YYYY-MM-DD (KST trading day, as published)
	Market        string // e.g. KRW-BTC
	Name          string
	Direction     string // long | short
	TargetX100    int64
	StopX100      int64
	ProbWinX100   int64 // historical hit rate shown with the pick
	HoldHours     int64
	CreatedAt     int64 // unix seconds, as stated by the publisher
	CommittedAt   int64 // unix seconds, block time
	CommitHeight  int64
	Settled       bool
	Outcome       string // win | loss | timeout | void
	ReturnX100    int64
	ScoredAt      int64 // unix seconds, as stated by the publisher
	SettledAt     int64 // unix seconds, block time
	SettleHeight  int64
}

var (
	publisher = unsafe.OriginCaller() // the deployer
	picks     []*Pick
	index     = map[int64]int{}
)

// ---------- writes (publisher only) ----------

// Commit records a new pick. It can never be changed afterwards.
func Commit(cur realm, id int64, pickDate, market, name, direction string,
	targetX100, stopX100, probWinX100, holdHours, createdAt int64) {
	commit(cur.Previous().Address(), id, pickDate, market, name, direction,
		targetX100, stopX100, probWinX100, holdHours, createdAt, time.Now().Unix(), runtime.ChainHeight())
}

// Settle records the result of a committed pick, once.
func Settle(cur realm, id int64, outcome string, returnX100, scoredAt int64) {
	settle(cur.Previous().Address(), id, outcome, returnX100, scoredAt, time.Now().Unix(), runtime.ChainHeight())
}

func mustPublisher(caller address) {
	if caller != publisher {
		panic("ledger: only the publisher can write")
	}
}

func checkText(field, s string) {
	if len(s) == 0 || len(s) > maxText {
		panic("ledger: " + field + " must be 1-64 bytes")
	}
	if strings.ContainsAny(s, "\n\r|") {
		panic("ledger: " + field + " has a forbidden character")
	}
}

func checkPct(field string, v int64, allowNeg bool) {
	if v > maxPercentX100 || v < -maxPercentX100 || (!allowNeg && v < 0) {
		panic("ledger: " + field + " out of range")
	}
}

func commit(caller address, id int64, pickDate, market, name, direction string,
	targetX100, stopX100, probWinX100, holdHours, createdAt, now, height int64) {
	mustPublisher(caller)
	if id <= 0 {
		panic("ledger: id must be positive")
	}
	if _, ok := index[id]; ok {
		panic("ledger: pick already committed, records are append-only")
	}
	if len(pickDate) != 10 || pickDate[4] != '-' || pickDate[7] != '-' {
		panic("ledger: pickDate must be YYYY-MM-DD")
	}
	checkText("market", market)
	checkText("name", name)
	if direction != "long" && direction != "short" {
		panic("ledger: direction must be long or short")
	}
	checkPct("target", targetX100, false)
	checkPct("stop", stopX100, false)
	if probWinX100 < 0 || probWinX100 > 10000 {
		panic("ledger: probWin must be 0-100%")
	}
	if holdHours <= 0 || holdHours > 24*30 {
		panic("ledger: holdHours must be 1-720")
	}
	if createdAt <= 0 || createdAt > now+600 {
		panic("ledger: createdAt cannot be in the future")
	}
	picks = append(picks, &Pick{
		ID: id, PickDate: pickDate, Market: market, Name: name, Direction: direction,
		TargetX100: targetX100, StopX100: stopX100, ProbWinX100: probWinX100, HoldHours: holdHours,
		CreatedAt: createdAt, CommittedAt: now, CommitHeight: height,
	})
	index[id] = len(picks) - 1
}

func settle(caller address, id int64, outcome string, returnX100, scoredAt, now, height int64) {
	mustPublisher(caller)
	p := mustPick(id)
	if p.Settled {
		panic("ledger: pick already settled, results cannot change")
	}
	switch outcome {
	case "win", "loss", "timeout", "void":
	default:
		panic("ledger: outcome must be win, loss, timeout or void")
	}
	checkPct("return", returnX100, true)
	if scoredAt < p.CreatedAt || scoredAt > now+600 {
		panic("ledger: scoredAt out of range")
	}
	p.Settled = true
	p.Outcome = outcome
	p.ReturnX100 = returnX100
	p.ScoredAt = scoredAt
	p.SettledAt = now
	p.SettleHeight = height
}

func mustPick(id int64) *Pick {
	i, ok := index[id]
	if !ok {
		panic("ledger: unknown pick " + strconv.FormatInt(id, 10))
	}
	return picks[i]
}

// ---------- reads (anyone) ----------

// Publisher returns the only address allowed to write.
func Publisher() string { return string(publisher) }

// Count returns how many picks are on the ledger.
func Count() int { return len(picks) }

// BeforeResult reports whether the pick reached the chain before its scoring window closed:
// the chain saw it while its result was still unknown.
func (p *Pick) BeforeResult() bool {
	return p.CommittedAt < p.CreatedAt+p.HoldHours*3600
}

// State returns "id:o" (open) or "id:s" (settled) for every pick, comma
// separated. The sync bot reads this to know what to write next.
func State() string {
	var b strings.Builder
	for i, p := range picks {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.FormatInt(p.ID, 10))
		if p.Settled {
			b.WriteString(":s")
		} else {
			b.WriteString(":o")
		}
	}
	return b.String()
}

// Get returns one pick as a pipe-separated line, or "" if unknown.
// id|date|market|direction|target|stop|probWin|holdHours|createdAt|committedAt|commitHeight|outcome|return|scoredAt|settledAt|settleHeight
func Get(id int64) string {
	i, ok := index[id]
	if !ok {
		return ""
	}
	p := picks[i]
	f := []string{
		strconv.FormatInt(p.ID, 10), p.PickDate, p.Market, p.Direction,
		pct(p.TargetX100), pct(p.StopX100), pct(p.ProbWinX100), strconv.FormatInt(p.HoldHours, 10),
		strconv.FormatInt(p.CreatedAt, 10), strconv.FormatInt(p.CommittedAt, 10), strconv.FormatInt(p.CommitHeight, 10),
		p.Outcome, pct(p.ReturnX100), strconv.FormatInt(p.ScoredAt, 10), strconv.FormatInt(p.SettledAt, 10), strconv.FormatInt(p.SettleHeight, 10),
	}
	return strings.Join(f, "|")
}

// Stats is the scoreboard over settled picks (void excluded).
type Stats struct {
	Total, Open, Settled, Win, Loss, Timeout, Void, BeforeResult int
	SumReturnX100 int64
}

func stats() Stats {
	var s Stats
	s.Total = len(picks)
	for _, p := range picks {
		if p.BeforeResult() {
			s.BeforeResult++
		}
		if !p.Settled {
			s.Open++
			continue
		}
		switch p.Outcome {
		case "win":
			s.Win++
		case "loss":
			s.Loss++
		case "timeout":
			s.Timeout++
		case "void":
			s.Void++
			continue
		}
		s.Settled++
		s.SumReturnX100 += p.ReturnX100
	}
	return s
}

// ---------- formatting ----------

// pct formats a ×100 integer as a percent string: 250 -> "2.50", -5 -> "-0.05".
func pct(v int64) string {
	neg := v < 0
	if neg {
		v = -v
	}
	frac := v % 100
	s := strconv.FormatInt(v/100, 10) + "."
	if frac < 10 {
		s += "0"
	}
	s += strconv.FormatInt(frac, 10)
	if neg {
		s = "-" + s
	}
	return s
}

func utc(sec int64) string {
	if sec == 0 {
		return "-"
	}
	return time.Unix(sec, 0).UTC().Format("2006-01-02 15:04") + " UTC"
}

func outcomeLabel(p *Pick) string {
	if !p.Settled {
		return "open"
	}
	return p.Outcome
}

// Render shows the ledger on gnoweb. "" = scoreboard + latest picks, "pick/<id>" = one pick.
func Render(path string) string {
	if strings.HasPrefix(path, "pick/") {
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "pick/"), 10, 64)
		if err != nil {
			return "# Not found\n"
		}
		i, ok := index[id]
		if !ok {
			return "# Not found\n"
		}
		return renderPick(picks[i])
	}
	return renderHome()
}

func renderHome() string {
	s := stats()
	var b strings.Builder
	b.WriteString("# PercentSide Pick Ledger\n\n")
	b.WriteString("Every daily pick from [percentside.com](https://percentside.com), written to Gno.land and scored 24 hours later. ")
	b.WriteString("Picks are virtual (not orders, not advice). This realm has **no edit and no delete**: once a pick or a result is here, it stays as it is.\n\n")
	b.WriteString("Publisher: `" + string(publisher) + "`\n\n")
	b.WriteString("## Scoreboard\n\n")
	b.WriteString("| Picks | Open | Scored | Win | Loss | Timeout | Hit rate | Sum of returns |\n|---|---|---|---|---|---|---|---|\n")
	hit := "-"
	if s.Settled > 0 {
		hit = pct(int64(s.Win)*10000/int64(s.Settled)) + "%"
	}
	b.WriteString("| " + itoa(s.Total) + " | " + itoa(s.Open) + " | " + itoa(s.Settled) + " | " + itoa(s.Win) + " | " + itoa(s.Loss) + " | " + itoa(s.Timeout) + " | " + hit + " | " + pct(s.SumReturnX100) + "% |\n\n")
	b.WriteString("**Committed before its result was known: " + itoa(s.BeforeResult) + " of " + itoa(s.Total) + "** ")
	b.WriteString("(the chain saw the pick before its 24-hour scoring window closed). Earlier picks were back-filled when the ledger launched and are marked *after*.\n\n")
	b.WriteString("## Latest picks\n\n")
	b.WriteString("| # | Day | Coin | Side | Target / Stop | Result | On chain |\n|---|---|---|---|---|---|---|\n")
	n := 0
	for i := len(picks) - 1; i >= 0 && n < 40; i-- {
		p := picks[i]
		res := outcomeLabel(p)
		if p.Settled && p.Outcome != "void" {
			res += " " + pct(p.ReturnX100) + "%"
		}
		when := "after"
		if p.BeforeResult() {
			when = "before result"
		}
		b.WriteString("| " + pickLink(p.ID) + " | " + p.PickDate + " | " + p.Name + " (" + p.Market + ") | " + p.Direction +
			" | +" + pct(p.TargetX100) + "% / -" + pct(p.StopX100) + "% | " + res + " | " + when + " |\n")
		n++
	}
	if len(picks) == 0 {
		b.WriteString("| - | - | - | - | - | - | - |\n")
	}
	b.WriteString("\n## How to verify\n\n")
	b.WriteString("1. Open a pick: it shows the publisher's creation time and the block time it reached the chain.\n")
	b.WriteString("2. If *on chain* is earlier than the end of the scoring window, the pick was public before its outcome existed.\n")
	b.WriteString("3. Compare the stated entry window with any public price history (Upbit KRW market).\n\n")
	b.WriteString("Read functions: `State()`, `Get(id)`, `Count()`, `Publisher()`.\n")
	return b.String()
}

func renderPick(p *Pick) string {
	var b strings.Builder
	b.WriteString("# Pick " + strconv.FormatInt(p.ID, 10) + " — " + p.Name + " (" + p.Market + ")\n\n")
	b.WriteString("| Field | Value |\n|---|---|\n")
	b.WriteString("| Day | " + p.PickDate + " |\n")
	b.WriteString("| Side | " + p.Direction + " |\n")
	b.WriteString("| Target / Stop | +" + pct(p.TargetX100) + "% / -" + pct(p.StopX100) + "% |\n")
	b.WriteString("| Historical hit rate shown | " + pct(p.ProbWinX100) + "% |\n")
	b.WriteString("| Scoring window | " + strconv.FormatInt(p.HoldHours, 10) + " hours from creation |\n")
	b.WriteString("| Created (publisher) | " + utc(p.CreatedAt) + " |\n")
	b.WriteString("| Reached chain | " + utc(p.CommittedAt) + " (block " + strconv.FormatInt(p.CommitHeight, 10) + ") |\n")
	b.WriteString("| Window closes | " + utc(p.CreatedAt+p.HoldHours*3600) + " |\n")
	if p.BeforeResult() {
		b.WriteString("| Proof | committed **before** the result was known |\n")
	} else {
		b.WriteString("| Proof | committed after the window closed (back-filled, not a proof) |\n")
	}
	if p.Settled {
		b.WriteString("| Result | " + p.Outcome + " " + pct(p.ReturnX100) + "% |\n")
		b.WriteString("| Scored (publisher) | " + utc(p.ScoredAt) + " |\n")
		b.WriteString("| Result reached chain | " + utc(p.SettledAt) + " (block " + strconv.FormatInt(p.SettleHeight, 10) + ") |\n")
	} else {
		b.WriteString("| Result | open |\n")
	}
	b.WriteString("\n[Back to the ledger](" + self() + ")\n")
	return b.String()
}

func itoa(n int) string { return strconv.Itoa(n) }

// self returns this realm's gnoweb path, e.g. /r/g1.../pickledger.
// gnoweb rejects bare ":pick/1" links, so links are written as full paths.
func self() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

func pickLink(id int64) string {
	s := strconv.FormatInt(id, 10)
	return "[" + s + "](" + self() + ":pick/" + s + ")"
}

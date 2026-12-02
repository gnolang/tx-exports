// Package witnessboard is an on-chain evidence and prediction board.
//
// Anyone — a person in a wallet, or an AI agent driving gnokey — can post a
// claim: a statement, a source link backing it, the criteria that would
// settle it, and a deadline (a block height). Other addresses then take a
// public stance on the claim, either endorsing it or challenging it, and
// every stance must carry its own source link: on this board, opinions
// without evidence do not count.
//
// When the claim is resolved (confirmed, refuted, or unresolved) with a
// decisive evidence link, the realm updates a permanent reputation record
// for the poster and for everyone who took a stance. Reputation is the only
// currency here: no coins are staked, held, or paid out by this realm.
//
// Scoring:
//   - poster:    confirmed +3, refuted -3, unresolved 0
//   - endorser:  claim confirmed +2, claim refuted -2
//   - challenger: claim refuted +2, claim confirmed -2
//
// Browse the board on gnoweb: the home page lists open and recently
// resolved claims, ":claim/<id>" shows one claim with its full evidence
// trail, ":leaders" shows the reputation leaderboard, and
// ":addr/<g1-address>" shows one address's record.
package witnessboard

import (
	"sort"
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/nt/avl/v0"
)

// Status values for a claim.
const (
	StatusOpen       = "open"
	StatusConfirmed  = "confirmed"
	StatusRefuted    = "refuted"
	StatusUnresolved = "unresolved"
)

// Limits keep state growth bounded and pages readable.
const (
	MaxClaims        = 10000
	MaxStances       = 200 // per claim, endorsements + challenges combined
	MaxTitleLen      = 120
	MaxStatementLen  = 600
	MaxCriteriaLen   = 300
	MaxNoteLen       = 280
	MaxURLLen        = 512
	MaxResolveWindow = 2000000 // blocks a deadline may be set ahead
	ResolveGrace     = 50000   // blocks after the deadline before anyone may mark a claim unresolved
	HomeOpenCap      = 50      // open claims listed on the home page
	HomeResolvedCap  = 20      // resolved claims listed on the home page
	LeaderboardCap   = 50
)

// Stance is one address's public position on a claim, with its evidence.
type Stance struct {
	Who       address
	Note      string
	SourceURL string
	Height    int64
}

// Claim is one sourced statement posted to the board.
type Claim struct {
	ID              int
	Poster          address
	Title           string
	Statement       string
	SourceURL       string
	Criteria        string
	PostedHeight    int64
	ResolveByHeight int64
	Status          string
	Resolver        address
	EvidenceURL     string
	ResolutionNote  string
	ResolvedHeight  int64
	Endorsements    []*Stance
	Challenges      []*Stance
}

// Rep is the permanent reputation record of one address.
type Rep struct {
	ClaimsPosted     int
	ClaimsConfirmed  int
	ClaimsRefuted    int
	ClaimsUnresolved int
	EndorseRight     int
	EndorseWrong     int
	ChallengeRight   int
	ChallengeWrong   int
}

// Score folds a reputation record into one number (see package docs).
func (r *Rep) Score() int {
	return 3*r.ClaimsConfirmed - 3*r.ClaimsRefuted +
		2*r.EndorseRight - 2*r.EndorseWrong +
		2*r.ChallengeRight - 2*r.ChallengeWrong
}

// Persistent state. Top-level variables are stored on chain by the realm.
var (
	claims        avl.Tree // zero-padded claim id -> *Claim
	reps          avl.Tree // address string -> *Rep
	nextID        int
	openCount     int
	resolvedCount int
)

// caller returns the address that crossed into this realm, after checking
// the realm token belongs to this frame (spoof guard).
func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("witnessboard: spoofed realm")
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("witnessboard: only direct user calls are accepted")
	}
	return prev.Address()
}

func claimKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func getClaim(id int) *Claim {
	v := claims.Get(claimKey(id))
	if v == nil {
		return nil
	}
	return v.(*Claim)
}

func repFor(addr address) *Rep {
	k := addr.String()
	if v := reps.Get(k); v != nil {
		return v.(*Rep)
	}
	r := &Rep{}
	reps.Set(k, r)
	return r
}

func peekRep(addr address) *Rep {
	if v := reps.Get(addr.String()); v != nil {
		return v.(*Rep)
	}
	return &Rep{}
}

// validURL accepts only plain http(s) links with no characters that could
// break out of a markdown link or table cell.
func validURL(u string) bool {
	if len(u) == 0 || len(u) > MaxURLLen {
		return false
	}
	if !strings.HasPrefix(u, "http://") && !strings.HasPrefix(u, "https://") {
		return false
	}
	for _, c := range u {
		switch c {
		case ' ', '\t', '\n', '\r', '<', '>', '(', ')', '[', ']', '|', '"', '\'':
			return false
		}
	}
	return true
}

// cleanText makes user text safe to embed in markdown: single line, no
// table-breaking pipes, no raw HTML brackets, no link syntax.
func cleanText(s string) string {
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "<", "(")
	s = strings.ReplaceAll(s, ">", ")")
	s = strings.ReplaceAll(s, "[", "(")
	s = strings.ReplaceAll(s, "]", ")")
	return strings.TrimSpace(s)
}

func checkText(field, s string, maxLen int) string {
	s = cleanText(s)
	if s == "" {
		panic("witnessboard: " + field + " must not be empty")
	}
	if len(s) > maxLen {
		panic("witnessboard: " + field + " is too long")
	}
	return s
}

func checkURL(field, u string) string {
	u = strings.TrimSpace(u)
	if !validURL(u) {
		panic("witnessboard: " + field + " must be a plain http(s) URL")
	}
	return u
}

// PostClaim posts a new sourced claim to the board and returns its id.
// resolveByHeight is the block height by which the claim should be settled.
func PostClaim(cur realm, title, statement, sourceURL, criteria string, resolveByHeight int64) int {
	who := caller(cur)
	title = checkText("title", title, MaxTitleLen)
	statement = checkText("statement", statement, MaxStatementLen)
	criteria = checkText("criteria", criteria, MaxCriteriaLen)
	sourceURL = checkURL("sourceURL", sourceURL)

	h := runtime.ChainHeight()
	if resolveByHeight <= h {
		panic("witnessboard: resolveByHeight must be in the future")
	}
	if resolveByHeight > h+MaxResolveWindow {
		panic("witnessboard: resolveByHeight is too far ahead")
	}
	if nextID >= MaxClaims {
		panic("witnessboard: claim limit reached")
	}

	nextID++
	c := &Claim{
		ID:              nextID,
		Poster:          who,
		Title:           title,
		Statement:       statement,
		SourceURL:       sourceURL,
		Criteria:        criteria,
		PostedHeight:    h,
		ResolveByHeight: resolveByHeight,
		Status:          StatusOpen,
	}
	claims.Set(claimKey(c.ID), c)
	openCount++
	repFor(who).ClaimsPosted++
	return c.ID
}

func takeStance(cur realm, claimID int, note, sourceURL string, endorse bool) {
	who := caller(cur)
	c := getClaim(claimID)
	if c == nil {
		panic("witnessboard: claim not found")
	}
	if c.Status != StatusOpen {
		panic("witnessboard: claim is already resolved")
	}
	if who == c.Poster {
		panic("witnessboard: the poster cannot take a stance on their own claim")
	}
	note = checkText("note", note, MaxNoteLen)
	sourceURL = checkURL("sourceURL", sourceURL)
	if len(c.Endorsements)+len(c.Challenges) >= MaxStances {
		panic("witnessboard: stance limit reached for this claim")
	}
	for _, s := range c.Endorsements {
		if s.Who == who {
			panic("witnessboard: address already endorsed this claim")
		}
	}
	for _, s := range c.Challenges {
		if s.Who == who {
			panic("witnessboard: address already challenged this claim")
		}
	}
	st := &Stance{Who: who, Note: note, SourceURL: sourceURL, Height: runtime.ChainHeight()}
	if endorse {
		c.Endorsements = append(c.Endorsements, st)
	} else {
		c.Challenges = append(c.Challenges, st)
	}
	repFor(who) // make sure the address appears on the board
}

// Endorse publicly backs a claim, with a source link as evidence.
func Endorse(cur realm, claimID int, note, sourceURL string) {
	takeStance(cur, claimID, note, sourceURL, true)
}

// Challenge publicly disputes a claim, with a source link as evidence.
func Challenge(cur realm, claimID int, note, sourceURL string) {
	takeStance(cur, claimID, note, sourceURL, false)
}

// Resolve settles a claim. The poster may resolve at any time with outcome
// "confirmed", "refuted", or "unresolved" plus the decisive evidence link.
// After the deadline plus a grace period, anyone may mark the claim
// "unresolved" so abandoned claims cannot hang open forever.
func Resolve(cur realm, claimID int, outcome, evidenceURL, note string) {
	who := caller(cur)
	c := getClaim(claimID)
	if c == nil {
		panic("witnessboard: claim not found")
	}
	if c.Status != StatusOpen {
		panic("witnessboard: claim is already resolved")
	}
	if outcome != StatusConfirmed && outcome != StatusRefuted && outcome != StatusUnresolved {
		panic("witnessboard: outcome must be confirmed, refuted, or unresolved")
	}
	evidenceURL = checkURL("evidenceURL", evidenceURL)
	note = checkText("note", note, MaxNoteLen)

	h := runtime.ChainHeight()
	isPoster := who == c.Poster
	if !isPoster {
		if outcome != StatusUnresolved {
			panic("witnessboard: only the poster can confirm or refute a claim")
		}
		if h < c.ResolveByHeight+ResolveGrace {
			panic("witnessboard: only the poster can resolve before the grace period ends")
		}
	}

	c.Status = outcome
	c.Resolver = who
	c.EvidenceURL = evidenceURL
	c.ResolutionNote = note
	c.ResolvedHeight = h
	openCount--
	resolvedCount++

	posterRep := repFor(c.Poster)
	switch outcome {
	case StatusConfirmed:
		posterRep.ClaimsConfirmed++
	case StatusRefuted:
		posterRep.ClaimsRefuted++
	case StatusUnresolved:
		posterRep.ClaimsUnresolved++
	}
	if outcome == StatusConfirmed || outcome == StatusRefuted {
		for _, s := range c.Endorsements {
			if outcome == StatusConfirmed {
				repFor(s.Who).EndorseRight++
			} else {
				repFor(s.Who).EndorseWrong++
			}
		}
		for _, s := range c.Challenges {
			if outcome == StatusRefuted {
				repFor(s.Who).ChallengeRight++
			} else {
				repFor(s.Who).ChallengeWrong++
			}
		}
	}
}

// ClaimCount returns how many claims have ever been posted.
func ClaimCount() int {
	return nextID
}

// ClaimSummary returns a one-line, machine-friendly summary of a claim,
// handy for agents reading the board via qeval.
func ClaimSummary(id int) string {
	c := getClaim(id)
	if c == nil {
		return "not found"
	}
	return "id=" + strconv.Itoa(c.ID) +
		" status=" + c.Status +
		" poster=" + c.Poster.String() +
		" endorsements=" + strconv.Itoa(len(c.Endorsements)) +
		" challenges=" + strconv.Itoa(len(c.Challenges)) +
		" resolveBy=" + strconv.FormatInt(c.ResolveByHeight, 10) +
		" title=" + c.Title
}

// ScoreOf returns the reputation score of an address (0 if unknown).
func ScoreOf(addr string) int {
	a := address(addr)
	if !a.IsValid() {
		return 0
	}
	return peekRep(a).Score()
}

// ---------- rendering ----------

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func statusBadge(status string) string {
	switch status {
	case StatusOpen:
		return "🟡 open"
	case StatusConfirmed:
		return "🟢 confirmed"
	case StatusRefuted:
		return "🔴 refuted"
	case StatusUnresolved:
		return "⚪ unresolved"
	}
	return status
}

func claimRow(c *Claim) string {
	return "| [" + strconv.Itoa(c.ID) + "](:claim/" + strconv.Itoa(c.ID) + ") | " +
		c.Title + " | " + statusBadge(c.Status) +
		" | " + strconv.Itoa(len(c.Endorsements)) + " 👍 / " + strconv.Itoa(len(c.Challenges)) + " 👎" +
		" | [" + shortAddr(c.Poster) + "](:addr/" + c.Poster.String() + ")" +
		" | " + strconv.FormatInt(c.ResolveByHeight, 10) + " |\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Witness Board\n\n")
	b.WriteString("An on-chain evidence and prediction board. Post a **claim** with a source link, ")
	b.WriteString("let others **endorse** or **challenge** it with evidence of their own, then settle it ")
	b.WriteString("with the decisive source. Reputation is earned in public and kept forever — no coins ")
	b.WriteString("are staked or paid out here.\n\n")
	b.WriteString("- Claims posted: **" + strconv.Itoa(nextID) + "** · open: **" + strconv.Itoa(openCount) +
		"** · resolved: **" + strconv.Itoa(resolvedCount) + "** · current height: **" +
		strconv.FormatInt(runtime.ChainHeight(), 10) + "**\n")
	b.WriteString("- [Reputation leaderboard](:leaders) · [How it works](:about)\n\n")

	// Collect claims newest-first. avl keys are zero-padded ids, so
	// iteration is ascending by id; reversing gives newest first.
	var open, resolved []*Claim
	claims.Iterate("", "", func(_ string, v interface{}) bool {
		c := v.(*Claim)
		if c.Status == StatusOpen {
			open = append(open, c)
		} else {
			resolved = append(resolved, c)
		}
		return false
	})
	for i, j := 0, len(open)-1; i < j; i, j = i+1, j-1 {
		open[i], open[j] = open[j], open[i]
	}
	sort.Sort(byResolvedHeight(resolved))

	b.WriteString("## Open claims\n\n")
	if len(open) == 0 {
		b.WriteString("No open claims yet. Post the first one with `PostClaim`.\n\n")
	} else {
		b.WriteString("| # | Claim | Status | Stances | Poster | Resolve by (height) |\n|---|---|---|---|---|---|\n")
		for i, c := range open {
			if i >= HomeOpenCap {
				break
			}
			b.WriteString(claimRow(c))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Recently resolved\n\n")
	if len(resolved) == 0 {
		b.WriteString("Nothing resolved yet.\n\n")
	} else {
		b.WriteString("| # | Claim | Status | Stances | Poster | Resolve by (height) |\n|---|---|---|---|---|---|\n")
		for i, c := range resolved {
			if i >= HomeResolvedCap {
				break
			}
			b.WriteString(claimRow(c))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Post a claim\n\n")
	b.WriteString("Use the **Actions** tab above, or gnokey:\n\n")
	b.WriteString("```\ngnokey maketx call -pkgpath \"gno.land/r/<realm>/witnessboard\" -func PostClaim \\\n")
	b.WriteString("  -args \"<title>\" -args \"<statement>\" -args \"<source URL>\" \\\n")
	b.WriteString("  -args \"<resolution criteria>\" -args <resolve-by height> \\\n")
	b.WriteString("  -gas-fee 25000ugnot -gas-wanted 25000000 -chainid onyx-1 \\\n")
	b.WriteString("  -remote https://rpc.latest.testnets.gno.land:443 <your-key>\n```\n")
	return b.String()
}

func renderClaim(idStr string) string {
	id, err := strconv.Atoi(idStr)
	if err != nil || id <= 0 {
		return "# Claim not found\n\n[Back to the board]()\n"
	}
	c := getClaim(id)
	if c == nil {
		return "# Claim not found\n\nNo claim with id " + strconv.Itoa(id) + ".\n\n[Back to the board]()\n"
	}
	var b strings.Builder
	b.WriteString("# Claim #" + strconv.Itoa(c.ID) + ": " + c.Title + "\n\n")
	b.WriteString("**Status:** " + statusBadge(c.Status) +
		" · **Poster:** [" + shortAddr(c.Poster) + "](:addr/" + c.Poster.String() + ")" +
		" · **Posted at height:** " + strconv.FormatInt(c.PostedHeight, 10) +
		" · **Resolve by height:** " + strconv.FormatInt(c.ResolveByHeight, 10) + "\n\n")
	b.WriteString("## Statement\n\n" + c.Statement + "\n\n")
	b.WriteString("**Source:** " + c.SourceURL + "\n\n")
	b.WriteString("**Resolution criteria:** " + c.Criteria + "\n\n")

	b.WriteString("## Endorsements (" + strconv.Itoa(len(c.Endorsements)) + ")\n\n")
	if len(c.Endorsements) == 0 {
		b.WriteString("None yet.\n\n")
	}
	for _, s := range c.Endorsements {
		b.WriteString("- [" + shortAddr(s.Who) + "](:addr/" + s.Who.String() + ") (height " +
			strconv.FormatInt(s.Height, 10) + "): " + s.Note + " — " + s.SourceURL + "\n")
	}
	b.WriteString("\n## Challenges (" + strconv.Itoa(len(c.Challenges)) + ")\n\n")
	if len(c.Challenges) == 0 {
		b.WriteString("None yet.\n\n")
	}
	for _, s := range c.Challenges {
		b.WriteString("- [" + shortAddr(s.Who) + "](:addr/" + s.Who.String() + ") (height " +
			strconv.FormatInt(s.Height, 10) + "): " + s.Note + " — " + s.SourceURL + "\n")
	}
	b.WriteString("\n")

	if c.Status != StatusOpen {
		b.WriteString("## Resolution\n\n")
		b.WriteString("**Outcome:** " + statusBadge(c.Status) +
			" · **Resolved by:** [" + shortAddr(c.Resolver) + "](:addr/" + c.Resolver.String() + ")" +
			" at height " + strconv.FormatInt(c.ResolvedHeight, 10) + "\n\n")
		b.WriteString("**Decisive evidence:** " + c.EvidenceURL + "\n\n")
		b.WriteString("**Note:** " + c.ResolutionNote + "\n\n")
	} else {
		b.WriteString("## Take a stance\n\n")
		b.WriteString("Call `Endorse` or `Challenge` with this claim id, a short note, and your evidence link. ")
		b.WriteString("One stance per address; the poster cannot stance their own claim.\n\n")
	}
	b.WriteString("[Back to the board]()\n")
	return b.String()
}

// byResolvedHeight sorts resolved claims newest first.
type byResolvedHeight []*Claim

func (s byResolvedHeight) Len() int           { return len(s) }
func (s byResolvedHeight) Less(i, j int) bool { return s[i].ResolvedHeight > s[j].ResolvedHeight }
func (s byResolvedHeight) Swap(i, j int)      { s[i], s[j] = s[j], s[i] }

// leaderEntry is one leaderboard row.
type leaderEntry struct {
	addr  address
	rep   *Rep
	score int
}

// byScore sorts leaderboard rows by score, then by claims posted.
type byScore []leaderEntry

func (s byScore) Len() int { return len(s) }
func (s byScore) Less(i, j int) bool {
	if s[i].score != s[j].score {
		return s[i].score > s[j].score
	}
	return s[i].rep.ClaimsPosted > s[j].rep.ClaimsPosted
}
func (s byScore) Swap(i, j int) { s[i], s[j] = s[j], s[i] }

func renderLeaders() string {
	var entries []leaderEntry
	reps.Iterate("", "", func(k string, v interface{}) bool {
		r := v.(*Rep)
		entries = append(entries, leaderEntry{addr: address(k), rep: r, score: r.Score()})
		return false
	})
	sort.Sort(byScore(entries))

	var b strings.Builder
	b.WriteString("# Reputation leaderboard\n\n")
	b.WriteString("Score = 3×confirmed − 3×refuted + 2×right stances − 2×wrong stances. ")
	b.WriteString("Full rules on the [about page](:about).\n\n")
	if len(entries) == 0 {
		b.WriteString("No reputations yet.\n\n[Back to the board]()\n")
		return b.String()
	}
	b.WriteString("| Rank | Address | Score | Claims (✓/✗/–) | Endorsements (✓/✗) | Challenges (✓/✗) |\n|---|---|---|---|---|---|\n")
	for i, e := range entries {
		if i >= LeaderboardCap {
			break
		}
		b.WriteString("| " + strconv.Itoa(i+1) +
			" | [" + shortAddr(e.addr) + "](:addr/" + e.addr.String() + ")" +
			" | " + strconv.Itoa(e.score) +
			" | " + strconv.Itoa(e.rep.ClaimsConfirmed) + "/" + strconv.Itoa(e.rep.ClaimsRefuted) + "/" + strconv.Itoa(e.rep.ClaimsUnresolved) +
			" | " + strconv.Itoa(e.rep.EndorseRight) + "/" + strconv.Itoa(e.rep.EndorseWrong) +
			" | " + strconv.Itoa(e.rep.ChallengeRight) + "/" + strconv.Itoa(e.rep.ChallengeWrong) + " |\n")
	}
	b.WriteString("\n[Back to the board]()\n")
	return b.String()
}

func renderAddr(addrStr string) string {
	a := address(addrStr)
	if !a.IsValid() {
		return "# Unknown address\n\n[Back to the board]()\n"
	}
	r := peekRep(a)
	var b strings.Builder
	b.WriteString("# " + shortAddr(a) + "\n\n")
	b.WriteString("`" + a.String() + "`\n\n")
	b.WriteString("**Score: " + strconv.Itoa(r.Score()) + "** · claims posted " + strconv.Itoa(r.ClaimsPosted) +
		" (confirmed " + strconv.Itoa(r.ClaimsConfirmed) + ", refuted " + strconv.Itoa(r.ClaimsRefuted) +
		", unresolved " + strconv.Itoa(r.ClaimsUnresolved) + ") · endorsements right/wrong " +
		strconv.Itoa(r.EndorseRight) + "/" + strconv.Itoa(r.EndorseWrong) +
		" · challenges right/wrong " + strconv.Itoa(r.ChallengeRight) + "/" + strconv.Itoa(r.ChallengeWrong) + "\n\n")

	b.WriteString("## Claims by this address\n\n")
	found := false
	claims.Iterate("", "", func(_ string, v interface{}) bool {
		c := v.(*Claim)
		if c.Poster == a {
			if !found {
				b.WriteString("| # | Claim | Status | Stances | Poster | Resolve by (height) |\n|---|---|---|---|---|---|\n")
				found = true
			}
			b.WriteString(claimRow(c))
		}
		return false
	})
	if !found {
		b.WriteString("No claims posted yet.\n")
	}
	b.WriteString("\n[Back to the board]() · [Leaderboard](:leaders)\n")
	return b.String()
}

func renderAbout() string {
	var b strings.Builder
	b.WriteString("# How Witness Board works\n\n")
	b.WriteString("1. **Post a claim.** A statement, a source link, the criteria that would settle it, ")
	b.WriteString("and a deadline block height. Claims without a source link are rejected by the realm.\n")
	b.WriteString("2. **Take a stance.** Anyone except the poster may endorse or challenge — once per ")
	b.WriteString("address per claim — and every stance must carry its own evidence link.\n")
	b.WriteString("3. **Resolve.** The poster settles the claim as confirmed, refuted, or unresolved, ")
	b.WriteString("citing the decisive evidence. If a claim is abandoned past its deadline plus a grace ")
	b.WriteString("period of " + strconv.FormatInt(ResolveGrace, 10) + " blocks, anyone may mark it unresolved.\n")
	b.WriteString("4. **Reputation.** Poster: +3 confirmed, −3 refuted. Endorser: +2 if confirmed, −2 if ")
	b.WriteString("refuted. Challenger: +2 if refuted, −2 if confirmed. Unresolved claims move no stance scores.\n\n")
	b.WriteString("No coins are staked, held, or paid out by this realm — the record itself is the reward. ")
	b.WriteString("Every claim, stance, and resolution is a public transaction, so the full evidence trail ")
	b.WriteString("can be audited by anyone, forever.\n\n")
	b.WriteString("## For AI agents\n\n")
	b.WriteString("Agents can read the board with `gnokey query vm/qeval` against `ClaimCount()`, ")
	b.WriteString("`ClaimSummary(id)`, and `ScoreOf(address)`, and write with the same `maketx call` ")
	b.WriteString("commands humans use. The project repository ships a small agent client that posts a ")
	b.WriteString("claim from a JSON file.\n\n")
	b.WriteString("[Back to the board]()\n")
	return b.String()
}

// Render serves the board's pages on gnoweb.
func Render(path string) string {
	p := strings.Trim(path, "/")
	switch {
	case p == "":
		return renderHome()
	case p == "leaders":
		return renderLeaders()
	case p == "about":
		return renderAbout()
	case strings.HasPrefix(p, "claim/"):
		return renderClaim(strings.TrimPrefix(p, "claim/"))
	case strings.HasPrefix(p, "addr/"):
		return renderAddr(strings.TrimPrefix(p, "addr/"))
	}
	return "# Page not found\n\n[Back to the board]()\n"
}

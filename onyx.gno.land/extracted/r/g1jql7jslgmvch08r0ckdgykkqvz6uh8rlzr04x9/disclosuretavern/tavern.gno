// Package disclosuretavern is the Disclosure Tavern realm: an on-chain
// coordinated vulnerability disclosure board with a GNOT bounty escrow.
//
// Flow:
//  1. A researcher calls SubmitReport with a title, scope, severity and
//     the SHA-256 hash of the full report. The vulnerability itself is
//     NEVER written on-chain — only the hash commits to its existence
//     and submission time.
//  2. The keeper (the realm deployer) moves the report through
//     Received -> Triaged -> Validated -> Fixed -> Disclosed.
//  3. Anyone can fund the bounty pot with FundPot (payable, ugnot).
//     The keeper pays a bounty with AwardBounty once a report is
//     Validated; the award is a side branch (Validated -> Awarded ->
//     Fixed) so a paid report can still be fixed and disclosed.
//  4. The reporter can Withdraw a report while it is still Received.
//
// Caller identity always comes from cur.Previous() (the direct caller
// of the crossing function), never from an address parameter. Payment
// functions require a direct user call (cur.Previous().IsUserCall()),
// because unsafe.OriginSend() only describes coins that actually
// landed at this realm when the caller is a pure EOA.
package disclosuretavern

import (
	"strconv"
	"strings"
	"time"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	disc "gno.land/p/g1jql7jslgmvch08r0ckdgykkqvz6uh8rlzr04x9/disclosure"
)

// keeper is the tavern keeper: the deployer of this realm. Only the
// keeper can acknowledge, triage, validate, fix, disclose, and award
// bounties. (Same pattern as gno.land/r/gnoland/boards2, which hardcodes
// its initial owner address.)
var keeper address = "g1jql7jslgmvch08r0ckdgykkqvz6uh8rlzr04x9"

// realmPath is this realm's on-chain path, used in Render output.
const realmPath = "gno.land/r/g1jql7jslgmvch08r0ckdgykkqvz6uh8rlzr04x9/disclosuretavern"

var (
	nextID        = 1
	reports       = map[int]disc.Report{}
	pot    int64  // ugnot currently escrowed in the pot
	totalFunded   int64
	totalAwarded  int64
	contributions = map[address]int64{}
)

// mustUserCall panics unless the direct caller is a user (EOA).
func mustUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls (gnokey maketx call) accepted")
	}
}

// mustKeeper panics unless the direct caller is the tavern keeper.
func mustKeeper(cur realm) {
	if cur.Previous().Address() != keeper {
		panic("only the tavern keeper can do this")
	}
}

// mustReport returns the report with id or panics.
func mustReport(id int) disc.Report {
	r, ok := reports[id]
	if !ok {
		panic("report not found: " + strconv.Itoa(id))
	}
	return r
}

func nowUnix() int64 {
	return time.Now().Unix()
}

// SubmitReport records a new disclosure commitment and returns its id.
// The full report stays off-chain; only its SHA-256 hash is committed.
func SubmitReport(cur realm, title, scope, severity, reportHash string) int {
	mustUserCall(cur)
	caller := cur.Previous().Address()
	if !disc.ValidateTitle(title) {
		panic("invalid title: 1-120 chars, single line")
	}
	if !disc.ValidateScope(scope) {
		panic("invalid scope: 1-200 chars, single line")
	}
	sev, ok := disc.ParseSeverity(severity)
	if !ok {
		panic("invalid severity: Low, Medium, High, or Critical")
	}
	if !disc.IsValidReportHash(reportHash) {
		panic("invalid reportHash: must be 64 hex characters (SHA-256)")
	}
	id := nextID
	nextID++
	now := nowUnix()
	reports[id] = disc.Report{
		ID:          id,
		Title:       title,
		Scope:       scope,
		Severity:    sev,
		ReportHash:  strings.ToLower(reportHash),
		Reporter:    caller,
		Status:      disc.StatusReceived,
		SubmittedAt: now,
		History: []disc.HistoryEvent{
			{Status: disc.StatusReceived, Note: "submitted", At: now},
		},
	}
	return id
}

// Acknowledge records that the keeper has seen a Received report. It is
// a recorded event, not a state change.
func Acknowledge(cur realm, id int, note string) {
	mustUserCall(cur)
	mustKeeper(cur)
	if !disc.ValidateNote(note) {
		panic("note too long: max 500 chars")
	}
	r := mustReport(id)
	if r.Status != disc.StatusReceived {
		panic("can only acknowledge a Received report")
	}
	r.History = append(r.History, disc.HistoryEvent{
		Status: disc.StatusReceived, Note: "ack: " + note, At: nowUnix(),
	})
	reports[id] = r
}

// transition moves a report to a new status after the keeper checks.
func transition(cur realm, id int, to disc.Status, note string) {
	mustUserCall(cur)
	mustKeeper(cur)
	if !disc.ValidateNote(note) {
		panic("note too long: max 500 chars")
	}
	r := mustReport(id)
	if !disc.CanTransition(r.Status, to) {
		panic("illegal transition: " + r.Status.String() + " -> " + to.String())
	}
	now := nowUnix()
	r.Status = to
	if to == disc.StatusTriaged {
		r.TriagedAt = now
	}
	r.History = append(r.History, disc.HistoryEvent{Status: to, Note: note, At: now})
	reports[id] = r
}

// Triage moves a report Received -> Triaged.
func Triage(cur realm, id int, note string) {
	transition(cur, id, disc.StatusTriaged, note)
}

// Validate moves a report Triaged -> Validated.
func Validate(cur realm, id int, note string) {
	transition(cur, id, disc.StatusValidated, note)
}

// MarkFixed moves a report Validated (or Awarded) -> Fixed.
func MarkFixed(cur realm, id int, note string) {
	transition(cur, id, disc.StatusFixed, note)
}

// Disclose moves a report Fixed -> Disclosed.
func Disclose(cur realm, id int, note string) {
	transition(cur, id, disc.StatusDisclosed, note)
}

// Withdraw lets the reporter pull a report while it is still Received.
func Withdraw(cur realm, id int) {
	mustUserCall(cur)
	caller := cur.Previous().Address()
	r := mustReport(id)
	if r.Reporter != caller {
		panic("only the reporter can withdraw")
	}
	if !disc.CanTransition(r.Status, disc.StatusWithdrawn) {
		panic("can only withdraw a Received report")
	}
	now := nowUnix()
	r.Status = disc.StatusWithdrawn
	r.History = append(r.History, disc.HistoryEvent{
		Status: disc.StatusWithdrawn, Note: "withdrawn by reporter", At: now,
	})
	reports[id] = r
}

// FundPot adds the ugnot sent with this transaction to the bounty pot.
// The sent amount IS the funding: call with -send, e.g.
// gnokey maketx call -pkgpath <realm> -func FundPot -send 1000000ugnot ...
func FundPot(cur realm) {
	mustUserCall(cur)
	sent := unsafe.OriginSend()
	amt := sent.AmountOf("ugnot")
	if amt <= 0 {
		panic("FundPot requires ugnot sent with the transaction (-send)")
	}
	caller := cur.Previous().Address()
	pot += amt
	totalFunded += amt
	contributions[caller] += amt
}

// AwardBounty pays amount ugnot from the pot to the reporter of a
// Validated report. One award per report; the report moves to Awarded
// and can still be fixed and disclosed afterwards.
func AwardBounty(cur realm, id int, amount int64) {
	mustUserCall(cur)
	mustKeeper(cur)
	r := mustReport(id)
	if r.Status != disc.StatusValidated {
		panic("can only award a Validated report")
	}
	if r.Awarded != 0 {
		panic("bounty already awarded for this report")
	}
	if !disc.ValidateAward(amount, pot) {
		panic("invalid award: must be positive and within the pot")
	}
	realmAddr := cur.Address()
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if banker_.GetCoin(realmAddr, "ugnot") < amount {
		panic("pot balance too low")
	}
	banker_.SendCoins(realmAddr, r.Reporter, chain.NewCoins(chain.NewCoin("ugnot", amount)))
	pot -= amount
	totalAwarded += amount
	now := nowUnix()
	r.Awarded = amount
	r.Status = disc.StatusAwarded
	r.History = append(r.History, disc.HistoryEvent{
		Status: disc.StatusAwarded,
		Note:   "bounty awarded: " + strconv.FormatInt(amount, 10) + " ugnot",
		At:     now,
	})
	reports[id] = r
}

// GetReport returns a copy of the report with id (read-only).
func GetReport(id int) disc.Report {
	return mustReport(id)
}

// ListReports returns reports with the given status, newest first. An
// empty statusFilter returns every report.
func ListReports(statusFilter string) []disc.Report {
	var out []disc.Report
	for id := nextID - 1; id >= 1; id-- {
		r := reports[id]
		if statusFilter != "" && r.Status.String() != statusFilter {
			continue
		}
		out = append(out, r)
	}
	return out
}

// LeaderboardEntry is one row of the researcher leaderboard.
type LeaderboardEntry struct {
	Reporter  address
	Validated int
	Awarded   int64
}

// Leaderboard ranks reporters by validated reports (then by bounty,
// then by address for determinism). A report counts as validated once
// it reached Validated or beyond (Awarded, Fixed, Disclosed).
func Leaderboard() []LeaderboardEntry {
	entries := map[address]LeaderboardEntry{}
	var order []address
	for id := 1; id < nextID; id++ {
		r := reports[id]
		switch r.Status {
		case disc.StatusValidated, disc.StatusAwarded, disc.StatusFixed, disc.StatusDisclosed:
			// counts as validated
		default:
			continue
		}
		e, ok := entries[r.Reporter]
		if !ok {
			order = append(order, r.Reporter)
		}
		e.Reporter = r.Reporter
		e.Validated++
		e.Awarded += r.Awarded
		entries[r.Reporter] = e
	}
	// insertion sort: Validated desc, Awarded desc, address asc
	for i := 1; i < len(order); i++ {
		for j := i; j > 0; j-- {
			a, b := entries[order[j]], entries[order[j-1]]
			swap := a.Validated > b.Validated ||
				(a.Validated == b.Validated && a.Awarded > b.Awarded) ||
				(a.Validated == b.Validated && a.Awarded == b.Awarded && a.Reporter.String() < b.Reporter.String())
			if !swap {
				break
			}
			order[j], order[j-1] = order[j-1], order[j]
		}
	}
	out := make([]LeaderboardEntry, 0, len(order))
	for _, addr := range order {
		out = append(out, entries[addr])
	}
	return out
}

// BoardStats is the board's public statistics snapshot.
type BoardStats struct {
	TotalReports   int
	OpenReports    int
	ValidatedTotal int
	DisclosedTotal int
	Pot            int64
	TotalFunded    int64
	TotalAwarded   int64
	MedianTriage   int64 // seconds from submit to triage, -1 if none triaged yet
}

// Stats returns the board statistics (read-only).
func Stats() BoardStats {
	var st BoardStats
	var durations []int64
	for id := 1; id < nextID; id++ {
		r := reports[id]
		st.TotalReports++
		if r.Status.IsOpen() {
			st.OpenReports++
		}
		switch r.Status {
		case disc.StatusValidated, disc.StatusAwarded, disc.StatusFixed, disc.StatusDisclosed:
			st.ValidatedTotal++
		}
		if r.Status == disc.StatusDisclosed {
			st.DisclosedTotal++
		}
		if d := r.TriageDuration(); d >= 0 {
			durations = append(durations, d)
		}
	}
	st.Pot = pot
	st.TotalFunded = totalFunded
	st.TotalAwarded = totalAwarded
	st.MedianTriage = disc.MedianInt64(durations)
	return st
}

// PotBalance returns the ugnot currently escrowed (read-only).
func PotBalance() int64 {
	return pot
}

// Keeper returns the tavern keeper's address (read-only).
func Keeper() address {
	return keeper
}

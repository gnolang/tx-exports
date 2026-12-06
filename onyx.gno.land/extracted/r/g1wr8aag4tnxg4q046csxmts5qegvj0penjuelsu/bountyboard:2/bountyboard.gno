// Package bountyboard implements BountyBoard: an escrowed bounty board
// realm for Gno.land, presented as a tavern notice board.
//
// A patron posts a bounty and attaches ugnot, which the realm holds in
// escrow. A hunter claims the bounty, does the work, and submits it.
// When the patron approves, the escrow pays the hunter and the hunter
// earns reputation on the public leaderboard. The incentive rules are
// two-sided (this balance is the point of the design):
//   - a patron who goes silent past the review window loses by
//     timeout: the hunter claims the payout;
//   - a patron who receives junk work can reject it with a reason and
//     send the hunter back to work — but only a limited number of
//     times, after which the bounty reopens to other hunters and the
//     escrow stays locked until the deadline, so rejection cannot be
//     used to steal finished work for free;
//   - a hunter who claims and goes quiet loses the claim when it goes
//     stale, so bounties cannot be squatted.
// Patrons can cancel an unclaimed bounty, and expired bounties are
// refundable.
//
// The state machine is deliberately split in two layers:
//   - pure transition functions (postBounty, claimBounty, ...) that own
//     every rule and only mutate state, returning any payout to make;
//   - thin exported wrappers that read the caller, the sent coins and
//     the block time, run a transition, and only then move coins
//     (checks-effects-interactions).
//
// NOTE: first draft, written against the Gno v1.8 realm API as used by
// realms live on the Onyx testnet. It has NOT been compiled yet — the
// toolchain install is pending approval. Expect at most small API
// fixes on the first `gno test` run.
package bountyboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"sort"
	"strconv"
	"strings"
	"time"
)

// realmPath is this realm's on-chain path. It is set to the deployer's
// address namespace (gno.land/r/<g1-address>/bountyboard) at deploy
// time; the local dev path is used for `gno test`.
const realmPath = "gno.land/r/g1wr8aag4tnxg4q046csxmts5qegvj0penjuelsu/bountyboard"

const (
	denomUGNOT = "ugnot"

	// minBounty keeps dust bounties off the board (0.01 GNOT).
	minBounty = 10000

	// reviewWindow is how long a patron has to approve or reject a
	// submission before the hunter may claim by timeout (3 days).
	reviewWindow = 3 * 24 * 3600

	// claimWindow is how long a hunter may hold a claim without
	// submitting before the claim goes stale and anyone can reopen
	// the bounty (48 hours, and never past the bounty deadline).
	claimWindow = 48 * 3600

	// maxRejections is how many times a patron may reject one
	// hunter's submissions before the bounty reopens to other
	// hunters (the escrow stays locked until the deadline either
	// way, so a patron gains nothing by rejecting good work).
	maxRejections = 2
)

// Bounty lifecycle statuses.
const (
	StatusOpen      = 0 // posted, waiting for a hunter
	StatusClaimed   = 1 // a hunter is working on it
	StatusSubmitted = 2 // work submitted, waiting for the patron
	StatusPaid      = 3 // escrow paid out to the hunter
	StatusClosed    = 4 // cancelled or expired, escrow refunded
)

// Bounty is one notice pinned to the board.
type Bounty struct {
	ID             int
	Patron         address
	Title          string
	Description    string
	Reward         int64 // ugnot held in escrow
	Deadline       int64 // unix seconds; last moment to submit work
	Status         int
	Hunter         address
	ClaimedAt      int64 // when the current claim was made
	WorkNote       string
	SubmittedAt    int64
	ReviewDeadline int64 // after this, hunter may claim by timeout
	PaidByTimeout  bool
	Rejections     int    // consecutive rejections of the current hunter
	LastRejection  string // patron's most recent rejection reason
	CancelLocked   bool   // set when reopened after repeated rejections:
	// the patron can no longer cancel, only reclaim after the deadline
}

// HunterStats is a hunter's public reputation.
type HunterStats struct {
	Completed int
	Earned    int64 // total ugnot earned
}

var (
	bounties   = make(map[int]*Bounty)
	nextBounty = 1

	hunters     = make(map[address]*HunterStats)
	hunterOrder []address // first-seen order, for stable rendering

	totalPaid int64 // lifetime ugnot paid to hunters
)

// ---------------------------------------------------------------------------
// Pure state transitions. These functions own the rules; they never touch
// the banker. Payouts are returned to the caller as (to, amount) so the
// exported wrappers can move coins after state is final.
// ---------------------------------------------------------------------------

func postBounty(patron address, amount int64, title, desc string, deadline, now int64) int {
	if amount < minBounty {
		panic("bounty too small: send at least " + strconv.Itoa(minBounty) + " ugnot")
	}
	if title == "" {
		panic("bounty needs a title")
	}
	if deadline <= now {
		panic("deadline must be in the future")
	}
	id := nextBounty
	nextBounty++
	bounties[id] = &Bounty{
		ID:          id,
		Patron:      patron,
		Title:       title,
		Description: desc,
		Reward:      amount,
		Deadline:    deadline,
		Status:      StatusOpen,
	}
	return id
}

func getBounty(id int) *Bounty {
	b, ok := bounties[id]
	if !ok {
		panic("no bounty with id " + strconv.Itoa(id))
	}
	return b
}

func claimBounty(hunter address, id int, now int64) {
	b := getBounty(id)
	if b.Status != StatusOpen {
		panic("bounty is not open")
	}
	if hunter == b.Patron {
		panic("patron cannot claim their own bounty")
	}
	if now >= b.Deadline {
		panic("bounty deadline has passed")
	}
	b.Status = StatusClaimed
	b.Hunter = hunter
	b.ClaimedAt = now
	b.Rejections = 0
	b.LastRejection = ""
}

// staleAt is when the current claim goes stale: claimWindow after the
// claim, or the bounty deadline, whichever comes first.
func (b *Bounty) staleAt() int64 {
	if b.ClaimedAt+claimWindow < b.Deadline {
		return b.ClaimedAt + claimWindow
	}
	return b.Deadline
}

// expireClaim reopens a bounty whose hunter never submitted. Anyone
// may call it once the claim is stale (but not after the deadline —
// from then on the patron reclaims the escrow instead).
func expireClaim(id int, now int64) {
	b := getBounty(id)
	if b.Status != StatusClaimed {
		panic("bounty has no live claim")
	}
	if now <= b.staleAt() {
		panic("claim is not stale yet")
	}
	if now > b.Deadline {
		panic("bounty is past its deadline; patron should reclaim")
	}
	b.Status = StatusOpen
	b.Hunter = address("")
	b.ClaimedAt = 0
	b.Rejections = 0
	b.LastRejection = ""
}

func releaseClaim(hunter address, id int) {
	b := getBounty(id)
	if b.Status != StatusClaimed {
		panic("bounty is not claimed")
	}
	if hunter != b.Hunter {
		panic("only the hunter can release this claim")
	}
	b.Status = StatusOpen
	b.Hunter = address("")
	b.ClaimedAt = 0
	b.Rejections = 0
	b.LastRejection = ""
}

func submitWork(hunter address, id int, note string, now int64) {
	b := getBounty(id)
	if b.Status != StatusClaimed {
		panic("bounty is not claimed")
	}
	if hunter != b.Hunter {
		panic("only the hunter can submit work")
	}
	if now > b.Deadline {
		panic("submission deadline has passed")
	}
	if now > b.staleAt() {
		panic("claim has gone stale; the bounty can be reopened")
	}
	if note == "" {
		panic("submission needs a note describing the work")
	}
	b.Status = StatusSubmitted
	b.WorkNote = note
	b.SubmittedAt = now
	b.ReviewDeadline = now + reviewWindow
}

// rejectSubmission sends submitted work back with a reason. The hunter
// keeps the claim and may revise and resubmit — unless this was one
// rejection too many, in which case the bounty reopens to other
// hunters. Either way the escrow stays locked in the realm: the
// patron cannot recover it by rejecting, only by the deadline rules.
func rejectSubmission(patron address, id int, reason string, now int64) {
	b := getBounty(id)
	if patron != b.Patron {
		panic("only the patron can reject")
	}
	if b.Status != StatusSubmitted {
		panic("bounty has no submitted work to reject")
	}
	if reason == "" {
		panic("rejection needs a reason")
	}
	b.Rejections++
	b.LastRejection = reason
	b.WorkNote = ""
	b.SubmittedAt = 0
	b.ReviewDeadline = 0
	if b.Rejections > maxRejections {
		b.Status = StatusOpen
		b.Hunter = address("")
		b.ClaimedAt = 0
		b.Rejections = 0
		b.CancelLocked = true
	} else {
		// Back to work, with a fresh claim window for the revision.
		b.Status = StatusClaimed
		b.ClaimedAt = now
	}
}

// payOut finalises a submitted bounty: state first, payout instruction
// second. The wrapper performs the actual coin transfer.
func payOut(b *Bounty, byTimeout bool) (address, int64) {
	b.Status = StatusPaid
	b.PaidByTimeout = byTimeout
	stats, ok := hunters[b.Hunter]
	if !ok {
		stats = &HunterStats{}
		hunters[b.Hunter] = stats
		hunterOrder = append(hunterOrder, b.Hunter)
	}
	stats.Completed++
	stats.Earned += b.Reward
	totalPaid += b.Reward
	return b.Hunter, b.Reward
}

func approveBounty(patron address, id int) (address, int64) {
	b := getBounty(id)
	if patron != b.Patron {
		panic("only the patron can approve")
	}
	if b.Status != StatusSubmitted {
		panic("bounty has no submitted work to approve")
	}
	return payOut(b, false)
}

func claimTimeout(hunter address, id int, now int64) (address, int64) {
	b := getBounty(id)
	if hunter != b.Hunter {
		panic("only the hunter can claim this payout")
	}
	if b.Status != StatusSubmitted {
		panic("bounty has no submitted work")
	}
	if now <= b.ReviewDeadline {
		panic("patron still has time to review")
	}
	return payOut(b, true)
}

func cancelBounty(patron address, id int) (address, int64) {
	b := getBounty(id)
	if patron != b.Patron {
		panic("only the patron can cancel")
	}
	if b.Status != StatusOpen {
		panic("only an unclaimed bounty can be cancelled")
	}
	if b.CancelLocked {
		panic("escrow is locked until the deadline after repeated rejections")
	}
	b.Status = StatusClosed
	return b.Patron, b.Reward
}

func reclaimExpired(patron address, id int, now int64) (address, int64) {
	b := getBounty(id)
	if patron != b.Patron {
		panic("only the patron can reclaim")
	}
	if b.Status != StatusOpen && b.Status != StatusClaimed {
		panic("bounty cannot be reclaimed in its current state")
	}
	if now <= b.Deadline {
		panic("bounty has not expired yet")
	}
	b.Status = StatusClosed
	return b.Patron, b.Reward
}

// escrowTotal is the ugnot the realm must hold: the sum of rewards of
// all bounties that are not yet paid or closed.
func escrowTotal() int64 {
	var sum int64
	for _, b := range bounties {
		if b.Status == StatusOpen || b.Status == StatusClaimed || b.Status == StatusSubmitted {
			sum += b.Reward
		}
	}
	return sum
}

// ---------------------------------------------------------------------------
// Exported wrappers: caller / coins / time in, transition, coins out.
// ---------------------------------------------------------------------------

func callerOf(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	return cur.Previous().Address()
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denomUGNOT, amount)))
}

// PostBounty pins a new bounty to the board. Send the reward with the
// call; the realm holds it in escrow until payout or refund.
// Returns the new bounty id.
func PostBounty(cur realm, title string, description string, deadline int64) int {
	patron := callerOf(cur)
	amount := unsafe.OriginSend().AmountOf(denomUGNOT)
	return postBounty(patron, amount, title, description, deadline, time.Now().Unix())
}

// ClaimBounty makes the caller the hunter for an open bounty.
func ClaimBounty(cur realm, id int) {
	claimBounty(callerOf(cur), id, time.Now().Unix())
}

// ReleaseClaim gives up a claim, reopening the bounty to other hunters.
func ReleaseClaim(cur realm, id int) {
	releaseClaim(callerOf(cur), id)
}

// ExpireClaim reopens a bounty whose hunter went quiet: once a claim
// is stale (no submission within the claim window), anyone may call
// this to free the bounty for other hunters.
func ExpireClaim(cur realm, id int) {
	callerOf(cur) // any direct user may expire a stale claim
	expireClaim(id, time.Now().Unix())
}

// RejectSubmission sends submitted work back to the hunter with a
// reason. After too many rejections the bounty reopens instead; the
// escrow stays locked either way.
func RejectSubmission(cur realm, id int, reason string) {
	rejectSubmission(callerOf(cur), id, reason, time.Now().Unix())
}

// SubmitWork delivers the hunter's work (a note or link) to the patron.
func SubmitWork(cur realm, id int, note string) {
	submitWork(callerOf(cur), id, note, time.Now().Unix())
}

// ApproveBounty approves submitted work and pays the hunter from escrow.
func ApproveBounty(cur realm, id int) {
	patron := callerOf(cur)
	to, amount := approveBounty(patron, id)
	pay(cur, to, amount)
}

// ClaimTimeout pays the hunter when the patron did not review in time.
func ClaimTimeout(cur realm, id int) {
	hunter := callerOf(cur)
	to, amount := claimTimeout(hunter, id, time.Now().Unix())
	pay(cur, to, amount)
}

// CancelBounty cancels an unclaimed bounty and refunds the patron.
func CancelBounty(cur realm, id int) {
	patron := callerOf(cur)
	to, amount := cancelBounty(patron, id)
	pay(cur, to, amount)
}

// ReclaimExpired refunds the patron for a bounty that expired while
// open or claimed (but never after work was submitted).
func ReclaimExpired(cur realm, id int) {
	patron := callerOf(cur)
	to, amount := reclaimExpired(patron, id, time.Now().Unix())
	pay(cur, to, amount)
}

// ---------------------------------------------------------------------------
// Read-only views
// ---------------------------------------------------------------------------

// BountyCount returns how many bounties were ever posted.
func BountyCount() int { return nextBounty - 1 }

// EscrowTotal returns the ugnot currently owed to open bounties.
func EscrowTotal() int64 { return escrowTotal() }

// EscrowBalance returns the realm's actual ugnot balance. On a healthy
// board it always equals EscrowTotal.
func EscrowBalance() int64 {
	addr := chain.PackageAddress(realmPath)
	return banker.NewReadonlyBanker().GetCoin(addr, denomUGNOT)
}

// HunterReputation returns a hunter's completed count and total earned.
func HunterReputation(hunter address) (int, int64) {
	if s, ok := hunters[hunter]; ok {
		return s.Completed, s.Earned
	}
	return 0, 0
}

// ---------------------------------------------------------------------------
// Rendering (gnoweb)
// ---------------------------------------------------------------------------

// leaderRow / leaderRows adapt the leaderboard to sort.Interface
// (Gno's sort package has no sort.Slice).
type leaderRow struct {
	addr  address
	stats *HunterStats
}

type leaderRows []leaderRow

func (r leaderRows) Len() int { return len(r) }

func (r leaderRows) Less(i, j int) bool {
	if r[i].stats.Earned != r[j].stats.Earned {
		return r[i].stats.Earned > r[j].stats.Earned
	}
	return r[i].stats.Completed > r[j].stats.Completed
}

func (r leaderRows) Swap(i, j int) { r[i], r[j] = r[j], r[i] }

func fmtGNOT(ugnot int64) string {
	frac := strconv.FormatInt(ugnot%1000000, 10)
	for len(frac) < 6 {
		frac = "0" + frac
	}
	return strconv.FormatInt(ugnot/1000000, 10) + "." + frac + " GNOT"
}

func fmtTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func statusName(s int) string {
	switch s {
	case StatusOpen:
		return "OPEN"
	case StatusClaimed:
		return "CLAIMED"
	case StatusSubmitted:
		return "SUBMITTED"
	case StatusPaid:
		return "PAID"
	case StatusClosed:
		return "CLOSED"
	}
	return "UNKNOWN"
}

func bountyLine(b *Bounty) string {
	return "- **#" + strconv.Itoa(b.ID) + " " + b.Title + "** — " +
		fmtGNOT(b.Reward) + " — submit by " + fmtTime(b.Deadline) +
		" — patron `" + string(b.Patron) + "`"
}

// Render is the tavern notice board. Render("") shows the board;
// Render("bounty/<id>") shows one bounty in detail.
func Render(path string) string {
	if strings.HasPrefix(path, "bounty/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "bounty/"))
		if err == nil {
			if b, ok := bounties[id]; ok {
				return renderBounty(b)
			}
		}
		return "# BountyBoard\n\nNo such bounty.\n\n[Back to the board](/r/" + strings.TrimPrefix(realmPath, "gno.land/r/") + ")"
	}
	return renderBoard()
}

func renderBoard() string {
	var sb strings.Builder
	sb.WriteString("# The Bounty Board\n\n")
	sb.WriteString("A notice board in the tavern corner: patrons pin bounties, " +
		"hunters do the work, and the board itself holds the gold in escrow until the job is done.\n\n")
	sb.WriteString("**Escrow held:** " + fmtGNOT(escrowTotal()) +
		" · **Lifetime paid to hunters:** " + fmtGNOT(totalPaid) +
		" · **Bounties posted:** " + strconv.Itoa(nextBounty-1) + "\n\n")

	writeSection := func(title string, keep func(*Bounty) bool) {
		var lines []string
		for id := 1; id < nextBounty; id++ {
			if b := bounties[id]; keep(b) {
				lines = append(lines, bountyLine(b))
			}
		}
		if len(lines) == 0 {
			return
		}
		sb.WriteString("## " + title + "\n\n")
		sb.WriteString(strings.Join(lines, "\n") + "\n\n")
	}

	writeSection("Open bounties — claim one", func(b *Bounty) bool { return b.Status == StatusOpen })
	writeSection("Work in progress", func(b *Bounty) bool {
		return b.Status == StatusClaimed || b.Status == StatusSubmitted
	})
	writeSection("Recently settled", func(b *Bounty) bool {
		return b.Status == StatusPaid || b.Status == StatusClosed
	})

	if len(hunterOrder) > 0 {
		rows := make([]leaderRow, 0, len(hunterOrder))
		for _, a := range hunterOrder {
			rows = append(rows, leaderRow{a, hunters[a]})
		}
		sort.Sort(leaderRows(rows))
		sb.WriteString("## Hunter leaderboard\n\n")
		for i, r := range rows {
			sb.WriteString(strconv.Itoa(i+1) + ". `" + string(r.addr) + "` — " +
				strconv.Itoa(r.stats.Completed) + " completed — " +
				fmtGNOT(r.stats.Earned) + " earned\n")
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## How to use the board\n\n")
	sb.WriteString("From the browser: open this realm's [**actions page**](/r/" +
		strings.TrimPrefix(realmPath, "gno.land/r/") + "$help), connect a wallet (e.g. Adena), " +
		"and call the functions below directly.\n\n")
	sb.WriteString("Post a bounty (send the reward with the call):\n\n")
	sb.WriteString("```\n")
	sb.WriteString("gnokey maketx call -pkgpath " + realmPath + " \\\n")
	sb.WriteString("  -func PostBounty -args \"Fix the tavern roof\" -args \"Shingles leak over the bar.\" -args <unix-deadline> \\\n")
	sb.WriteString("  -send 5000000ugnot -gas-fee 1000000ugnot -gas-wanted 5000000 \\\n")
	sb.WriteString("  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n")
	sb.WriteString("```\n\n")
	sb.WriteString("Then: `ClaimBounty(id)` -> `SubmitWork(id, note)` -> patron calls " +
		"`ApproveBounty(id)`. If the patron goes silent for 3 days after submission, " +
		"the hunter calls `ClaimTimeout(id)` and is paid anyway. A patron can instead " +
		"`RejectSubmission(id, reason)` to send the work back — twice at most, then the " +
		"bounty reopens. A claim with no submission for 48 hours goes stale and anyone " +
		"can reopen the bounty with `ExpireClaim(id)`.\n")
	return sb.String()
}

func renderBounty(b *Bounty) string {
	var sb strings.Builder
	sb.WriteString("# Bounty #" + strconv.Itoa(b.ID) + " — " + b.Title + "\n\n")
	sb.WriteString(b.Description + "\n\n")
	sb.WriteString("- **Status:** " + statusName(b.Status) + "\n")
	sb.WriteString("- **Reward (in escrow):** " + fmtGNOT(b.Reward) + "\n")
	sb.WriteString("- **Patron:** `" + string(b.Patron) + "`\n")
	sb.WriteString("- **Submit work by:** " + fmtTime(b.Deadline) + "\n")
	if b.Hunter != address("") {
		sb.WriteString("- **Hunter:** `" + string(b.Hunter) + "`\n")
	}
	if b.Status == StatusClaimed {
		sb.WriteString("- **Claim goes stale:** " + fmtTime(b.staleAt()) + " (submit before then, or anyone may reopen the bounty)\n")
	}
	if b.LastRejection != "" && b.Status != StatusPaid {
		sb.WriteString("- **Last rejection:** " + b.LastRejection + "\n")
	}
	if b.Status == StatusSubmitted || b.Status == StatusPaid {
		sb.WriteString("- **Submitted work:** " + b.WorkNote + "\n")
		sb.WriteString("- **Patron review until:** " + fmtTime(b.ReviewDeadline) + "\n")
	}
	if b.Status == StatusPaid && b.PaidByTimeout {
		sb.WriteString("- **Settled by:** hunter timeout claim (patron did not review in time)\n")
	}
	return sb.String()
}

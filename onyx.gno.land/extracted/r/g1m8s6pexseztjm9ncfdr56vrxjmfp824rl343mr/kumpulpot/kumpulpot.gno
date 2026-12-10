// Package kumpulpot implements KumpulPot: community group-funding
// escrow pots on Gno.land.
//
// "Kumpul" is Indonesian for "gather together": a pot gathers small
// pledges from many people toward one shared goal — a community
// repair fund, a team gift, a neighbourhood event, a relief drive.
//
// The escrow is all-or-nothing, enforced by the realm itself:
//
//  1. Anyone creates a pot: title, beneficiary, funding goal (ugnot)
//     and a deadline (unix seconds).
//  2. Anyone pledges ugnot into the pot before the deadline. Pledges
//     are capped at the remaining goal; any excess is returned to the
//     pledger in the same transaction, so a pot can never overfill.
//  3. After the deadline, exactly one of two outcomes is possible:
//     - Goal met: the beneficiary claims the full raised amount.
//     - Goal missed: every pledger withdraws their own pledge back
//     (pull-based refunds, so one stuck address can never block
//     anyone else's money).
//
// There is no admin, no fee and no upgrade key: the realm only ever
// holds pledged ugnot, and the rules above are the only way coins
// can leave it.
//
// Storage note: pots live in an append-only slice (pot ID = index+1)
// and each pot keeps its own pledge ledger. This keeps iteration
// deterministic and the package dependency-free; at larger scale the
// same layout maps directly onto avl.Tree indexes keyed by pot ID
// and pledger address.
package kumpulpot

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// denom is the only coin this realm escrows: native GNOT, in ugnot.
const denom = "ugnot"

// Limits keep Render output and per-transaction work bounded.
const (
	maxTitleLen       = 80
	maxDescriptionLen = 500
	maxPotsListed     = 50
	maxLeaderboard    = 10
)

// Pot is one group-funding escrow.
type Pot struct {
	id          int
	title       string
	description string
	creator     address
	beneficiary address
	goal        int64 // ugnot
	raised      int64 // ugnot currently escrowed for this pot
	deadline    int64 // unix seconds; pledges close at this instant
	createdAt   int64 // unix seconds
	claimed     bool  // beneficiary has taken the funds
	cancelled   bool  // creator cancelled before any pledge
	pledges     []pledge
}

// pledge is one pledger's total contribution to a pot. Repeat
// pledges from the same address merge into a single entry.
type pledge struct {
	pledger  address
	amount   int64 // ugnot
	refunded bool
}

var pots []*Pot

// CreatePot opens a new funding pot and returns its ID (starting
// at 1). The creator is the caller; the beneficiary receives the
// funds if the goal is met by the deadline. The deadline must be in
// the future and the goal must be positive.
func CreatePot(cur realm, title, description string, beneficiary address, goalUgnot, deadlineUnix int64) int {
	creator := cur.Previous().Address()

	title = strings.TrimSpace(title)
	require(title != "", "title must not be empty")
	require(len(title) <= maxTitleLen, "title too long")
	require(len(description) <= maxDescriptionLen, "description too long")
	require(beneficiary != address(""), "beneficiary must not be empty")
	require(goalUgnot > 0, "goal must be positive")
	require(deadlineUnix > time.Now().Unix(), "deadline must be in the future")

	pot := &Pot{
		id:          len(pots) + 1,
		title:       title,
		description: description,
		creator:     creator,
		beneficiary: beneficiary,
		goal:        goalUgnot,
		deadline:    deadlineUnix,
		createdAt:   time.Now().Unix(),
	}
	pots = append(pots, pot)

	chain.Emit("PotCreated",
		"pot_id", strconv.Itoa(pot.id),
		"creator", creator.String(),
		"beneficiary", beneficiary.String(),
		"goal_ugnot", strconv.FormatInt(goalUgnot, 10),
		"deadline", strconv.FormatInt(deadlineUnix, 10),
	)
	return pot.id
}

// Pledge escrows ugnot sent with the call into a pot. Only direct
// user calls (gnokey maketx call) are accepted: the coin envelope
// read via unsafe.OriginSend() describes coins that actually landed
// at this realm only for a pure EOA caller. The pledge is capped at
// the pot's remaining goal and any excess is returned immediately.
func Pledge(cur realm, potID int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	pledger := cur.Previous().Address()
	pot := mustGetPot(potID)

	require(!pot.cancelled, "pot is cancelled")
	require(!pot.claimed, "pot is already claimed")
	require(time.Now().Unix() < pot.deadline, "pledging is closed: deadline passed")
	require(pot.raised < pot.goal, "goal already reached")

	amount := sentUgnot()
	require(amount > 0, "pledge must send ugnot")

	// Cap at the remaining goal; refund the excess in this same tx
	// so the pot can never hold more than its goal.
	accepted := amount
	if remaining := pot.goal - pot.raised; accepted > remaining {
		accepted = remaining
	}
	if excess := amount - accepted; excess > 0 {
		sendUgnot(cur, pledger, excess)
	}

	pot.raised += accepted
	merged := false
	for i := range pot.pledges {
		if pot.pledges[i].pledger == pledger {
			pot.pledges[i].amount += accepted
			merged = true
			break
		}
	}
	if !merged {
		pot.pledges = append(pot.pledges, pledge{pledger: pledger, amount: accepted})
	}

	chain.Emit("Pledged",
		"pot_id", strconv.Itoa(pot.id),
		"pledger", pledger.String(),
		"amount_ugnot", strconv.FormatInt(accepted, 10),
		"raised_ugnot", strconv.FormatInt(pot.raised, 10),
	)
}

// Claim pays the full raised amount to the beneficiary. It is only
// possible after the deadline and only when the goal was met.
func Claim(cur realm, potID int) {
	caller := cur.Previous().Address()
	pot := mustGetPot(potID)

	require(caller == pot.beneficiary, "only the beneficiary can claim")
	require(!pot.cancelled, "pot is cancelled")
	require(!pot.claimed, "pot is already claimed")
	require(time.Now().Unix() >= pot.deadline, "too early: deadline not reached")
	require(pot.raised >= pot.goal, "goal was not met: pledgers should refund")

	amount := pot.raised
	pot.claimed = true
	pot.raised = 0
	sendUgnot(cur, pot.beneficiary, amount)

	chain.Emit("Claimed",
		"pot_id", strconv.Itoa(pot.id),
		"beneficiary", pot.beneficiary.String(),
		"amount_ugnot", strconv.FormatInt(amount, 10),
	)
}

// Refund returns the caller's own pledge. It is only possible
// after the deadline and only when the goal was missed. Refunds
// are pull-based: each pledger withdraws independently.
func Refund(cur realm, potID int) {
	caller := cur.Previous().Address()
	pot := mustGetPot(potID)

	require(!pot.cancelled, "pot is cancelled")
	require(!pot.claimed, "pot is already claimed")
	require(time.Now().Unix() >= pot.deadline, "too early: deadline not reached")
	require(pot.raised < pot.goal, "goal was met: beneficiary should claim")

	for i := range pot.pledges {
		if pot.pledges[i].pledger == caller {
			require(!pot.pledges[i].refunded, "already refunded")
			amount := pot.pledges[i].amount
			require(amount > 0, "nothing to refund")
			pot.pledges[i].refunded = true
			pot.pledges[i].amount = 0
			pot.raised -= amount
			sendUgnot(cur, caller, amount)
			chain.Emit("Refunded",
				"pot_id", strconv.Itoa(pot.id),
				"pledger", caller.String(),
				"amount_ugnot", strconv.FormatInt(amount, 10),
			)
			return
		}
	}
	panic("caller has no pledge in this pot")
}

// CancelPot lets the creator close a pot that has received no
// pledges yet. Once money is in, a pot can only settle through
// Claim or Refund — the creator cannot pull it back.
func CancelPot(cur realm, potID int) {
	caller := cur.Previous().Address()
	pot := mustGetPot(potID)

	require(caller == pot.creator, "only the creator can cancel")
	require(!pot.cancelled, "pot is cancelled")
	require(!pot.claimed, "pot is already claimed")
	require(pot.raised == 0, "cannot cancel: pot already has pledges")

	pot.cancelled = true
	chain.Emit("PotCancelled", "pot_id", strconv.Itoa(pot.id))
}

// --- Views (read-only, callable via qeval / gnoweb Actions) ---

// PotCount returns how many pots have ever been created.
func PotCount() int {
	return len(pots)
}

// Status returns the lifecycle state of a pot:
// open, goal-met, claimable, claimed, refundable, refunded or cancelled.
func Status(potID int) string {
	return mustGetPot(potID).status()
}

func (p *Pot) status() string {
	switch {
	case p.cancelled:
		return "cancelled"
	case p.claimed:
		return "claimed"
	case time.Now().Unix() >= p.deadline:
		if p.raised >= p.goal {
			return "claimable"
		}
		if p.raised == 0 && len(p.pledges) > 0 {
			return "refunded"
		}
		return "refundable"
	case p.raised >= p.goal:
		return "goal-met"
	default:
		return "open"
	}
}

// PledgeOf returns an address's current (unrefunded) pledge in a pot.
func PledgeOf(potID int, pledger address) int64 {
	pot := mustGetPot(potID)
	for _, pl := range pot.pledges {
		if pl.pledger == pledger {
			return pl.amount
		}
	}
	return 0
}

// PotInfo returns a one-line machine-readable summary of a pot.
func PotInfo(potID int) string {
	p := mustGetPot(potID)
	return "id=" + strconv.Itoa(p.id) +
		" status=" + p.status() +
		" raised_ugnot=" + strconv.FormatInt(p.raised, 10) +
		" goal_ugnot=" + strconv.FormatInt(p.goal, 10) +
		" deadline=" + strconv.FormatInt(p.deadline, 10) +
		" beneficiary=" + p.beneficiary.String() +
		" pledgers=" + strconv.Itoa(len(p.pledges))
}

// --- Internals ---

func mustGetPot(potID int) *Pot {
	require(potID >= 1 && potID <= len(pots), "unknown pot ID")
	return pots[potID-1]
}

// sentUgnot returns the ugnot amount attached to this call and
// rejects envelopes carrying any other denom, so foreign coins can
// never be trapped in the realm by a pledge.
func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	var amount int64
	for _, coin := range sent {
		require(coin.Denom == denom, "only ugnot pledges are accepted")
		amount += coin.Amount
	}
	return amount
}

// sendUgnot pays ugnot out of the realm's own balance.
func sendUgnot(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}

// formatGNOT renders ugnot as a GNOT decimal string (1 GNOT = 1e6 ugnot).
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fracStr := strconv.FormatInt(frac+1000000, 10)[1:]
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr
}

// progressBar renders a 20-cell markdown progress bar.
func progressBar(raised, goal int64) string {
	if goal <= 0 {
		return ""
	}
	filled := int(raised * 20 / goal)
	if filled > 20 {
		filled = 20
	}
	bar := ""
	for i := 0; i < 20; i++ {
		if i < filled {
			bar += "█"
		} else {
			bar += "░"
		}
	}
	pct := raised * 100 / goal
	return "`" + bar + "` " + strconv.FormatInt(pct, 10) + "%"
}

func deadlineStr(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}

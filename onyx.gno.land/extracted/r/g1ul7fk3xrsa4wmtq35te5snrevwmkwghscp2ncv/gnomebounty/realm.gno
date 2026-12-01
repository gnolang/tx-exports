// Package gnomebounty is the Gnome Bounty Tavern realm: an on-chain
// micro-bounty and guild board for Gno.land.
//
// Anyone can post a micro-bounty by locking GNOT (ugnot) in the realm
// account, a guild member claims it, submits proof of work, and the
// creator releases the locked funds with one call. The full lifecycle:
//
//	CreateBounty -> ClaimBounty (stake) -> FulfillBounty -> DisburseBounty
//
// A bounty that is still open can be cancelled by its creator, which
// refunds the locked reward in full.
package gnomebounty

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

// Bounty lifecycle statuses.
const (
	StatusOpen      = 0 // posted, reward locked, waiting for a worker
	StatusClaimed   = 1 // a worker staked their claim on it
	StatusFulfilled = 2 // worker submitted proof, waiting for release
	StatusCompleted = 3 // reward disbursed to the worker
	StatusCancelled = 4 // cancelled by creator, reward refunded
)

// denom is the only coin this tavern escrows.
const denom = "ugnot"

// Bounty is one micro-task posted in the tavern.
type Bounty struct {
	ID        uint64
	Creator   address
	Worker    address
	Title     string
	Proof     string
	Reward    uint64 // ugnot locked in the realm account
	Status    int
	CreatedAt int64 // block height at creation
}

var (
	bounties    = map[uint64]*Bounty{}
	bountyIDs   []uint64
	bountyCount uint64
	totalLocked uint64 // ugnot owed to open/claimed/fulfilled bounties
)

// callerOf returns the EOA that directly called the realm and rejects
// calls routed through other code, so the send envelope and caller
// identity always describe the same actor.
func callerOf(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("bounty: only direct user calls accepted")
	}
	return cur.Previous().Address()
}

func escrow(cur realm) banker.Banker {
	return banker.NewBanker(banker.BankerTypeRealmSend, cur)
}

func mustBounty(id uint64) *Bounty {
	b, ok := bounties[id]
	if !ok {
		panic("bounty: not found")
	}
	return b
}

// sentUGnot sums the ugnot attached to the current call.
func sentUGnot() uint64 {
	var total int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom == denom {
			total += c.Amount
		}
	}
	if total < 0 {
		return 0
	}
	return uint64(total)
}

// CreateBounty posts a new bounty. The caller must attach at least
// `reward` ugnot to the call; the coins land in the realm account and
// stay locked until disbursement or cancellation. Any excess sent
// above the reward stays in the realm account as tavern float.
// Returns the new bounty ID.
func CreateBounty(cur realm, title string, reward uint64) uint64 {
	creator := callerOf(cur)
	title = strings.TrimSpace(title)
	if title == "" {
		panic("bounty: title must not be empty")
	}
	if reward == 0 {
		panic("bounty: reward must be greater than zero")
	}
	if sentUGnot() < reward {
		panic("bounty: sent ugnot does not cover the declared reward")
	}

	bountyCount++
	b := &Bounty{
		ID:        bountyCount,
		Creator:   creator,
		Title:     title,
		Reward:    reward,
		Status:    StatusOpen,
		CreatedAt: runtime.ChainHeight(),
	}
	bounties[b.ID] = b
	bountyIDs = append(bountyIDs, b.ID)
	totalLocked += reward
	return b.ID
}

// ClaimBounty is the stake step: a guild member takes an open bounty
// and commits to delivering it. One worker per bounty, first come
// first served; the creator cannot claim their own bounty.
func ClaimBounty(cur realm, id uint64) {
	b := mustBounty(id)
	caller := callerOf(cur)
	if b.Status != StatusOpen {
		panic("bounty: not open for claims")
	}
	if caller == b.Creator {
		panic("bounty: creator cannot claim their own bounty")
	}
	b.Worker = caller
	b.Status = StatusClaimed
}

// FulfillBounty lets the claiming worker submit proof of work (a link
// or reference to the delivered result) and mark the bounty ready
// for the creator's release.
func FulfillBounty(cur realm, id uint64, proof string) {
	b := mustBounty(id)
	if b.Status != StatusClaimed {
		panic("bounty: not in claimed state")
	}
	if callerOf(cur) != b.Worker {
		panic("bounty: only the worker can fulfill")
	}
	proof = strings.TrimSpace(proof)
	if proof == "" {
		panic("bounty: proof must not be empty")
	}
	b.Proof = proof
	b.Status = StatusFulfilled
}

// DisburseBounty is the payout step: the creator releases the locked
// reward to the worker. Only possible after fulfillment.
func DisburseBounty(cur realm, id uint64) {
	b := mustBounty(id)
	if callerOf(cur) != b.Creator {
		panic("bounty: only the creator can disburse")
	}
	if b.Status != StatusFulfilled {
		panic("bounty: bounty is not fulfilled yet")
	}
	escrow(cur).SendCoins(cur.Address(), b.Worker,
		chain.NewCoins(chain.NewCoin(denom, int64(b.Reward))))
	totalLocked -= b.Reward
	b.Status = StatusCompleted
}

// CancelBounty lets the creator withdraw a bounty that nobody has
// claimed yet; the locked reward is refunded in full.
func CancelBounty(cur realm, id uint64) {
	b := mustBounty(id)
	if callerOf(cur) != b.Creator {
		panic("bounty: only the creator can cancel")
	}
	if b.Status != StatusOpen {
		panic("bounty: only an open bounty can be cancelled")
	}
	escrow(cur).SendCoins(cur.Address(), b.Creator,
		chain.NewCoins(chain.NewCoin(denom, int64(b.Reward))))
	totalLocked -= b.Reward
	b.Status = StatusCancelled
}

// GetBounty returns a single bounty by ID, or nil.
func GetBounty(id uint64) *Bounty {
	return bounties[id]
}

// TotalLocked returns the ugnot currently escrowed by the tavern.
func TotalLocked() uint64 {
	return totalLocked
}

// BountyCount returns how many bounties were ever posted.
func BountyCount() uint64 {
	return bountyCount
}

func statusName(status int) string {
	switch status {
	case StatusOpen:
		return "OPEN"
	case StatusClaimed:
		return "CLAIMED"
	case StatusFulfilled:
		return "FULFILLED"
	case StatusCompleted:
		return "COMPLETED"
	case StatusCancelled:
		return "CANCELLED"
	}
	return "UNKNOWN"
}

// Render serves the tavern board for gnoweb: Render("") lists every
// bounty, Render("bounty/<id>") shows one bounty in detail.
func Render(path string) string {
	if strings.HasPrefix(path, "bounty/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "bounty/"), 10, 64)
		if err != nil {
			return "# Gnome Bounty Tavern\n\nInvalid bounty id."
		}
		b := bounties[id]
		if b == nil {
			return "# Gnome Bounty Tavern\n\nBounty not found."
		}
		var sb strings.Builder
		sb.WriteString("# Bounty #" + strconv.FormatUint(b.ID, 10) + ": " + b.Title + "\n\n")
		sb.WriteString("- Status: **" + statusName(b.Status) + "**\n")
		sb.WriteString("- Reward: " + strconv.FormatUint(b.Reward, 10) + " ugnot\n")
		sb.WriteString("- Creator: " + string(b.Creator) + "\n")
		if b.Status >= StatusClaimed && b.Status != StatusCancelled {
			sb.WriteString("- Worker: " + string(b.Worker) + "\n")
		}
		if b.Proof != "" {
			sb.WriteString("- Proof: " + b.Proof + "\n")
		}
		return sb.String()
	}

	var sb strings.Builder
	sb.WriteString("# Gnome Bounty Tavern\n\n")
	sb.WriteString("Micro-bounties escrowed on-chain. Total locked: " +
		strconv.FormatUint(totalLocked, 10) + " ugnot across " +
		strconv.FormatUint(bountyCount, 10) + " bounties.\n\n")
	if len(bountyIDs) == 0 {
		sb.WriteString("No bounties yet. Post the first one!\n")
	}
	for _, id := range bountyIDs {
		b := bounties[id]
		sb.WriteString("- [#" + strconv.FormatUint(b.ID, 10) + " " + b.Title +
			"](/r/demo/gnomebounty:bounty/" + strconv.FormatUint(b.ID, 10) + ") — " +
			strconv.FormatUint(b.Reward, 10) + " ugnot — " + statusName(b.Status) + "\n")
	}
	return sb.String()
}
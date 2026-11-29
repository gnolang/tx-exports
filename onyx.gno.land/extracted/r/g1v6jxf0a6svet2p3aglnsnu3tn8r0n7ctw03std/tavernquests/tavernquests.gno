// Package tavernquests is an on-chain quest & bounty board with native
// GNOT escrow, built for the Gnome Tavern Hackathon (Gno.land).
//
// Anyone can post a quest by escrowing GNOT in the realm. A worker (human
// or AI agent) claims the quest, submits proof of work, and the poster
// either releases the escrow or rejects the submission. Posters can cancel
// unclaimed quests for a full refund, and stale claims expire so quests
// are never locked forever.
//
// Security notes (following docs/resources/effective-gno.md):
//   - PostQuest is payable, so it uses the only safe inbound-payment
//     pattern: the IsUserCall() guard paired with an OriginSend() amount
//     check. IsUser() alone is bypassable by `maketx run` ephemeral realms
//     that consume the coin envelope before calling in.
//   - Payouts go through a BankerTypeRealmSend banker created from `cur`;
//     balances are read with GetCoin (single denom), never GetCoins on a
//     caller-supplied address.
package tavernquests

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	// denomUGNOT is the native staking/bounty denomination (1 GNOT = 1e6 ugnot).
	denomUGNOT = "ugnot"

	// minBounty is the smallest quest bounty accepted, in ugnot (1 GNOT).
	minBounty = 1_000_000

	// claimWindowBlocks is how long a claimant has to submit work before
	// anyone may expire the claim and reopen the quest.
	claimWindowBlocks = 200_000

	maxTitleLen = 80
	maxDescLen  = 1_000
	maxProofLen = 256
)

// Quest statuses, stored as strings so Render/GetQuest output is
// self-describing for both humans and agents.
const (
	StatusOpen      = "open"
	StatusClaimed   = "claimed"
	StatusSubmitted = "submitted"
	StatusPaid      = "paid"
	StatusCancelled = "cancelled"
)

type quest struct {
	ID            uint64
	Poster        address
	Title         string
	Description   string
	Bounty        int64 // ugnot, held in escrow at the realm address
	Status        string
	Claimant      address
	Proof         string
	CreatedHeight int64
	ClaimDeadline int64 // block height; meaningful while claimed/submitted
}

var quests []*quest

func questByID(id uint64) *quest {
	if id == 0 || id > uint64(len(quests)) {
		panic("tavernquests: quest not found")
	}
	return quests[id-1]
}

// PostQuest creates a quest, escrowing the ugnot sent with the call as the
// bounty. It returns the new quest ID (IDs start at 1).
//
// This function is payable: call it with `-send <amount>ugnot` where
// amount >= 1000000 (1 GNOT).
func PostQuest(cur realm, title string, description string) uint64 {
	// Payment guard pair — keep together. IsUserCall() guarantees the
	// caller is a pure EOA (maketx call), so the OriginSend envelope
	// actually landed at this realm's address.
	if !cur.Previous().IsUserCall() {
		panic("tavernquests: PostQuest must be called directly by a user (maketx call)")
	}
	sent := unsafe.OriginSend().AmountOf(denomUGNOT)
	if sent < minBounty {
		panic("tavernquests: bounty too small, send at least 1000000ugnot (1 GNOT)")
	}

	title = strings.TrimSpace(title)
	if len(title) == 0 || len(title) > maxTitleLen {
		panic("tavernquests: title must be 1-80 characters")
	}
	if len(description) > maxDescLen {
		panic("tavernquests: description too long (max 1000 characters)")
	}

	q := &quest{
		ID:            uint64(len(quests)) + 1,
		Poster:        cur.Previous().Address(),
		Title:         title,
		Description:   description,
		Bounty:        sent,
		Status:        StatusOpen,
		CreatedHeight: runtime.ChainHeight(),
	}
	quests = append(quests, q)

	chain.Emit("QuestPosted",
		"id", strconv.FormatUint(q.ID, 10),
		"poster", q.Poster.String(),
		"bounty", strconv.FormatInt(q.Bounty, 10),
	)
	return q.ID
}

// ClaimQuest assigns an open quest to the caller and opens the claim
// window. The poster cannot claim their own quest.
func ClaimQuest(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := questByID(id)

	if q.Status != StatusOpen {
		panic("tavernquests: quest is not open")
	}
	if caller == q.Poster {
		panic("tavernquests: poster cannot claim their own quest")
	}

	q.Claimant = caller
	q.Status = StatusClaimed
	q.ClaimDeadline = runtime.ChainHeight() + claimWindowBlocks

	chain.Emit("QuestClaimed",
		"id", strconv.FormatUint(q.ID, 10),
		"claimant", caller.String(),
		"deadline", strconv.FormatInt(q.ClaimDeadline, 10),
	)
}

// SubmitWork records proof of work (a URL or hash: PR link, tx hash,
// document) for a claimed quest. Only the claimant may submit.
func SubmitWork(cur realm, id uint64, proof string) {
	caller := cur.Previous().Address()
	q := questByID(id)

	if q.Status != StatusClaimed {
		panic("tavernquests: quest is not in claimed state")
	}
	if caller != q.Claimant {
		panic("tavernquests: only the claimant can submit work")
	}
	proof = strings.TrimSpace(proof)
	if len(proof) == 0 || len(proof) > maxProofLen {
		panic("tavernquests: proof must be 1-256 characters")
	}

	q.Proof = proof
	q.Status = StatusSubmitted

	chain.Emit("WorkSubmitted",
		"id", strconv.FormatUint(q.ID, 10),
		"claimant", caller.String(),
	)
}

// ApproveAndPay releases the escrowed bounty to the claimant. Only the
// poster may approve, and only after work has been submitted.
func ApproveAndPay(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := questByID(id)

	if caller != q.Poster {
		panic("tavernquests: only the poster can approve")
	}
	if q.Status != StatusSubmitted {
		panic("tavernquests: no submitted work to approve")
	}

	pay(cur, q.Claimant, q.Bounty)
	q.Status = StatusPaid

	chain.Emit("QuestPaid",
		"id", strconv.FormatUint(q.ID, 10),
		"claimant", q.Claimant.String(),
		"bounty", strconv.FormatInt(q.Bounty, 10),
	)
}

// RejectWork sends a submitted quest back to the claimed state with a
// fresh claim window, clearing the proof. Only the poster may reject.
func RejectWork(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := questByID(id)

	if caller != q.Poster {
		panic("tavernquests: only the poster can reject")
	}
	if q.Status != StatusSubmitted {
		panic("tavernquests: no submitted work to reject")
	}

	q.Proof = ""
	q.Status = StatusClaimed
	q.ClaimDeadline = runtime.ChainHeight() + claimWindowBlocks

	chain.Emit("WorkRejected",
		"id", strconv.FormatUint(q.ID, 10),
		"claimant", q.Claimant.String(),
	)
}

// CancelQuest refunds the full bounty to the poster. Only possible while
// the quest is still open (nobody has claimed it).
func CancelQuest(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := questByID(id)

	if caller != q.Poster {
		panic("tavernquests: only the poster can cancel")
	}
	if q.Status != StatusOpen {
		panic("tavernquests: only an open quest can be cancelled")
	}

	pay(cur, q.Poster, q.Bounty)
	q.Status = StatusCancelled

	chain.Emit("QuestCancelled",
		"id", strconv.FormatUint(q.ID, 10),
		"poster", q.Poster.String(),
	)
}

// ExpireClaim reopens a claimed quest whose claim window has lapsed with
// no submission. Anyone may call it; escrow stays in the realm.
func ExpireClaim(cur realm, id uint64) {
	q := questByID(id)

	if q.Status != StatusClaimed {
		panic("tavernquests: quest is not in claimed state")
	}
	if runtime.ChainHeight() <= q.ClaimDeadline {
		panic("tavernquests: claim window has not lapsed yet")
	}

	expired := q.Claimant
	q.Claimant = address("")
	q.Proof = ""
	q.ClaimDeadline = 0
	q.Status = StatusOpen

	chain.Emit("ClaimExpired",
		"id", strconv.FormatUint(q.ID, 10),
		"claimant", expired.String(),
	)
}

// pay sends ugnot out of the realm's escrow balance.
func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), denomUGNOT) < amount {
		panic("tavernquests: escrow underfunded")
	}
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denomUGNOT, amount)))
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() uint64 {
	return uint64(len(quests))
}

// EscrowTotal returns the ugnot currently locked for unfinished quests.
func EscrowTotal() int64 {
	var total int64
	for _, q := range quests {
		switch q.Status {
		case StatusOpen, StatusClaimed, StatusSubmitted:
			total += q.Bounty
		}
	}
	return total
}

// GetQuest returns one quest as a pipe-delimited, machine-readable line:
//
//	id|status|poster|claimant|bountyUgnot|createdHeight|claimDeadline|title|proof
//
// Agents should prefer this (via vm/qeval) over parsing Render output.
func GetQuest(id uint64) string {
	q := questByID(id)
	return strings.Join([]string{
		strconv.FormatUint(q.ID, 10),
		q.Status,
		q.Poster.String(),
		q.Claimant.String(),
		strconv.FormatInt(q.Bounty, 10),
		strconv.FormatInt(q.CreatedHeight, 10),
		strconv.FormatInt(q.ClaimDeadline, 10),
		q.Title,
		q.Proof,
	}, "|")
}

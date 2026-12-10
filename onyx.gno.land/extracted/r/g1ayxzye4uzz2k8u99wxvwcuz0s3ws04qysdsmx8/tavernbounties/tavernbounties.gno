// Package tavernbounties is a bounty board with real escrow.
//
// Anyone can post a small job and lock its reward (ugnot) in this realm.
// A hunter claims the job, submits proof, and the poster releases the
// reward — the realm pays the hunter automatically from escrow. The
// poster can cancel an unclaimed bounty and get a full refund. If the
// poster goes silent after proof is submitted, the hunter can claim the
// reward through a block-height timeout.
//
// Flow:
//
//	PostBounty (poster sends reward ugnot) -> Open
//	ClaimBounty (hunter)                   -> Claimed
//	SubmitProof (hunter, before deadline)  -> ProofSubmitted
//	ReleaseBounty (poster)                 -> Done (hunter paid)
//	CancelBounty (poster, only while Open) -> Cancelled (poster refunded)
//	ClaimTimeout (hunter, only after the deadline, only with proof)
//	                                       -> Done (hunter paid)
//
// Security notes:
//   - PostBounty only accepts direct user calls (cur.Previous().IsUserCall),
//     so no intermediate realm can consume the payment envelope.
//   - The reward is verified twice: the send envelope must equal the
//     reward exactly, and the realm's actual ugnot balance must cover
//     all locked escrow after the post. A shortfall panics and reverts.
//   - Payouts move coins only from this realm's own balance, only to the
//     recorded hunter (release/timeout) or poster (cancel).
package tavernbounties

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

// Bounty statuses.
const (
	StatusOpen           = 0
	StatusClaimed        = 1
	StatusProofSubmitted = 2
	StatusDone           = 3
	StatusCancelled      = 4
)

// RewardDenom is the only coin the board accepts as escrow.
const RewardDenom = "ugnot"

// Bounty is one job on the board. Reward is the ugnot amount locked in
// this realm's escrow until the bounty is done, cancelled, or times out.
type Bounty struct {
	ID          uint64
	Poster      address
	Hunter      address
	Title       string
	Description string
	Reward      int64
	Deadline    int64 // block height by which proof must be submitted
	Status      int
	Proof       string
}

// BoardStats summarises the board for the Render page.
type BoardStats struct {
	Total     uint64
	Open      uint64
	Claimed   uint64
	Done      uint64
	Cancelled uint64
	Locked    int64 // ugnot currently held in escrow
}

var (
	bounties map[uint64]*Bounty
	nextID   uint64
)

func init() {
	bounties = make(map[uint64]*Bounty)
	nextID = 1
}

// PostBounty posts a new job and locks its reward in escrow. The caller
// must be a direct user call and must send exactly reward ugnot with
// this call. Returns the bounty ID.
func PostBounty(cur realm, title, description string, reward int64, deadlineBlocks int64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls accepted")
	}
	if title == "" {
		panic("title is required")
	}
	if reward <= 0 {
		panic("reward must be positive")
	}
	if deadlineBlocks <= 0 {
		panic("deadline must be positive")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != RewardDenom || sent[0].Amount != reward {
		panic("must send exactly the reward in ugnot with this call")
	}
	id := nextID
	nextID++
	bounties[id] = &Bounty{
		ID:          id,
		Poster:      cur.Previous().Address(),
		Title:       title,
		Description: description,
		Reward:      reward,
		Deadline:    runtime.ChainHeight() + deadlineBlocks,
		Status:      StatusOpen,
	}
	// Defense in depth: the realm must actually hold every locked reward.
	// If the envelope was consumed before reaching us, this panics and
	// the whole transaction reverts.
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if banker_.GetCoin(cur.Address(), RewardDenom) < lockedTotal() {
		panic("escrow underfunded")
	}
	return id
}

// ClaimBounty lets a hunter (anyone except the poster) claim an open bounty.
func ClaimBounty(cur realm, id uint64) {
	b := mustBounty(id)
	if b.Status != StatusOpen {
		panic("bounty is not open")
	}
	caller := cur.Previous().Address()
	if caller == b.Poster {
		panic("poster cannot claim own bounty")
	}
	b.Hunter = caller
	b.Status = StatusClaimed
}

// SubmitProof lets the hunter submit proof of work. Must happen before the
// deadline block height.
func SubmitProof(cur realm, id uint64, proof string) {
	b := mustBounty(id)
	if b.Status != StatusClaimed {
		panic("bounty is not claimed")
	}
	if cur.Previous().Address() != b.Hunter {
		panic("only the hunter can submit proof")
	}
	if proof == "" {
		panic("proof is required")
	}
	if runtime.ChainHeight() > b.Deadline {
		panic("deadline passed")
	}
	b.Proof = proof
	b.Status = StatusProofSubmitted
}

// ReleaseBounty lets the poster accept the proof and pay the hunter.
// The reward is sent from this realm's escrow to the hunter.
func ReleaseBounty(cur realm, id uint64) {
	b := mustBounty(id)
	if b.Status != StatusProofSubmitted {
		panic("no proof submitted")
	}
	if cur.Previous().Address() != b.Poster {
		panic("only the poster can release")
	}
	payOut(cur, b.Hunter, b.Reward)
	b.Status = StatusDone
}

// CancelBounty lets the poster cancel an unclaimed bounty and get a full
// refund of the locked reward.
func CancelBounty(cur realm, id uint64) {
	b := mustBounty(id)
	if b.Status != StatusOpen {
		panic("only an open bounty can be cancelled")
	}
	if cur.Previous().Address() != b.Poster {
		panic("only the poster can cancel")
	}
	payOut(cur, b.Poster, b.Reward)
	b.Status = StatusCancelled
}

// ClaimTimeout lets the hunter claim the reward when the poster stays
// silent after proof was submitted: the deadline block height has passed
// and the poster never released. This prevents a poster from locking a
// hunter's work forever by simply not answering.
func ClaimTimeout(cur realm, id uint64) {
	b := mustBounty(id)
	if b.Status != StatusProofSubmitted {
		panic("no proof submitted")
	}
	if cur.Previous().Address() != b.Hunter {
		panic("only the hunter can claim the timeout")
	}
	if runtime.ChainHeight() <= b.Deadline {
		panic("deadline has not passed yet")
	}
	payOut(cur, b.Hunter, b.Reward)
	b.Status = StatusDone
}

// GetBounty returns a copy of one bounty. Panics if it does not exist.
func GetBounty(cur realm, id uint64) Bounty {
	return *mustBounty(id)
}

// ListBounties returns all bounties in ID order (oldest first).
func ListBounties(cur realm) []Bounty {
	return listBounties()
}

// Stats returns the board counters and the ugnot currently held in escrow.
func Stats(cur realm) BoardStats {
	return boardStats()
}

// StatusName renders a status code as a short human word.
func StatusName(status int) string {
	switch status {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusProofSubmitted:
		return "proof submitted"
	case StatusDone:
		return "done"
	case StatusCancelled:
		return "cancelled"
	default:
		return "unknown"
	}
}

func mustBounty(id uint64) *Bounty {
	b, ok := bounties[id]
	if !ok {
		panic("bounty not found")
	}
	return b
}

func listBounties() []Bounty {
	out := make([]Bounty, 0, len(bounties))
	for id := uint64(1); id < nextID; id++ {
		if b, ok := bounties[id]; ok {
			out = append(out, *b)
		}
	}
	return out
}

func boardStats() BoardStats {
	s := BoardStats{Total: uint64(len(bounties))}
	for _, b := range bounties {
		switch b.Status {
		case StatusOpen:
			s.Open++
			s.Locked += b.Reward
		case StatusClaimed, StatusProofSubmitted:
			s.Claimed++
			s.Locked += b.Reward
		case StatusDone:
			s.Done++
		case StatusCancelled:
			s.Cancelled++
		}
	}
	return s
}

// lockedTotal is the ugnot that must currently sit in escrow: the rewards
// of every bounty that is open, claimed, or awaiting review.
func lockedTotal() int64 {
	var total int64
	for _, b := range bounties {
		if b.Status == StatusOpen || b.Status == StatusClaimed || b.Status == StatusProofSubmitted {
			total += b.Reward
		}
	}
	return total
}

// payOut sends amount ugnot from this realm's escrow to `to`.
// SendCoins panics on failure (for example insufficient balance).
func payOut(cur realm, to address, amount int64) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(RewardDenom, amount)})
}

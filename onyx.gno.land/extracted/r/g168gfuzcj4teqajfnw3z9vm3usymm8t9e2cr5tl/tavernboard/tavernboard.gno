// Package tavernboard is a tavern notice-board: anyone can post a task with
// a GNOT reward held in escrow, hunters submit proof-of-work claims, and
// the poster releases the escrow to the winning hunter.
//
// One realm file, no oracle, no randomness, no external dependency.
// Money: only "ugnot" (1 GNOT = 1_000_000 ugnot). Rewards are escrowed in
// the realm and can only leave via ApproveClaim (to the hunter) or
// CancelBounty (refund to the poster).
//
// Deploy path: gno.land/r/<deployer-g1-address>/tavernboard (Onyx testnet).
package tavernboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
)

const (
	// Denom is the only coin this board accepts or pays.
	Denom = "ugnot"
	// MinReward is the smallest escrowed reward: 0.1 GNOT.
	MinReward = 100_000
	// MaxTitleLen / MaxDescLen / MaxProofLen / MaxNoteLen bound stored text.
	MaxTitleLen = 100
	MaxDescLen  = 1000
	MaxProofLen = 280
	MaxNoteLen  = 280
	// MaxRows caps how many bounties one Render page lists.
	MaxRows = 20
)

const (
	StatusOpen      = "open"
	StatusPaid      = "paid"
	StatusCancelled = "cancelled"

	ClaimPending  = "pending"
	ClaimApproved = "approved"
	ClaimRejected = "rejected"
)

// Bounty is one posted task with its reward locked in the realm.
type Bounty struct {
	ID          int64
	Poster      address
	Title       string
	Description string
	Reward      int64 // ugnot escrowed in the realm
	Status      string
}

// Claim is one hunter's proof-of-work submission for a bounty.
type Claim struct {
	ID       int64
	BountyID int64
	Hunter   address
	Proof    string
	Note     string
	Status   string
}

var bounties []Bounty
var claims []Claim
var nextBountyID int64
var nextClaimID int64

func findBounty(id int64) *Bounty {
	for i := range bounties {
		if bounties[i].ID == id {
			return &bounties[i]
		}
	}
	panic("bounty not found")
}

func findClaim(id int64) *Claim {
	for i := range claims {
		if claims[i].ID == id {
			return &claims[i]
		}
	}
	panic("claim not found")
}

// assertUserCall rejects non-EOA callers. A `maketx run` ephemeral realm
// or an intermediate code realm could otherwise consume the call envelope
// and spend pre-existing realm balance, so every state-changing function
// requires a direct user call. (Same guard as gno.land/r/demo/disperse.)
func assertUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
}

// PostBounty posts a task and locks the reward sent with the call in
// escrow. The reward is the ugnot sent with the transaction; it must be
// at least MinReward. Returns the bounty id.
func PostBounty(cur realm, title, description string) int64 {
	assertUserCall(cur)
	if len(title) == 0 || len(title) > MaxTitleLen {
		panic("title must be 1-100 chars")
	}
	if len(description) > MaxDescLen {
		panic("description must be at most 1000 chars")
	}
	sent := unsafe.OriginSend()
	reward := sent.AmountOf(Denom)
	if reward < MinReward {
		panic("reward must be at least 0.1 GNOT (100000 ugnot)")
	}
	poster := cur.Previous().Address()
	id := nextBountyID
	nextBountyID++
	bounties = append(bounties, Bounty{
		ID:          id,
		Poster:      poster,
		Title:       title,
		Description: description,
		Reward:      reward,
		Status:      StatusOpen,
	})
	chain.Emit("BountyPosted", "id", strconv.FormatInt(id, 10), "poster", string(poster), "reward", strconv.FormatInt(reward, 10))
	return id
}

// SubmitClaim submits proof-of-work for an open bounty. The poster cannot
// claim their own bounty. Returns the claim id.
func SubmitClaim(cur realm, bountyID int64, proof, note string) int64 {
	assertUserCall(cur)
	b := findBounty(bountyID)
	if b.Status != StatusOpen {
		panic("bounty is not open")
	}
	if len(proof) == 0 || len(proof) > MaxProofLen {
		panic("proof must be 1-280 chars")
	}
	if len(note) > MaxNoteLen {
		panic("note must be at most 280 chars")
	}
	hunter := cur.Previous().Address()
	if hunter == b.Poster {
		panic("poster cannot claim own bounty")
	}
	id := nextClaimID
	nextClaimID++
	claims = append(claims, Claim{
		ID:       id,
		BountyID: bountyID,
		Hunter:   hunter,
		Proof:    proof,
		Note:     note,
		Status:   ClaimPending,
	})
	chain.Emit("ClaimSubmitted", "id", strconv.FormatInt(id, 10), "bounty", strconv.FormatInt(bountyID, 10), "hunter", string(hunter))
	return id
}

// ApproveClaim pays the escrowed reward to the hunter of a pending claim.
// Only the poster can approve, only while the bounty is open. Other
// pending claims on the same bounty are rejected.
func ApproveClaim(cur realm, bountyID, claimID int64) {
	assertUserCall(cur)
	b := findBounty(bountyID)
	if b.Status != StatusOpen {
		panic("bounty is not open")
	}
	caller := cur.Previous().Address()
	if caller != b.Poster {
		panic("only the poster can approve")
	}
	c := findClaim(claimID)
	if c.BountyID != bountyID {
		panic("claim does not belong to this bounty")
	}
	if c.Status != ClaimPending {
		panic("claim is not pending")
	}
	realmAddr := cur.Address()
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if bk.GetCoin(realmAddr, Denom) < b.Reward {
		panic("escrow shortfall")
	}
	bk.SendCoins(realmAddr, c.Hunter, chain.NewCoins(chain.NewCoin(Denom, b.Reward)))
	c.Status = ClaimApproved
	b.Status = StatusPaid
	for i := range claims {
		if claims[i].BountyID == bountyID && claims[i].Status == ClaimPending {
			claims[i].Status = ClaimRejected
		}
	}
	chain.Emit("ClaimApproved", "bounty", strconv.FormatInt(bountyID, 10), "claim", strconv.FormatInt(claimID, 10), "hunter", string(c.Hunter), "reward", strconv.FormatInt(b.Reward, 10))
}

// RejectClaim rejects one pending claim. Only the poster, only while the
// bounty is open. The escrow stays locked until approve or cancel.
func RejectClaim(cur realm, bountyID, claimID int64) {
	assertUserCall(cur)
	b := findBounty(bountyID)
	if b.Status != StatusOpen {
		panic("bounty is not open")
	}
	if cur.Previous().Address() != b.Poster {
		panic("only the poster can reject")
	}
	c := findClaim(claimID)
	if c.BountyID != bountyID {
		panic("claim does not belong to this bounty")
	}
	if c.Status != ClaimPending {
		panic("claim is not pending")
	}
	c.Status = ClaimRejected
	chain.Emit("ClaimRejected", "bounty", strconv.FormatInt(bountyID, 10), "claim", strconv.FormatInt(claimID, 10))
}

// CancelBounty refunds the escrowed reward to the poster and closes the
// bounty. Only the poster, only while the bounty is open.
func CancelBounty(cur realm, bountyID int64) {
	assertUserCall(cur)
	b := findBounty(bountyID)
	if b.Status != StatusOpen {
		panic("bounty is not open")
	}
	if cur.Previous().Address() != b.Poster {
		panic("only the poster can cancel")
	}
	realmAddr := cur.Address()
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if bk.GetCoin(realmAddr, Denom) < b.Reward {
		panic("escrow shortfall")
	}
	bk.SendCoins(realmAddr, b.Poster, chain.NewCoins(chain.NewCoin(Denom, b.Reward)))
	b.Status = StatusCancelled
	chain.Emit("BountyCancelled", "bounty", strconv.FormatInt(bountyID, 10), "poster", string(b.Poster), "refund", strconv.FormatInt(b.Reward, 10))
}

// ---- read-only views (callable via vm/qeval) ----

func BountyCount() int64  { return int64(len(bounties)) }
func ClaimCount() int64   { return int64(len(claims)) }
func NextBountyID() int64 { return nextBountyID }
func NextClaimID() int64  { return nextClaimID }

func BountyStatus(id int64) string { return findBounty(id).Status }
func BountyReward(id int64) int64  { return findBounty(id).Reward }
func BountyPoster(id int64) string { return string(findBounty(id).Poster) }
func ClaimStatus(id int64) string  { return findClaim(id).Status }

// EscrowBalance is the ugnot currently held at the realm address.
func EscrowBalance() int64 {
	bk := banker.NewReadonlyBanker()
	return bk.GetCoin(unsafe.CurrentRealm().Address(), Denom)
}

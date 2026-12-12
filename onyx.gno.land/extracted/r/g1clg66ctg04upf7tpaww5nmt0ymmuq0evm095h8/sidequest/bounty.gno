// Package bounty is a small on-chain bounty board for Gno.land.
//
// Anyone can post a bounty by attaching the reward; anyone can claim it by
// submitting a short deliverable note and a hash of what they delivered; the
// poster (or a reviewer named when the bounty was posted) accepts one claim and
// pays that worker in the same transaction. Nothing sits in the realm once a
// bounty is closed: it is paid or refunded by the call that changes its state.
package sidequest

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	// Denom is the only coin this realm escrows.
	Denom = "ugnot"

	MaxTitleLen  = 90
	MaxNoteLen   = 160
	MaxMemoLen   = 200
	MaxBounties  = 300
	MaxClaims    = 12 // per bounty; keeps one render bounded

	Open      = "open"
	Awarded   = "awarded"
	Cancelled = "cancelled"
)

type Claim struct {
	Worker   address
	Note     string
	Hash     string // sha256 of the deliverable, hex, as the worker reports it
	At       time.Time
}

type Bounty struct {
	ID       int
	Poster   address
	Reviewer address
	Title    string
	Memo     string
	Amount   int64
	State    string
	Claims   []*Claim
	OpenedAt time.Time
	ClosedAt time.Time
	Awarded  address
	Reason   string // why it was cancelled, or the reviewer's acceptance note
}

var bounties []*Bounty

// assertUserCall rejects a call that did not come straight from a user account.
// Without it an intermediary realm could act with its own identity.
func assertUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("invalid non-user call")
	}
}

// Post creates an open bounty and locks the reward attached to the call. The
// reviewer may be the poster; naming someone else lets a maintainer judge work
// the poster cannot assess. It returns the bounty id.
func Post(cur realm, title string, memo string, reviewer string) int {
	assertUserCall(cur)

	poster := cur.Previous().Address()
	amount := unsafe.OriginSend().AmountOf(Denom)
	titleText, memoText, reviewerAddr := checkPost(title, memo, reviewer, poster, amount, len(bounties))

	id := len(bounties) + 1
	bounties = append(bounties, &Bounty{
		ID:       id,
		Poster:   poster,
		Reviewer: reviewerAddr,
		Title:    titleText,
		Memo:     memoText,
		Amount:   amount,
		State:    Open,
		OpenedAt: time.Now(),
	})
	return id
}

// Claim records a worker's submission: what was delivered and the hash of the
// deliverable, off chain. A claim does not move money; it is a record the
// reviewer can point at when the bounty is awarded.
func ClaimBounty(cur realm, id int, hash string, note string) int {
	assertUserCall(cur)

	b := getBounty(id)
	worker := cur.Previous().Address()
	cleanHash, cleanNote := checkClaim(b, worker, hash, note, len(b.Claims))

	b.Claims = append(b.Claims, &Claim{Worker: worker, Note: cleanNote, Hash: cleanHash, At: time.Now()})
	return len(b.Claims)
}

// Award pays the claim at index n (1-based) and closes the bounty. Only the
// reviewer named at posting, or the poster, can call it.
func Award(cur realm, id int, claimIndex int, note string) {
	assertUserCall(cur)

	b := getBounty(id)
	caller := cur.Previous().Address()
	cleanNote := checkAward(b, caller, claimIndex)

	worker := b.Claims[claimIndex-1].Worker
	pay(cur, worker, b.Amount)
	closeBounty(b, Awarded, caller, worker, cleanNote)
}

// Cancel returns the reward to the poster and closes the bounty. The poster can
// do it while no claim is accepted; the reviewer can do it at any time, which is
// the escape hatch when the poster disappears.
func Cancel(cur realm, id int, reason string) {
	assertUserCall(cur)

	b := getBounty(id)
	caller := cur.Previous().Address()
	clean := checkCancel(b, caller, reason)

	pay(cur, b.Poster, b.Amount)
	closeBounty(b, Cancelled, caller, b.Poster, clean)
}

func checkPost(title string, memo string, reviewer string, poster address, amount int64, soFar int) (string, string, address) {
	cleanTitle := line(title, MaxTitleLen)
	if cleanTitle == "" {
		panic("say what the bounty is for")
	}
	reviewerAddr := poster
	if strings.TrimSpace(reviewer) != "" {
		reviewerAddr = parseAddress(reviewer, "reviewer")
	}
	if soFar >= MaxBounties {
		panic("this board holds too many bounties")
	}
	if amount <= 0 {
		panic("attach the reward you want to pay")
	}
	return cleanTitle, line(memo, MaxMemoLen), reviewerAddr
}

func checkClaim(b *Bounty, worker address, hash string, note string, soFar int) (string, string) {
	if b.State != Open {
		panic("this bounty is " + b.State)
	}
	if soFar >= MaxClaims {
		panic("this bounty already has too many claims")
	}
	cleanHash := strings.TrimSpace(hash)
	if len(cleanHash) < 16 || len(cleanHash) > 64 {
		panic("give the deliverable hash (16 to 64 characters)")
	}
	for _, c := range cleanHash {
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
			panic("the deliverable hash must be hex")
		}
	}
	cleanNote := line(note, MaxNoteLen)
	if cleanNote == "" {
		panic("say what you delivered")
	}
	return cleanHash, cleanNote
}

func checkAward(b *Bounty, caller address, claimIndex int) string {
	if caller != b.Reviewer && caller != b.Poster {
		panic("only the poster or the reviewer can award")
	}
	if b.State != Open {
		panic("bounty is " + b.State)
	}
	if claimIndex < 1 || claimIndex > len(b.Claims) {
		panic("no such claim")
	}
	return "awarded to claim " + strconv.Itoa(claimIndex)
}

func checkCancel(b *Bounty, caller address, reason string) string {
	if caller != b.Poster && caller != b.Reviewer {
		panic("only the poster or the reviewer can cancel")
	}
	if b.State != Open {
		panic("bounty is " + b.State)
	}
	if caller == b.Poster && b.Reviewer != b.Poster && len(b.Claims) > 0 {
		panic("a claim exists: the reviewer decides, not the poster")
	}
	clean := line(reason, MaxNoteLen)
	if clean == "" {
		panic("say why the bounty is cancelled")
	}
	return clean
}

func getBounty(id int) *Bounty {
	if id < 1 || id > len(bounties) {
		panic("no such bounty")
	}
	return bounties[id-1]
}

func closeBounty(b *Bounty, state string, by address, paid address, note string) {
	b.State = state
	b.ClosedAt = time.Now()
	b.Awarded = paid
	b.Reason = note
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		to,
		chain.Coins{chain.NewCoin(Denom, amount)},
	)
}

func parseAddress(s string, role string) address {
	s = strings.TrimSpace(s)
	if s == "" {
		panic(role + " is required")
	}
	a := address(s)
	if !a.IsValid() {
		panic(role + " is not a g1 address")
	}
	return a
}

func line(s string, max int) string {
	s = strings.Join(strings.Fields(s), " ")
	if len(s) > max {
		s = s[:max]
	}
	return s
}

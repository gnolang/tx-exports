// Package council is a treasury governance realm for the Gnome Tavern.
//
// Anyone can put GNOT into the council treasury. Members stake GNOT to
// earn voting weight, bonded proposals spend from the treasury, and the
// realm executes the payment itself once a proposal carries the vote.
// No operator, no multisig, no off-chain tally: the treasury is the
// realm account and only a passed proposal can move it.
package council

import (
	"errors"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

const denomUgnot = "ugnot"

// Parameters. They are constants on purpose: a governance realm whose
// own rules can be changed by a single proposal is not a governance realm.
const (
	MinStake     = 1_000_000 // 1 GNOT to join the council
	MinBond      = 500_000   // 0.5 GNOT bond to open a proposal
	VotingBlocks = 14_400    // ~24h of blocks; Gno targets ~6s blocks
	MaxTitle     = 80
	MaxDetail    = 700
	MaxProposals = 500
	MaxWeight    = 10 // stake above 10x MinStake adds no extra weight
	MaxAmount    = 100_000_000_000
)

// Proposal lifecycle. Forward-only.
const (
	StatusOpen     = 0
	StatusRejected = 1
	StatusPassed   = 2
	StatusExecuted = 3
	StatusCancelled = 4
)

var (
	ErrNotUser      = errors.New("council: only direct user calls are accepted")
	ErrBadTitle     = errors.New("council: title must be 1-80 characters")
	ErrBadDetail    = errors.New("council: detail is longer than 700 characters")
	ErrStakeTooLow  = errors.New("council: stake is below the council minimum")
	ErrBondTooLow   = errors.New("council: proposal bond is below the minimum")
	ErrBadAmount    = errors.New("council: amount must be positive and under the cap")
	ErrNoTreasury   = errors.New("council: the treasury cannot cover this amount")
	ErrNotMember    = errors.New("council: caller is not a council member")
	ErrAlreadyVoted = errors.New("council: this member already voted")
	ErrVotingClosed = errors.New("council: the voting window has closed")
	ErrVotingOpen   = errors.New("council: the voting window is still open")
	ErrNotProposer  = errors.New("council: caller is not the proposer")
	ErrHasVotes     = errors.New("council: proposal already has votes, it cannot be cancelled")
	ErrBadStatus    = errors.New("council: proposal is not in the required state")
	ErrBadRecipient = errors.New("council: recipient address is not valid")
	ErrMissing      = errors.New("council: no such proposal")
	ErrBoardFull    = errors.New("council: the proposal board is full")
	ErrSelfPay      = errors.New("council: the treasury cannot pay the proposer directly")
)

// Member is a staked council seat. Weight is derived from Stake, not
// stored, so it always reflects the current rule.
type Member struct {
	Addr address
	Stake int64
}

// Ballot is a single member's vote on a proposal.
type Ballot struct {
	Voter   address
	Weight  int64
	InFavor bool
}

// Proposal is a treasury spend put to the council.
type Proposal struct {
	ID        int64
	Proposer  address
	Title     string
	Detail    string
	Recipient address
	Amount    int64 // ugnot to pay out on pass
	Bond      int64 // ugnot staked by the proposer
	EndsAt    int64 // block height the voting window closes
	Yes       int64 // weighted yes
	No        int64 // weighted no
	Voters    int64
	Status    int
	Votes     []Ballot
}

var (
	proposals []*Proposal
	nextID    int64 = 1
	members   []Member

	// treasury is the accounted balance: every function that moves money
	// updates it in the same transaction. Execute still re-checks the
	// real bank balance before paying, so an untracked direct send can
	// never make the realm pay out money it does not have.
	treasury int64
)

// Donate puts GNOT into the council treasury without buying a seat.
// Anyone may donate; the money can only leave through a passed proposal.
func Donate(cur realm) int64 {
	assertUserCall(cur)

	amount := unsafe.OriginSend().AmountOf(denomUgnot)
	if amount <= 0 {
		panic(ErrBadAmount)
	}
	treasury += amount

	chain.Emit("CouncilDonated", "from", cur.Previous().Address().String(), "amount", itoa(amount))
	return treasury
}

// --- membership --------------------------------------------------------

// Join stakes GNOT and seats the caller on the council. Re-joining adds
// to an existing stake.
func Join(cur realm) int64 {
	assertUserCall(cur)

	stake := unsafe.OriginSend().AmountOf(denomUgnot)
	if stake < MinStake {
		panic(ErrStakeTooLow)
	}

	caller := cur.Previous().Address()
	for i := range members {
		if members[i].Addr == caller {
			members[i].Stake += stake
			treasury += stake
			chain.Emit("CouncilStakeAdded", "member", caller.String(), "stake", itoa(members[i].Stake))
			return members[i].Stake
		}
	}

	members = append(members, Member{Addr: caller, Stake: stake})
	treasury += stake
	chain.Emit("CouncilJoined", "member", caller.String(), "stake", itoa(stake))
	return stake
}

// Leave withdraws the caller's whole stake. Votes already cast keep
// their recorded weight: the tally is a snapshot, not a live balance.
func Leave(cur realm) int64 {
	assertUserCall(cur)

	caller := cur.Previous().Address()
	for i := range members {
		if members[i].Addr != caller {
			continue
		}
		stake := members[i].Stake
		if stake <= 0 {
			panic(ErrNotMember)
		}

		// drop the seat before paying out
		members = append(members[:i], members[i+1:]...)
		treasury -= stake

		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		banker_.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(denomUgnot, stake)))

		chain.Emit("CouncilLeft", "member", caller.String(), "stake", itoa(stake))
		return stake
	}
	panic(ErrNotMember)
}

// --- proposals ---------------------------------------------------------

// Propose opens a treasury spend proposal. The caller must attach at
// least MinBond; the bond is returned if the proposal passes and stays
// in the treasury if it is rejected.
func Propose(cur realm, title, detail string, recipient address, amount int64) int64 {
	assertUserCall(cur)

	title = strings.TrimSpace(title)
	detail = strings.TrimSpace(detail)
	if n := len(title); n == 0 || n > MaxTitle {
		panic(ErrBadTitle)
	}
	if len(detail) > MaxDetail {
		panic(ErrBadDetail)
	}
	if amount <= 0 || amount > MaxAmount {
		panic(ErrBadAmount)
	}
	if !recipient.IsValid() {
		panic(ErrBadRecipient)
	}
	if len(proposals) >= MaxProposals {
		panic(ErrBoardFull)
	}

	caller := cur.Previous().Address()
	if recipient == caller {
		panic(ErrSelfPay)
	}

	bond := unsafe.OriginSend().AmountOf(denomUgnot)
	if bond < MinBond {
		panic(ErrBondTooLow)
	}

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if banker_.GetCoin(cur.Address(), denomUgnot) < amount {
		panic(ErrNoTreasury)
	}
	treasury += bond

	id := nextID
	nextID++

	proposals = append(proposals, &Proposal{
		ID:        id,
		Proposer:  caller,
		Title:     title,
		Detail:    detail,
		Recipient: recipient,
		Amount:    amount,
		Bond:      bond,
		EndsAt:    runtime.ChainHeight() + VotingBlocks,
		Status:    StatusOpen,
	})

	chain.Emit("CouncilProposed", "id", itoa(id), "amount", itoa(amount), "proposer", caller.String())
	return id
}

// Vote casts the caller's weighted ballot. Weight is stake divided by
// MinStake, capped so a large stake cannot run away with the council.
func Vote(cur realm, id int64, inFavor bool) int64 {
	assertUserCall(cur)

	p := mustProposal(id)
	if p.Status != StatusOpen {
		panic(ErrBadStatus)
	}
	if runtime.ChainHeight() >= p.EndsAt {
		panic(ErrVotingClosed)
	}

	caller := cur.Previous().Address()
	weight := weightOf(caller)
	if weight <= 0 {
		panic(ErrNotMember)
	}
	for _, v := range p.Votes {
		if v.Voter == caller {
			panic(ErrAlreadyVoted)
		}
	}

	p.Votes = append(p.Votes, Ballot{Voter: caller, Weight: weight, InFavor: inFavor})
	p.Voters++
	if inFavor {
		p.Yes += weight
	} else {
		p.No += weight
	}

	chain.Emit("CouncilVoted", "id", itoa(id), "member", caller.String(), "weight", itoa(weight))
	return weight
}

// Finalize closes voting once the window has passed and records the
// outcome. Anyone may call it; it moves no money.
func Finalize(cur realm, id int64) bool {
	assertUserCall(cur)

	p := mustProposal(id)
	if p.Status != StatusOpen {
		panic(ErrBadStatus)
	}
	if runtime.ChainHeight() < p.EndsAt {
		panic(ErrVotingOpen)
	}

	if p.Yes > p.No && p.Voters > 0 {
		p.Status = StatusPassed
		chain.Emit("CouncilPassed", "id", itoa(id))
		return true
	}

	p.Status = StatusRejected
	// a rejected proposal forfeits its bond to the treasury
	chain.Emit("CouncilRejected", "id", itoa(id), "slashed", itoa(p.Bond))
	return false
}

// Execute pays a passed proposal from the treasury and returns the bond
// to the proposer. Idempotent guards make double payment impossible.
func Execute(cur realm, id int64) int64 {
	assertUserCall(cur)

	p := mustProposal(id)
	if p.Status != StatusPassed {
		panic(ErrBadStatus)
	}

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()

	if got := banker_.GetCoin(realmAddr, denomUgnot); got < p.Amount+p.Bond {
		panic(ErrNoTreasury)
	}

	if p.Amount > 0 {
		banker_.SendCoins(realmAddr, p.Recipient, chain.NewCoins(chain.NewCoin(denomUgnot, p.Amount)))
	}
	if p.Bond > 0 {
		banker_.SendCoins(realmAddr, p.Proposer, chain.NewCoins(chain.NewCoin(denomUgnot, p.Bond)))
	}

	paid := p.Amount
	treasury -= p.Amount + p.Bond
	p.Amount = 0
	p.Bond = 0
	p.Status = StatusExecuted

	chain.Emit("CouncilExecuted", "id", itoa(id), "paid", itoa(paid), "to", p.Recipient.String())
	return paid
}

// Cancel withdraws a proposal that has not attracted a single vote.
func Cancel(cur realm, id int64) {
	assertUserCall(cur)

	p := mustProposal(id)
	if p.Proposer != cur.Previous().Address() {
		panic(ErrNotProposer)
	}
	if p.Status != StatusOpen {
		panic(ErrBadStatus)
	}
	if p.Voters > 0 {
		panic(ErrHasVotes)
	}

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if p.Bond > 0 {
		banker_.SendCoins(cur.Address(), p.Proposer, chain.NewCoins(chain.NewCoin(denomUgnot, p.Bond)))
		treasury -= p.Bond
	}
	p.Bond = 0
	p.Status = StatusCancelled

	chain.Emit("CouncilCancelled", "id", itoa(id))
}

// --- views -------------------------------------------------------------

func GetProposal(id int64) (Proposal, bool) {
	if id < 1 || id > int64(len(proposals)) {
		return Proposal{}, false
	}
	p := *proposals[id-1]
	p.Votes = append([]Ballot(nil), proposals[id-1].Votes...)
	return p, true
}

func ProposalCount() int64 { return int64(len(proposals)) }

func MemberCount() int64 { return int64(len(members)) }

func MemberStake(addr address) int64 {
	for _, m := range members {
		if m.Addr == addr {
			return m.Stake
		}
	}
	return 0
}

// Treasury is the balance the council accounts for. It is maintained by
// the realm itself: donations, stakes, bonds in; payouts and exits out.
func Treasury() int64 { return treasury }

// --- internals ---------------------------------------------------------

func assertUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic(ErrNotUser)
	}
}

func weightOf(addr address) int64 {
	for _, m := range members {
		if m.Addr == addr {
			w := m.Stake / MinStake
			if w > MaxWeight {
				return MaxWeight
			}
			return w
		}
	}
	return 0
}

func mustProposal(id int64) *Proposal {
	if id < 1 || id > int64(len(proposals)) {
		panic(ErrMissing)
	}
	return proposals[id-1]
}

func itoa(v int64) string {
	if v == 0 {
		return "0"
	}
	neg := v < 0
	if neg {
		v = -v
	}
	var buf [20]byte
	i := len(buf)
	for v > 0 {
		i--
		buf[i] = byte('0' + v%10)
		v /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}

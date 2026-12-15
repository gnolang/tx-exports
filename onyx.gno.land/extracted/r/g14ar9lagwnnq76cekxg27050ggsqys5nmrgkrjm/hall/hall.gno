// Package hall is a treasury governance realm for the Gnome Tavern.
//
// Anyone can put GNOT into the treasury. Members stake GNOT for voting
// weight, can hand that weight to someone they trust (liquid delegation),
// and vote with a public one-line reason. Proposals carry a bond that is
// refunded on pass and forfeited on reject, and the realm pays out by
// itself once a proposal carries the vote.
//
// No operator, no multisig, no off-chain tally: the treasury is the
// realm account and only a passed proposal can move it.
package hall

import (
	"errors"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

const denomUgnot = "ugnot"

// Parameters. They are constants on purpose: a governance realm whose own
// rules can be changed by a single proposal is not a governance realm.
const (
	MinStake     = 1_000_000 // 1 GNOT to join the council
	MinBond      = 500_000   // 0.5 GNOT bond to open a proposal
	VotingBlocks = 14_400    // ~14h: onyx measured 3.6s blocks over 200 blocks
	MaxTitle     = 80
	MaxDetail    = 700
	MaxReason    = 120
	MaxProposals = 500
	MaxMembers   = 500
	MaxWeight    = 10 // stake above 10x MinStake adds no extra weight
	MaxAmount    = 100_000_000_000
	MaxDelegate  = 20 // delegation chain depth guard
)

// Proposal lifecycle. Forward-only.
const (
	StatusOpen      = 0
	StatusRejected  = 1
	StatusPassed    = 2
	StatusExecuted  = 3
	StatusCancelled = 4
)

// Zero address: "no delegate".
var noAddr address

var (
	ErrNotUser       = errors.New("council: only direct user calls are accepted")
	ErrBadTitle      = errors.New("council: title must be 1-80 characters")
	ErrBadDetail     = errors.New("council: detail is longer than 700 characters")
	ErrBadReason     = errors.New("council: reason is longer than 120 characters")
	ErrStakeTooLow   = errors.New("council: stake is below the council minimum")
	ErrBondTooLow    = errors.New("council: proposal bond is below the minimum")
	ErrBadAmount     = errors.New("council: amount must be positive and under the cap")
	ErrNoTreasury    = errors.New("council: the treasury cannot cover this amount")
	ErrNotMember     = errors.New("council: caller is not a council member")
	ErrAlreadyVoted  = errors.New("council: this member already voted")
	ErrVotingClosed  = errors.New("council: the voting window has closed")
	ErrVotingOpen    = errors.New("council: the voting window is still open")
	ErrNotProposer   = errors.New("council: caller is not the proposer")
	ErrHasVotes      = errors.New("council: proposal already has votes, it cannot be cancelled")
	ErrBadStatus     = errors.New("council: proposal is not in the required state")
	ErrBadRecipient  = errors.New("council: recipient address is not valid")
	ErrMissing       = errors.New("council: no such proposal")
	ErrBoardFull     = errors.New("council: the proposal board is full")
	ErrCouncilFull   = errors.New("council: the council has no empty seats")
	ErrSelfPay       = errors.New("council: the treasury cannot pay the proposer directly")
	ErrSelfDelegate  = errors.New("council: a member cannot delegate to themselves")
	ErrNotDelegatee  = errors.New("council: the delegate must be a seated member")
	ErrDelegateCycle = errors.New("council: that delegation would create a cycle")
	ErrDepth         = errors.New("council: delegation chain is too deep")
)

// Member is a staked council seat.
type Member struct {
	Addr      address
	Stake     int64
	Delegate  address // noAddr when the member votes in person
	VotesCast int64   // soulbound participation stats, never transferable
	Proposals int64
	JoinedAt  int64
}

// Ballot is a single member's vote on a proposal, with the reason the
// member gave for it. The reason is public and permanent.
type Ballot struct {
	Voter     address
	Weight    int64
	InFavor   bool
	Reason    string
	AtHeight  int64
}

// Proposal is a treasury spend put to the council.
type Proposal struct {
	ID        int64
	Proposer  address
	Title     string
	Detail    string
	Recipient address
	Amount    int64
	Bond      int64
	OpenedAt  int64
	EndsAt    int64
	Yes       int64
	No        int64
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
	// real bank balance before paying, so a stray direct send can never
	// make the realm pay out money it does not have.
	treasury int64
	donated  int64
	bonded   int64
)

// --- money in ----------------------------------------------------------

// Donate funds the treasury without buying a seat. Anyone may donate;
// the money can only leave through a passed proposal.
func Donate(cur realm) int64 {
	assertUserCall(cur)

	amount := unsafe.OriginSend().AmountOf(denomUgnot)
	if amount <= 0 {
		panic(ErrBadAmount)
	}
	treasury += amount
	donated += amount

	chain.Emit("CouncilDonated", "from", cur.Previous().Address().String(), "amount", itoa(amount))
	return treasury
}

// Join stakes GNOT and seats the caller. Re-joining tops up the stake.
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
	if len(members) >= MaxMembers {
		panic(ErrCouncilFull)
	}

	members = append(members, Member{
		Addr:     caller,
		Stake:    stake,
		JoinedAt: runtime.ChainHeight(),
	})
	treasury += stake
	chain.Emit("CouncilJoined", "member", caller.String(), "stake", itoa(stake))
	return stake
}

// Leave withdraws the caller's whole stake. Anybody who delegated to the
// caller gets their weight back immediately, and ballots already cast
// keep the weight they were recorded with.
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

		members = append(members[:i], members[i+1:]...)
		treasury -= stake

		// a seat that walks out cannot keep holding other people's votes
		for j := range members {
			if members[j].Delegate == caller {
				members[j].Delegate = noAddr
			}
		}

		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		banker_.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(denomUgnot, stake)))

		chain.Emit("CouncilLeft", "member", caller.String(), "stake", itoa(stake))
		return stake
	}
	panic(ErrNotMember)
}

// --- liquid delegation -------------------------------------------------

// DelegateTo hands the caller's voting weight to another seated member.
// Delegation is transitive: A→B→C means both A and B vote as C. Cycles
// are refused at the door so the tally always terminates.
func DelegateTo(cur realm, to address) {
	assertUserCall(cur)

	caller := cur.Previous().Address()
	if weightOf(caller) <= 0 {
		panic(ErrNotMember)
	}
	if to == caller {
		panic(ErrSelfDelegate)
	}
	if weightOf(to) <= 0 {
		panic(ErrNotDelegatee)
	}

	// walk up from the target: if the chain loops back to the caller, the
	// delegation would never resolve.
	p := to
	for i := 0; i < MaxDelegate; i++ {
		if p == caller {
			panic(ErrDelegateCycle)
		}
		next := delegateOf(p)
		if next == noAddr || next == p {
			break
		}
		p = next
		if i == MaxDelegate-1 {
			panic(ErrDepth)
		}
	}

	for i := range members {
		if members[i].Addr == caller {
			members[i].Delegate = to
			chain.Emit("CouncilDelegated", "from", caller.String(), "to", to.String())
			return
		}
	}
	panic(ErrNotMember)
}

// Undelegate takes the caller's weight back and votes in person again.
func Undelegate(cur realm) {
	assertUserCall(cur)

	caller := cur.Previous().Address()
	for i := range members {
		if members[i].Addr == caller {
			members[i].Delegate = noAddr
			chain.Emit("CouncilUndelegated", "member", caller.String())
			return
		}
	}
	panic(ErrNotMember)
}

// --- proposals ---------------------------------------------------------

// Propose opens a treasury spend. The caller attaches at least MinBond;
// the bond comes back on pass and stays in the treasury on reject.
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
	bonded += bond

	id := nextID
	nextID++
	now := runtime.ChainHeight()

	proposals = append(proposals, &Proposal{
		ID:        id,
		Proposer:  caller,
		Title:     title,
		Detail:    detail,
		Recipient: recipient,
		Amount:    amount,
		Bond:      bond,
		OpenedAt:  now,
		EndsAt:    now + VotingBlocks,
		Status:    StatusOpen,
	})

	for i := range members {
		if members[i].Addr == caller {
			members[i].Proposals++
			break
		}
	}

	chain.Emit("CouncilProposed", "id", itoa(id), "amount", itoa(amount), "proposer", caller.String())
	return id
}

// Vote casts the caller's ballot. A member who delegated still cannot
// vote in person: the weight already travels to their delegate.
func Vote(cur realm, id int64, inFavor bool, reason string) int64 {
	assertUserCall(cur)

	reason = strings.TrimSpace(reason)
	if len(reason) > MaxReason {
		panic(ErrBadReason)
	}

	p := mustProposal(id)
	if p.Status != StatusOpen {
		panic(ErrBadStatus)
	}
	now := runtime.ChainHeight()
	if now >= p.EndsAt {
		panic(ErrVotingClosed)
	}

	caller := cur.Previous().Address()
	if weightOf(caller) <= 0 {
		panic(ErrNotMember)
	}
	if d := delegateOf(caller); d != noAddr && d != caller {
		panic(ErrNotMember) // weight is with the delegate, not here
	}

	for _, v := range p.Votes {
		if v.Voter == caller {
			panic(ErrAlreadyVoted)
		}
	}

	w := effectiveWeight(caller)
	if w <= 0 {
		panic(ErrNotMember)
	}

	p.Votes = append(p.Votes, Ballot{
		Voter:    caller,
		Weight:   w,
		InFavor:  inFavor,
		Reason:   reason,
		AtHeight: now,
	})
	p.Voters++
	if inFavor {
		p.Yes += w
	} else {
		p.No += w
	}

	for i := range members {
		if members[i].Addr == caller {
			members[i].VotesCast++
			break
		}
	}

	chain.Emit("CouncilVoted", "id", itoa(id), "member", caller.String(), "weight", itoa(w))
	return w
}

// Finalize closes voting. Anyone may call it. It closes early when every
// seat has already voted: there is nobody left to wait for.
func Finalize(cur realm, id int64) bool {
	assertUserCall(cur)

	p := mustProposal(id)
	if p.Status != StatusOpen {
		panic(ErrBadStatus)
	}
	everyoneVoted := len(members) > 0 && p.Voters >= int64(votingSeats())
	if runtime.ChainHeight() < p.EndsAt && !everyoneVoted {
		panic(ErrVotingOpen)
	}

	if p.Yes > p.No && p.Voters > 0 {
		p.Status = StatusPassed
		chain.Emit("CouncilPassed", "id", itoa(id))
		return true
	}

	p.Status = StatusRejected
	bonded -= p.Bond
	chain.Emit("CouncilRejected", "id", itoa(id), "slashed", itoa(p.Bond))
	return false
}

// Execute pays a passed proposal and returns the bond to the proposer.
// The status guard makes double payment impossible.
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
	bonded -= p.Bond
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
		bonded -= p.Bond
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

func Treasury() int64 { return treasury }

func DonatedTotal() int64 { return donated }

func BondedTotal() int64 { return bonded }

func StakedTotal() int64 {
	var s int64
	for _, m := range members {
		s += m.Stake
	}
	return s
}

func MemberStake(addr address) int64 {
	for _, m := range members {
		if m.Addr == addr {
			return m.Stake
		}
	}
	return 0
}

// MemberWeight is the stake-derived weight of one seat, ignoring
// delegation.
func MemberWeight(addr address) int64 { return weightOf(addr) }

// EffectiveWeight is what the member actually commands at the ballot box
// once delegations pointing at them are counted.
func EffectiveWeight(addr address) int64 { return effectiveWeight(addr) }

func DelegateOf(addr address) address { return delegateOf(addr) }

func MemberVotes(addr address) int64 {
	for _, m := range members {
		if m.Addr == addr {
			return m.VotesCast
		}
	}
	return 0
}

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

func delegateOf(addr address) address {
	for _, m := range members {
		if m.Addr == addr {
			return m.Delegate
		}
	}
	return noAddr
}

// resolve follows a delegation chain to the seat that actually votes.
func resolve(addr address) address {
	p := addr
	for i := 0; i < MaxDelegate; i++ {
		next := delegateOf(p)
		if next == noAddr || next == p {
			return p
		}
		p = next
	}
	return p
}

// effectiveWeight is the sum of every seat whose chain resolves here.
func effectiveWeight(addr address) int64 {
	var total int64
	for _, m := range members {
		if resolve(m.Addr) == addr {
			total += weightOf(m.Addr)
		}
	}
	return total
}

// votingSeats counts seats that will actually cast a ballot: delegates
// plus members voting in person.
func votingSeats() int {
	n := 0
	for _, m := range members {
		if resolve(m.Addr) == m.Addr {
			n++
		}
	}
	return n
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

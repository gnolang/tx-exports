// Package hall2 is a treasury governance realm for the Gnome Tavern.
//
// Three properties this realm enforces and a test suite proves:
//
//  1. Solvency. A proposal may only spend money the realm actually owns:
//     `treasury - staked - bonded`. Seat deposits are liabilities their
//     owners can withdraw, and bonds must be refundable, so neither is
//     spendable. An insolvent realm refuses to open or execute a spend.
//
//  2. Delay. A proposal that carries does not pay out immediately. It
//     enters a queue and can only be executed after ExecutionDelay blocks,
//     which gives the room a window to react before money moves.
//
//  3. Break glass. A guardian can pause payouts (never rewrite code, never
//     move funds) and the council can replace or remove the guardian by a
//     normal proposal. Pausing cannot be used to steal.
package hall2

import (
	"errors"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

const denomUgnot = "ugnot"

// Parameters. Constants on purpose: a governance realm whose own rules can
// be changed by a single proposal is not a governance realm.
const (
	MinStake     = 1_000_000 // 1 GNOT to sit on the council
	MinBond      = 500_000   // 0.5 GNOT bond to open a proposal
	VotingBlocks = 14_400    // ~14h at onyx's measured 3.6s block time
	ExecDelay    = 28_800    // ~24h between passing and paying
	MaxTitle     = 80
	MaxDetail    = 700
	MaxReason    = 120
	MaxProposals = 500
	MaxMembers   = 500
	MaxWeight    = 10
	MaxAmount    = 100_000_000_000
	MaxDelegate  = 20
)

// Proposal lifecycle. Forward-only.
const (
	StatusOpen      = 0
	StatusRejected  = 1
	StatusPassed    = 2 // carried, waiting out the execution delay
	StatusExecuted  = 3
	StatusCancelled = 4
)

var noAddr address

var (
	ErrNotUser       = errors.New("hall: only direct user calls are accepted")
	ErrBadTitle      = errors.New("hall: title must be 1-80 characters")
	ErrBadDetail     = errors.New("hall: detail is longer than 700 characters")
	ErrBadReason     = errors.New("hall: reason is longer than 120 characters")
	ErrStakeTooLow   = errors.New("hall: stake is below the council minimum")
	ErrBondTooLow    = errors.New("hall: proposal bond is below the minimum")
	ErrBadAmount     = errors.New("hall: amount must be positive and under the cap")
	ErrNotSpendable  = errors.New("hall: the treasury does not hold that much free money")
	ErrNotMember     = errors.New("hall: caller is not a council member")
	ErrAlreadyVoted  = errors.New("hall: this member already voted")
	ErrVotingClosed  = errors.New("hall: the voting window has closed")
	ErrVotingOpen    = errors.New("hall: the voting window is still open")
	ErrNotProposer   = errors.New("hall: caller is not the proposer")
	ErrHasVotes      = errors.New("hall: proposal already has votes, it cannot be cancelled")
	ErrBadStatus     = errors.New("hall: proposal is not in the required state")
	ErrBadRecipient  = errors.New("hall: recipient address is not valid")
	ErrMissing       = errors.New("hall: no such proposal")
	ErrBoardFull     = errors.New("hall: the proposal board is full")
	ErrCouncilFull   = errors.New("hall: the council has no empty seats")
	ErrSelfPay       = errors.New("hall: the treasury cannot pay the proposer directly")
	ErrSelfDelegate  = errors.New("hall: a member cannot delegate to themselves")
	ErrNotDelegatee  = errors.New("hall: the delegate must be a seated member")
	ErrDelegateCycle = errors.New("hall: that delegation would create a cycle")
	ErrDepth         = errors.New("hall: delegation chain is too deep")
	ErrTooEarly      = errors.New("hall: the execution delay has not passed")
	ErrPaused        = errors.New("hall: the guardian has paused payouts")
	ErrNotGuardian   = errors.New("hall: caller is not the guardian")
	ErrSameGuardian  = errors.New("hall: that address is already the guardian")
)

type Member struct {
	Addr      address
	Stake     int64
	Delegate  address
	VotesCast int64
	Proposals int64
	JoinedAt  int64
}

type Ballot struct {
	Voter    address
	Weight   int64
	InFavor  bool
	Reason   string
	AtHeight int64
}

type Proposal struct {
	ID          int64
	Proposer    address
	Title       string
	Detail      string
	Recipient   address
	Amount      int64
	Bond        int64
	OpenedAt    int64
	EndsAt      int64
	Eta         int64 // earliest block Execute may run
	Yes         int64
	No          int64
	Voters      int64
	Status      int
	Votes       []Ballot
	// Kind of payload. KIND_SPEND pays a recipient; KIND_GUARDIAN swaps
	// the guardian address. Both go through the same delay.
	Kind     int
	NewGuard address
}

const (
	KindSpend    = 0
	KindGuardian = 1
)

var (
	proposals []*Proposal
	nextID    int64 = 1
	members   []Member

	treasury int64 // everything the realm account holds, as accounted
	donated  int64
	bonded   int64
	paused   bool
	guardian address
)

// --- money in ----------------------------------------------------------

// Donate funds the treasury without buying a seat.
func Donate(cur realm) int64 {
	assertUserCall(cur)
	amount := unsafe.OriginSend().AmountOf(denomUgnot)
	if amount <= 0 {
		panic(ErrBadAmount)
	}
	treasury += amount
	donated += amount
	chain.Emit("HallDonated", "from", cur.Previous().Address().String(), "amount", itoa(amount))
	return treasury
}

// Join stakes GNOT and seats the caller.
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
			chain.Emit("HallStakeAdded", "member", caller.String(), "stake", itoa(members[i].Stake))
			return members[i].Stake
		}
	}
	if len(members) >= MaxMembers {
		panic(ErrCouncilFull)
	}
	members = append(members, Member{Addr: caller, Stake: stake, JoinedAt: runtime.ChainHeight()})
	treasury += stake
	chain.Emit("HallJoined", "member", caller.String(), "stake", itoa(stake))
	return stake
}

// Leave withdraws the caller's stake. A seat that walks out releases the
// delegations pointing at it.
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
		for j := range members {
			if members[j].Delegate == caller {
				members[j].Delegate = noAddr
			}
		}
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		banker_.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(denomUgnot, stake)))
		chain.Emit("HallLeft", "member", caller.String(), "stake", itoa(stake))
		return stake
	}
	panic(ErrNotMember)
}

// --- delegation --------------------------------------------------------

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
	p := to
	for i := 0; i < MaxDelegate; i++ {
		if p == caller {
			panic(ErrDelegateCycle)
		}
		nxt := delegateOf(p)
		if nxt == noAddr || nxt == p {
			break
		}
		p = nxt
		if i == MaxDelegate-1 {
			panic(ErrDepth)
		}
	}
	for i := range members {
		if members[i].Addr == caller {
			members[i].Delegate = to
			chain.Emit("HallDelegated", "from", caller.String(), "to", to.String())
			return
		}
	}
	panic(ErrNotMember)
}

func Undelegate(cur realm) {
	assertUserCall(cur)
	caller := cur.Previous().Address()
	for i := range members {
		if members[i].Addr == caller {
			members[i].Delegate = noAddr
			chain.Emit("HallUndelegated", "member", caller.String())
			return
		}
	}
	panic(ErrNotMember)
}

// --- break glass -------------------------------------------------------

// SetGuardian seeds the guardian. It may only be called while no guardian
// is set, so it is a bootstrap, not a backdoor: afterwards only a passed
// proposal can change it.
func SetGuardian(cur realm, who address) {
	assertUserCall(cur)
	if guardian != noAddr {
		panic(ErrNotGuardian)
	}
	if !who.IsValid() {
		panic(ErrBadRecipient)
	}
	guardian = who
	chain.Emit("HallGuardianSet", "guardian", who.String())
}

// Pause stops payouts. The guardian can do this and nothing else: it
// cannot move money and cannot change rules.
func Pause(cur realm) {
	assertUserCall(cur)
	if guardian == noAddr || cur.Previous().Address() != guardian {
		panic(ErrNotGuardian)
	}
	paused = true
	chain.Emit("HallPaused", "guardian", guardian.String())
}

func Unpause(cur realm) {
	assertUserCall(cur)
	if guardian == noAddr || cur.Previous().Address() != guardian {
		panic(ErrNotGuardian)
	}
	paused = false
	chain.Emit("HallUnpaused", "guardian", guardian.String())
}

// --- proposals ---------------------------------------------------------

// Propose opens a treasury spend. Only free money is spendable: the amount
// must fit inside treasury minus seat deposits and outstanding bonds.
func Propose(cur realm, title, detail string, recipient address, amount int64) int64 {
	assertUserCall(cur)
	title, detail = strings.TrimSpace(title), strings.TrimSpace(detail)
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
	if !spendableCheck(cur, amount) {
		panic(ErrNotSpendable)
	}

	treasury += bond
	bonded += bond
	id := nextID
	nextID++
	now := runtime.ChainHeight()

	proposals = append(proposals, &Proposal{
		ID: id, Proposer: caller, Title: title, Detail: detail,
		Recipient: recipient, Amount: amount, Bond: bond,
		OpenedAt: now, EndsAt: now + VotingBlocks, Status: StatusOpen,
		Kind: KindSpend,
	})
	bumpProposals(caller)
	chain.Emit("HallProposed", "id", itoa(id), "amount", itoa(amount))
	return id
}

// ProposeGuardianChange puts the guardian seat itself to a vote. This is
// what makes the guardian revocable by the DAO rather than permanent.
func ProposeGuardianChange(cur realm, who address, title, detail string) int64 {
	assertUserCall(cur)
	if !who.IsValid() {
		panic(ErrBadRecipient)
	}
	if who == guardian {
		panic(ErrSameGuardian)
	}
	title, detail = strings.TrimSpace(title), strings.TrimSpace(detail)
	if n := len(title); n == 0 || n > MaxTitle {
		panic(ErrBadTitle)
	}
	if len(detail) > MaxDetail {
		panic(ErrBadDetail)
	}
	if len(proposals) >= MaxProposals {
		panic(ErrBoardFull)
	}
	bond := unsafe.OriginSend().AmountOf(denomUgnot)
	if bond < MinBond {
		panic(ErrBondTooLow)
	}

	caller := cur.Previous().Address()
	treasury += bond
	bonded += bond
	id := nextID
	nextID++
	now := runtime.ChainHeight()

	proposals = append(proposals, &Proposal{
		ID: id, Proposer: caller, Title: title, Detail: detail,
		Recipient: who, Amount: 0, Bond: bond,
		OpenedAt: now, EndsAt: now + VotingBlocks, Status: StatusOpen,
		Kind: KindGuardian, NewGuard: who,
	})
	bumpProposals(caller)
	chain.Emit("HallGuardianProposed", "id", itoa(id), "guardian", who.String())
	return id
}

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
		panic(ErrNotMember)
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
	p.Votes = append(p.Votes, Ballot{Voter: caller, Weight: w, InFavor: inFavor, Reason: reason, AtHeight: now})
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
	chain.Emit("HallVoted", "id", itoa(id), "member", caller.String(), "weight", itoa(w))
	return w
}

// Finalize closes voting and, on a carry, schedules the execution window.
// It moves no money.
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
		p.Eta = runtime.ChainHeight() + ExecDelay
		chain.Emit("HallPassed", "id", itoa(id), "eta", itoa(p.Eta))
		return true
	}
	p.Status = StatusRejected
	bonded -= p.Bond
	chain.Emit("HallRejected", "id", itoa(id), "slashed", itoa(p.Bond))
	return false
}

// Execute carries out a passed proposal once the delay has elapsed.
//
// For a spend it pays the recipient and returns the bond; the solvency
// check runs again here, so a payout can never make the realm unable to
// honour a withdrawal.
func Execute(cur realm, id int64) int64 {
	assertUserCall(cur)
	p := mustProposal(id)
	if p.Status != StatusPassed {
		panic(ErrBadStatus)
	}
	if paused {
		panic(ErrPaused)
	}
	if runtime.ChainHeight() < p.Eta {
		panic(ErrTooEarly)
	}

	if p.Kind == KindGuardian {
		p.Status = StatusExecuted
		old := guardian
		guardian = p.NewGuard
		bonded -= p.Bond
		treasury -= p.Bond
		payBond(cur, p)
		p.Bond = 0
		chain.Emit("HallGuardianChanged", "from", old.String(), "to", p.NewGuard.String())
		return 0
	}

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()

	if !spendableCheck(cur, p.Amount) {
		panic(ErrNotSpendable)
	}
	if got := banker_.GetCoin(realmAddr, denomUgnot); got < p.Amount+p.Bond {
		panic(ErrNotSpendable)
	}

	if p.Amount > 0 {
		banker_.SendCoins(realmAddr, p.Recipient, chain.NewCoins(chain.NewCoin(denomUgnot, p.Amount)))
	}
	paid := p.Amount
	treasury -= p.Amount + p.Bond
	bonded -= p.Bond
	payBond(cur, p)
	p.Amount = 0
	p.Bond = 0
	p.Status = StatusExecuted
	chain.Emit("HallExecuted", "id", itoa(id), "paid", itoa(paid), "to", p.Recipient.String())
	return paid
}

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
	if p.Bond > 0 {
		treasury -= p.Bond
		bonded -= p.Bond
		payBond(cur, p)
	}
	p.Bond = 0
	p.Status = StatusCancelled
	chain.Emit("HallCancelled", "id", itoa(id))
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
func MemberCount() int64   { return int64(len(members)) }
func Treasury() int64      { return treasury }
func DonatedTotal() int64  { return donated }
func BondedTotal() int64   { return bonded }
func IsPaused() bool       { return paused }
func Guardian() address    { return guardian }

func StakedTotal() int64 {
	var s int64
	for _, m := range members {
		s += m.Stake
	}
	return s
}

// Spendable is the invariant this realm is built around: seat deposits and
// refundable bonds are other people's money.
func Spendable() int64 {
	s := treasury - StakedTotal() - bonded
	if s < 0 {
		return 0
	}
	return s
}

// Shortfall is how far the realm is from honouring every withdrawal. It is
// exposed so a UI can say so out loud instead of hiding insolvency.
func Shortfall() int64 {
	gap := StakedTotal() + bonded - treasury
	if gap < 0 {
		return 0
	}
	return gap
}

func MemberStake(addr address) int64 {
	for _, m := range members {
		if m.Addr == addr {
			return m.Stake
		}
	}
	return 0
}

func MemberWeight(addr address) int64    { return weightOf(addr) }
func EffectiveWeight(addr address) int64 { return effectiveWeight(addr) }
func DelegateOf(addr address) address    { return delegateOf(addr) }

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

func spendableCheck(cur realm, amount int64) bool {
	if amount <= 0 {
		return false
	}
	if StakedTotal()+bonded+amount > treasury {
		return false
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return banker_.GetCoin(cur.Address(), denomUgnot) >= amount
}

func payBond(cur realm, p *Proposal) {
	if p.Bond <= 0 {
		return
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), p.Proposer, chain.NewCoins(chain.NewCoin(denomUgnot, p.Bond)))
}

func bumpProposals(addr address) {
	for i := range members {
		if members[i].Addr == addr {
			members[i].Proposals++
			return
		}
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

func resolve(addr address) address {
	p := addr
	for i := 0; i < MaxDelegate; i++ {
		nxt := delegateOf(p)
		if nxt == noAddr || nxt == p {
			return p
		}
		p = nxt
	}
	return p
}

func effectiveWeight(addr address) int64 {
	var total int64
	for _, m := range members {
		if resolve(m.Addr) == addr {
			total += weightOf(m.Addr)
		}
	}
	return total
}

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

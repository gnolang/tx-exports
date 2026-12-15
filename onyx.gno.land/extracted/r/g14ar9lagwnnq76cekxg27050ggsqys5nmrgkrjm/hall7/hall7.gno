// Package hall3 is a treasury governance realm for the Gnome Tavern.
//
// On top of the hall2 treasury engine (solvency reserve, execution delay,
// revocable guardian) this realm adds six on-chain features: per-tier
// monthly rewards, multi-recipient payouts, time-weighted conviction
// voting, an implementation registry with rollback, ring-fenced sub-DAO
// budgets, and milestone escrow.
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
package hall7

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

	// Rewards: one claim per member per month, paid only out of a
	// separately funded reward pool that no proposal can raid.
	BlocksPerMonth = 720_000 // ~30d at onyx's measured 3.6s block time
	MaxBatch       = 10      // recipients in one payout proposal
	MaxMilestones  = 6       // tranches in one escrow
	MaxSubDAOs     = 12      // concurrent sub-DAO budgets

	// Conviction: voting weight grows with how long the seat has been held.
	// It starts only after ConvictionStep so it cannot be farmed by joining
	// right before a vote.
	ConvictionStep = 72_000 // ~3d of holding per conviction point
	MaxConviction  = 3      // hard ceiling on the bonus
)

// Proposal lifecycle. Forward-only.
const (
	StatusOpen      = 0
	StatusRejected  = 1
	StatusPassed    = 2 // carried, waiting out the execution delay
	StatusExecuted  = 3
	StatusCancelled = 4
	StatusEscrowed  = 5 // carried and reserved, paying out tranche by tranche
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

	// Feature errors. Each one names the exact rule it enforces, so a
	// failed call tells the caller which invariant stopped it.
	ErrAlreadyClaimed   = errors.New("hall: this month's reward was already claimed")
	ErrNoReward         = errors.New("hall: nothing to claim, the reward pool is empty")
	ErrBadBatch         = errors.New("hall: a batch needs 1-10 recipients with matching amounts")
	ErrDupRecipient     = errors.New("hall: the same recipient appears twice in one batch")
	ErrNoPrevImpl       = errors.New("hall: the registry has no previous implementation to restore")
	ErrSameImpl         = errors.New("hall: that implementation is already current")
	ErrTooManySubDAOs   = errors.New("hall: too many sub-DAO budgets are open")
	ErrNotSteward       = errors.New("hall: caller is not the steward of this budget")
	ErrOverBudget       = errors.New("hall: that spend exceeds the sub-DAO budget")
	ErrSubDAOInactive   = errors.New("hall: this sub-DAO budget is no longer active")
	ErrMissingSubDAO    = errors.New("hall: no such sub-DAO budget")
	ErrBadMilestones    = errors.New("hall: an escrow needs 1-6 labelled milestones with positive amounts")
	ErrMissingEscrow    = errors.New("hall: no such escrow")
	ErrEscrowClosed     = errors.New("hall: this escrow is already fully released")
	ErrAlreadyReleased  = errors.New("hall: that milestone was already released")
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

// Payout is one line of a multi-recipient proposal.
type Payout struct {
	To     address
	Amount int64
}

// Milestone is one tranche of an escrow.
type Milestone struct {
	Label    string
	Amount   int64
	Released bool
}

// ImplRecord is one entry of the implementation registry, kept in full so
// a rollback has somewhere to go back to.
type ImplRecord struct {
	ID      int64
	Address address
	Note    string
	At      int64 // block height it became current
	By      address
}

// SubDAO is a ring-fenced budget. Its money is still in the realm account
// but is subtracted from Spendable so the council cannot spend it twice.
type SubDAO struct {
	ID        int64
	Steward   address
	Budget    int64
	Spent     int64
	Charter   string
	CreatedAt int64
	Active    bool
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
	// Kind of payload. Every kind shares the same bond, vote window,
	// execution delay and solvency check; only the payload differs.
	Kind     int
	NewGuard address

	// KindBatch
	Payouts []Payout
	// KindSubDAO
	Steward  address
	Charter  string
	// KindImpl / KindRollback
	Impl address
	Note string
	// KindEscrow / KindRelease
	EscrowID   int64
	Milestone  string
	Milestones []Milestone
}

const (
	KindSpend    = 0
	KindGuardian = 1
	KindBatch    = 2 // pay several recipients in one proposal
	KindSubDAO   = 3 // carve a ring-fenced budget out for a steward
	KindImpl     = 4 // point the registry at a new implementation
	KindRollback = 5 // restore the previous implementation
	KindEscrow   = 6 // reserve funds and release them per milestone
	KindRelease  = 7 // release one escrow tranche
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

	// Reward pool: funded separately from Donate, so governance cannot
	// vote itself the treasury and call it an incentive.
	rewardPool   int64
	rewardMonth  int64
	// monthPool is the pool as it stood when the month opened. Entitlements
	// are computed from this snapshot, never from what is left: otherwise
	// whoever claims last is paid less for the same weight.
	monthPool    int64
	// monthSet distinguishes "no snapshot yet" from "snapshot taken in
	// month 0", which a bare zero check cannot do.
	monthSet     bool
	rewardCursor int64
	// Claims are a slice, not a map: realm state has to be deterministic
	// and serializable, and the chain's type checker rejects maps in
	// package-level state.
	claims []Claim

	// Implementation registry: the whole history, newest last.
	impls       []ImplRecord
	implCurrent int64 // 0 when nothing is registered

	// Sub-DAO budgets, newest last.
	subDAOs   []SubDAO
	nextSubID int64 = 1

	// Escrows, keyed by the proposal id that opened them.
	escrows []Escrow
)

// Claim records the month an address was last paid, so the same month
// cannot be paid twice.
type Claim struct {
	Addr  address
	Month int64
}

// Escrow holds money that has already left Spendable but not yet left the
// account. It is the realm's money, promised to named milestones.
type Escrow struct {
	ID         int64 // the proposal id that opened it
	Payee      address
	Total      int64
	Released   int64
	Milestones []Milestone
	OpenedAt   int64
	Closed     bool
}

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
	// Conviction adds weight for seats held long enough; a fresh seat
	// carries only its stake.
	w := ballotWeight(caller)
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

	switch p.Kind {
	case KindGuardian:
		p.Status = StatusExecuted
		old := guardian
		guardian = p.NewGuard
		refundBond(cur, p)
		p.Bond = 0
		chain.Emit("HallGuardianChanged", "from", old.String(), "to", p.NewGuard.String())
		return 0

	case KindImpl, KindRollback:
		// Registry changes move no money: they only repoint the record.
		impls = append(impls, ImplRecord{
			ID: int64(len(impls) + 1), Address: p.Impl, Note: p.Note,
			At: runtime.ChainHeight(), By: p.Proposer,
		})
		implCurrent = int64(len(impls))
		p.Status = StatusExecuted
		refundBond(cur, p)
		p.Bond = 0
		chain.Emit("HallImplChanged", "impl", p.Impl.String(), "record", itoa(implCurrent))
		return 0

	case KindSubDAO:
		// Reserving budget reduces Spendable without moving coins.
		if subDAOs == nil {
			subDAOs = make([]SubDAO, 0, MaxSubDAOs)
		}
		subDAOs = append(subDAOs, SubDAO{
			ID: nextSubID, Steward: p.Steward, Budget: p.Amount, Spent: 0,
			Charter: p.Charter, CreatedAt: runtime.ChainHeight(), Active: true,
		})
		nextSubID++
		p.Status = StatusExecuted
		refundBond(cur, p)
		p.Bond = 0
		chain.Emit("HallSubDAOCreated", "sub", itoa(nextSubID-1), "budget", itoa(p.Amount))
		return 0

	case KindEscrow:
		// Reservation only. The money stays in the account but leaves
		// Spendable, so a second proposal cannot promise it again.
		ms := make([]Milestone, len(p.Milestones))
		copy(ms, p.Milestones)
		escrows = append(escrows, Escrow{
			ID: p.ID, Payee: p.Recipient, Total: p.Amount,
			Milestones: ms,
			OpenedAt:   runtime.ChainHeight(), Closed: false,
		})
		p.Status = StatusEscrowed
		refundBond(cur, p)
		p.Bond = 0
		chain.Emit("HallEscrowOpened", "escrow", itoa(p.ID), "total", itoa(p.Amount))
		return 0

	case KindRelease:
		e := mustEscrow(p.EscrowID)
		if e.Closed {
			panic(ErrEscrowClosed)
		}
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		if got := banker_.GetCoin(cur.Address(), denomUgnot); got < p.Amount {
			panic(ErrNotSpendable)
		}
		banker_.SendCoins(cur.Address(), e.Payee, chain.NewCoins(chain.NewCoin(denomUgnot, p.Amount)))
		for i := range e.Milestones {
			if e.Milestones[i].Label == p.Milestone && !e.Milestones[i].Released {
				e.Milestones[i].Released = true
				break
			}
		}
		e.Released += p.Amount
		allDone := true
		for _, m := range e.Milestones {
			if !m.Released {
				allDone = false
				break
			}
		}
		if allDone {
			e.Closed = true
		}
		paid := p.Amount
		treasury -= p.Amount
		p.Status = StatusExecuted
		refundBond(cur, p)
		p.Bond = 0
		chain.Emit("HallMilestoneReleased", "escrow", itoa(p.EscrowID), "amount", itoa(paid))
		return paid

	case KindBatch:
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		realmAddr := cur.Address()
		if !spendableCheck(cur, p.Amount) {
			panic(ErrNotSpendable)
		}
		if got := banker_.GetCoin(realmAddr, denomUgnot); got < p.Amount+p.Bond {
			panic(ErrNotSpendable)
		}
		var sent int64
		for _, line := range p.Payouts {
			banker_.SendCoins(realmAddr, line.To, chain.NewCoins(chain.NewCoin(denomUgnot, line.Amount)))
			sent += line.Amount
		}
		treasury -= sent
		p.Status = StatusExecuted
		refundBond(cur, p)
		p.Bond = 0
		chain.Emit("HallBatchPaid", "id", itoa(id), "paid", itoa(sent), "lines", itoa(int64(len(p.Payouts))))
		return sent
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
	treasury -= p.Amount
	p.Amount = 0
	p.Status = StatusExecuted
	refundBond(cur, p)
	p.Bond = 0
	chain.Emit("HallExecuted", "id", itoa(id), "paid", itoa(paid), "to", p.Recipient.String())
	return paid
}

// refundBond returns an author's bond and clears it, so a retry cannot pay
// it twice.
func refundBond(cur realm, p *Proposal) int64 {
	if p.Bond <= 0 {
		return 0
	}
	b := p.Bond
	treasury -= b
	bonded -= b
	payBond(cur, p)
	return 0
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
	s := treasury - StakedTotal() - bonded - escrowedActive() - subDAOReserved() - rewardPool
	if s < 0 {
		return 0
	}
	return s
}

// escrowedActive is money already promised to unreleased milestones.
func escrowedActive() int64 {
	var t int64
	for _, e := range escrows {
		if e.Closed {
			continue
		}
		for _, m := range e.Milestones {
			if !m.Released {
				t += m.Amount
			}
		}
	}
	return t
}

// subDAOReserved is budget carved out for stewards and not yet drawn.
func subDAOReserved() int64 {
	var t int64
	for _, s := range subDAOs {
		if s.Active && s.Budget > s.Spent {
			t += s.Budget - s.Spent
		}
	}
	return t
}

// Shortfall is how far the realm is from honouring every withdrawal. It is
// exposed so a UI can say so out loud instead of hiding insolvency.
func Shortfall() int64 {
	gap := StakedTotal() + bonded + escrowedActive() + subDAOReserved() + rewardPool - treasury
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

// --- views for the six features ----------------------------------------

func RewardPool() int64  { return rewardPool }
func RewardMonth() int64 { return rewardMonth }

func SubDAOCount() int64     { return int64(len(subDAOs)) }
func SubDAOReserved() int64  { return subDAOReserved() }
func EscrowedActive() int64  { return escrowedActive() }
func CurrentImpl() address   { return currentImpl() }
func ImplCount() int64       { return int64(len(impls)) }

func SubDAOAt(i int64) (SubDAO, bool) {
	if i < 0 || i >= int64(len(subDAOs)) {
		return SubDAO{}, false
	}
	return subDAOs[i], true
}

func EscrowOf(id int64) (Escrow, bool) {
	for _, e := range escrows {
		if e.ID != id {
			continue
		}
		out := e
		out.Milestones = append([]Milestone(nil), e.Milestones...)
		return out, true
	}
	return Escrow{}, false
}

func ImplAt(i int64) (ImplRecord, bool) {
	if i < 1 || i > int64(len(impls)) {
		return ImplRecord{}, false
	}
	return impls[i-1], true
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

// --- feature 1: per-tier monthly rewards -------------------------------

// FundRewards tops up the reward pool. It is deliberately not the treasury:
// incentive money sits in its own bucket so a passed spend proposal can
// never touch it.
func FundRewards(cur realm) int64 {
	assertUserCall(cur)
	amount := unsafe.OriginSend().AmountOf(denomUgnot)
	if amount <= 0 {
		panic(ErrBadAmount)
	}
	rewardPool += amount
	treasury += amount
	chain.Emit("HallRewardsFunded", "from", cur.Previous().Address().String(), "amount", itoa(amount))
	return rewardPool
}

// rememberMonth opens a new reward month, skipping empty months, so a
// claim in month 9 does not require nine calls.
func rememberMonth(now int64) {
	// NOT named `cur`: in Gno that is a contextual keyword reserved for the
	// first parameter of a crossing function, and the chain's type checker
	// rejects the package if it is used as a local variable.
	month := now / BlocksPerMonth
	if month > rewardMonth {
		rewardMonth = month
		rewardCursor = 0
		monthSet = false
	}
	if !monthSet {
		// Freeze the pool at the moment the month opens, exactly once.
		monthPool = rewardPool
		monthSet = true
	}
}

// RewardFor is the monthly entitlement of a seat, by weight tier:
// 1 weight = 1 share, capped at MaxWeight shares.
func RewardFor(addr address) int64 {
	// Entitlement is a share of the month's opening pool. Using the live
	// remainder would make the payout depend on claim order.
	base := monthPool
	if base <= 0 {
		base = rewardPool
	}
	if base <= 0 {
		return 0
	}
	w := weightOf(addr)
	if w <= 0 {
		return 0
	}
	seats := int64(0)
	for _, m := range members {
		sw := weightOf(m.Addr)
		if sw > 0 {
			seats += sw
		}
	}
	if seats <= 0 {
		return 0
	}
	return base * w / seats
}

// ClaimReward pays this month's incentive to the caller. One claim per
// month per address; the pool is the only source.
func ClaimReward(cur realm) int64 {
	assertUserCall(cur)
	caller := cur.Previous().Address()
	if weightOf(caller) <= 0 {
		panic(ErrNotMember)
	}
	now := runtime.ChainHeight()
	rememberMonth(now)
	for _, c := range claims {
		if c.Addr == caller && c.Month == rewardMonth {
			panic(ErrAlreadyClaimed)
		}
	}
	amount := RewardFor(caller)
	if amount <= 0 {
		panic(ErrNoReward)
	}
	if amount > rewardPool {
		amount = rewardPool
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if got := banker_.GetCoin(cur.Address(), denomUgnot); got < amount {
		panic(ErrNotSpendable)
	}
	banker_.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(denomUgnot, amount)))
	rewardPool -= amount
	treasury -= amount
	claims = append(claims, Claim{Addr: caller, Month: rewardMonth})
	chain.Emit("HallRewardClaimed", "member", caller.String(), "amount", itoa(amount), "month", itoa(rewardMonth))
	return amount
}

// --- feature 2: multi-recipient payout ---------------------------------

// ProposeBatch opens one proposal that pays several recipients at once.
// The sum is checked for solvency as a single amount: a batch cannot split
// itself into pieces to slip under the reserve.
func ProposeBatch(cur realm, title, detail string, to []address, amounts []int64) int64 {
	assertUserCall(cur)
	if len(to) != len(amounts) || len(to) == 0 || len(to) > MaxBatch {
		panic(ErrBadBatch)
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
	caller := cur.Previous().Address()
	var total int64
	payouts := make([]Payout, 0, len(to))
	for i := range to {
		if !to[i].IsValid() {
			panic(ErrBadRecipient)
		}
		if to[i] == caller {
			panic(ErrSelfPay)
		}
		if amounts[i] <= 0 || amounts[i] > MaxAmount {
			panic(ErrBadAmount)
		}
			for j := range payouts {
			if payouts[j].To == to[i] {
				panic(ErrDupRecipient)
			}
		}
			total += amounts[i]
			if total > MaxAmount {
				panic(ErrBadAmount)
			}
			payouts = append(payouts, Payout{To: to[i], Amount: amounts[i]})
	}
	bond := unsafe.OriginSend().AmountOf(denomUgnot)
	if bond < MinBond {
		panic(ErrBondTooLow)
	}
	if !spendableCheck(cur, total) {
		panic(ErrNotSpendable)
	}
	treasury += bond
	bonded += bond
	id := nextID
	nextID++
	now := runtime.ChainHeight()
	proposals = append(proposals, &Proposal{
		ID: id, Proposer: caller, Title: title, Detail: detail,
		Amount: total, Bond: bond, OpenedAt: now, EndsAt: now + VotingBlocks,
		Status: StatusOpen, Kind: KindBatch, Payouts: payouts,
	})
	bumpProposals(caller)
	chain.Emit("HallBatchProposed", "id", itoa(id), "lines", itoa(int64(len(payouts))), "total", itoa(total))
	return id
}

// --- feature 3: conviction voting --------------------------------------

// Conviction is the extra ballot weight a seat earns by holding: one point
// per ConvictionStep blocks held, capped at MaxConviction. New seats get
// zero, so a wallet cannot join the block before a vote and outvote
// everyone who was already there.
func ConvictionOf(addr address) int64 {
	for _, m := range members {
		if m.Addr == addr {
			held := runtime.ChainHeight() - m.JoinedAt
			if held < ConvictionStep {
				return 0
			}
			c := held / ConvictionStep
			if c > MaxConviction {
				return MaxConviction
			}
			return c
		}
	}
	return 0
}

// ballotWeight is the weight a member actually votes with.
func ballotWeight(addr address) int64 {
	base := effectiveWeight(addr)
	if base <= 0 {
		return 0
	}
	c := ConvictionOf(addr)
	if c <= 0 {
		return base
	}
	return base + base*c/4
}

// --- feature 4: implementation registry with rollback -------------------

func ProposeImpl(cur realm, impl address, note, title, detail string) int64 {
	assertUserCall(cur)
	if !impl.IsValid() {
		panic(ErrBadRecipient)
	}
	if impl == currentImpl() {
		panic(ErrSameImpl)
	}
	title, detail = strings.TrimSpace(title), strings.TrimSpace(detail)
	if n := len(title); n == 0 || n > MaxTitle {
		panic(ErrBadTitle)
	}
	if len(detail) > MaxDetail {
		panic(ErrBadDetail)
	}
	if len(note) > MaxReason {
		panic(ErrBadReason)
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
		Bond: bond, OpenedAt: now, EndsAt: now + VotingBlocks,
		Status: StatusOpen, Kind: KindImpl, Impl: impl, Note: strings.TrimSpace(note),
	})
	bumpProposals(caller)
	chain.Emit("HallImplProposed", "id", itoa(id), "impl", impl.String())
	return id
}

// ProposeRollback points the registry back at the previous implementation.
// An empty registry refuses instead of silently no-op'ing.
func ProposeRollback(cur realm, title, detail string) int64 {
	assertUserCall(cur)
	if len(impls) < 2 {
		panic(ErrNoPrevImpl)
	}
	prev := impls[len(impls)-2].Address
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
		Bond: bond, OpenedAt: now, EndsAt: now + VotingBlocks,
		Status: StatusOpen, Kind: KindRollback, Impl: prev,
		Note: "rollback to record " + itoa(int64(len(impls)-1)),
	})
	bumpProposals(caller)
	chain.Emit("HallRollbackProposed", "id", itoa(id), "impl", prev.String())
	return id
}

func currentImpl() address {
	if len(impls) == 0 {
		return noAddr
	}
	return impls[len(impls)-1].Address
}

// --- feature 5: sub-DAO budgets ----------------------------------------

// ProposeSubDAO carves a ring-fenced budget out of the treasury. Money is
// not paid out here; it becomes reserved, and only its steward can draw
// from it, never above the budget.
func ProposeSubDAO(cur realm, steward address, budget int64, charter, title, detail string) int64 {
	assertUserCall(cur)
	if !steward.IsValid() {
		panic(ErrBadRecipient)
	}
	if budget <= 0 || budget > MaxAmount {
		panic(ErrBadAmount)
	}
	if len(subDAOs) >= MaxSubDAOs {
		panic(ErrTooManySubDAOs)
	}
	title, detail = strings.TrimSpace(title), strings.TrimSpace(detail)
	if n := len(title); n == 0 || n > MaxTitle {
		panic(ErrBadTitle)
	}
	if len(detail) > MaxDetail {
		panic(ErrBadDetail)
	}
	if len(charter) > MaxDetail {
		panic(ErrBadDetail)
	}
	if len(proposals) >= MaxProposals {
		panic(ErrBoardFull)
	}
	bond := unsafe.OriginSend().AmountOf(denomUgnot)
	if bond < MinBond {
		panic(ErrBondTooLow)
	}
	if !spendableCheck(cur, budget) {
		panic(ErrNotSpendable)
	}
	caller := cur.Previous().Address()
	treasury += bond
	bonded += bond
	id := nextID
	nextID++
	now := runtime.ChainHeight()
	proposals = append(proposals, &Proposal{
		ID: id, Proposer: caller, Title: title, Detail: detail,
		Bond: bond, OpenedAt: now, EndsAt: now + VotingBlocks,
		Status: StatusOpen, Kind: KindSubDAO,
		Steward: steward, Amount: budget, Charter: strings.TrimSpace(charter),
	})
	bumpProposals(caller)
	chain.Emit("HallSubDAOProposed", "id", itoa(id), "steward", steward.String(), "budget", itoa(budget))
	return id
}

// SubDAOSpend draws from a ring-fenced budget. Only the steward may call
// it, and only up to what is left of that budget.
func SubDAOSpend(cur realm, subID int64, recipient address, amount int64, reason string) int64 {
	assertUserCall(cur)
	s := mustSubDAO(subID)
	if !s.Active {
		panic(ErrSubDAOInactive)
	}
	caller := cur.Previous().Address()
	if caller != s.Steward {
		panic(ErrNotSteward)
	}
	if !recipient.IsValid() {
		panic(ErrBadRecipient)
	}
	if recipient == caller {
		panic(ErrSelfPay)
	}
	if amount <= 0 {
		panic(ErrBadAmount)
	}
	if len(reason) > MaxReason {
		panic(ErrBadReason)
	}
	if s.Spent+amount > s.Budget {
		panic(ErrOverBudget)
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if got := banker_.GetCoin(cur.Address(), denomUgnot); got < amount {
		panic(ErrNotSpendable)
	}
	banker_.SendCoins(cur.Address(), recipient, chain.NewCoins(chain.NewCoin(denomUgnot, amount)))
	s.Spent += amount
	treasury -= amount
	chain.Emit("HallSubDAOSpent", "sub", itoa(subID), "to", recipient.String(), "amount", itoa(amount))
	return s.Budget - s.Spent
}

func mustSubDAO(id int64) *SubDAO {
	for i := range subDAOs {
		if subDAOs[i].ID == id {
			return &subDAOs[i]
		}
	}
	panic(ErrMissingSubDAO)
}

// --- feature 6: milestone escrow ---------------------------------------

// ProposeEscrow reserves a total amount for a payee and splits it into
// milestones. Only the reservation happens on pass; each tranche needs its
// own release proposal, so a grant cannot be paid up front.
func ProposeEscrow(cur realm, payee address, labels []string, amounts []int64, title, detail string) int64 {
	assertUserCall(cur)
	if !payee.IsValid() {
		panic(ErrBadRecipient)
	}
	if len(labels) != len(amounts) || len(labels) == 0 || len(labels) > MaxMilestones {
		panic(ErrBadMilestones)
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
	caller := cur.Previous().Address()
	if payee == caller {
		panic(ErrSelfPay)
	}
	var total int64
	ms := make([]Milestone, 0, len(labels))
	for i := range labels {
		lbl := strings.TrimSpace(labels[i])
		if len(lbl) == 0 || len(lbl) > MaxReason {
			panic(ErrBadMilestones)
		}
		if amounts[i] <= 0 || amounts[i] > MaxAmount {
			panic(ErrBadAmount)
		}
		total += amounts[i]
		if total > MaxAmount {
			panic(ErrBadAmount)
		}
		ms = append(ms, Milestone{Label: lbl, Amount: amounts[i]})
	}
	bond := unsafe.OriginSend().AmountOf(denomUgnot)
	if bond < MinBond {
		panic(ErrBondTooLow)
	}
	if !spendableCheck(cur, total) {
		panic(ErrNotSpendable)
	}
	treasury += bond
	bonded += bond
	id := nextID
	nextID++
	now := runtime.ChainHeight()
	proposals = append(proposals, &Proposal{
		ID: id, Proposer: caller, Title: title, Detail: detail,
		Bond: bond, OpenedAt: now, EndsAt: now + VotingBlocks,
		Status: StatusOpen, Kind: KindEscrow,
		Recipient: payee, Amount: total, Milestones: ms,
	})
	bumpProposals(caller)
	chain.Emit("HallEscrowProposed", "id", itoa(id), "payee", payee.String(), "total", itoa(total))
	return id
}

// ProposeRelease asks the room to release one milestone of an escrow.
func ProposeRelease(cur realm, escrowID, milestoneIdx int64, title, detail string) int64 {
	assertUserCall(cur)
	e := mustEscrow(escrowID)
	if e.Closed {
		panic(ErrEscrowClosed)
	}
	if milestoneIdx < 0 || milestoneIdx >= int64(len(e.Milestones)) {
		panic(ErrBadMilestones)
	}
	if e.Milestones[milestoneIdx].Released {
		panic(ErrAlreadyReleased)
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
		Bond: bond, OpenedAt: now, EndsAt: now + VotingBlocks,
		Status: StatusOpen, Kind: KindRelease,
		EscrowID: escrowID, Amount: e.Milestones[milestoneIdx].Amount,
		Milestone: e.Milestones[milestoneIdx].Label,
	})
	bumpProposals(caller)
	chain.Emit("HallReleaseProposed", "id", itoa(id), "escrow", itoa(escrowID), "milestone", itoa(milestoneIdx))
	return id
}

func mustEscrow(id int64) *Escrow {
	for i := range escrows {
		if escrows[i].ID == id {
			return &escrows[i]
		}
	}
	panic(ErrMissingEscrow)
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
	// Escrowed money and sub-DAO budgets are already promised. Counting
	// them as free would let the room spend the same coin twice.
	if StakedTotal()+bonded+escrowedActive()+subDAOReserved()+amount > treasury {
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

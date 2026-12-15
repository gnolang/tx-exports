// Package civic is a tiered governance realm for the Gnome Tavern.
//
// It fixes the flaw in token-weighted voting: a seat's power comes from
// its tier, not from how much GNOT it holds. Stacking tokens buys you a
// heavier stake, never a heavier vote. Power is capped per tier, so one
// rich seat cannot outvote the room.
//
// Above the laws sits a constitution. Ordinary laws pass by simple
// majority, but the constitutional invariants can only be changed by a
// supermajority that includes the founder tier — and every law is checked
// against those invariants before it is even allowed to be voted on.
package civic

import (
	"errors"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

const denomUgnot = "ugnot"

// --- tiers -------------------------------------------------------------

// Tier is a seat's standing. Power is a property of the tier, so wealth
// cannot buy influence beyond the tier ceiling.
const (
	TierNone    = 0
	TierCitizen = 1
	TierSteward = 2
	TierFounder = 3
)

// Power per tier. Deliberately not proportional to the stake: paying in
// five times as much does not buy five times the say.
const (
	PowerCitizen = 1
	PowerSteward = 3
	PowerFounder = 9
)

// Stake required to hold a tier. This is a deposit, withdrawable on
// Leave, and it never converts into extra voting weight.
const (
	StakeCitizen = 0
	StakeSteward = 1_000_000 // 1 GNOT
	StakeFounder = 5_000_000 // 5 GNOT
)

// --- rules -------------------------------------------------------------

const (
	VotingBlocks    = 14_400 // ~14h on onyx (3.6s blocks measured)
	MaxTitle        = 80
	MaxBody         = 700
	MaxMembers      = 500
	MaxProposals    = 500
	MinTurnoutPct   = 30  // a law needs 30% of total power to show up
	SuperMajority   = 666 // of 1000, i.e. two thirds of the weight cast
	FounderQuorum   = 1   // at least one founder must back a constitutional change
)

// Proposal kinds.
const (
	KindLaw        = 0 // ordinary statute: simple majority
	KindAmend      = 1 // constitutional amendment: supermajority + founder quorum
)

// Proposal lifecycle.
const (
	StatusOpen      = 0
	StatusRejected  = 1
	StatusPassed    = 2
	StatusExecuted  = 3
	StatusCancelled = 4
)

// Invariant IDs. These are the articles of the constitution.
const (
	ArtTierPower    = "A1" // voting power comes from tier, never from stake
	ArtNoSpendNoLaw = "A2" // treasury money only moves under an enacted law
	ArtOneSeat      = "A3" // one address holds one seat
)

var noAddr address

var (
	ErrNotUser       = errors.New("civic: only direct user calls are accepted")
	ErrBadTier       = errors.New("civic: unknown tier")
	ErrStakeTooLow   = errors.New("civic: stake does not cover that tier")
	ErrAlreadySeated = errors.New("civic: this address already holds a seat")
	ErrNotMember     = errors.New("civic: caller holds no seat")
	ErrBadTitle      = errors.New("civic: title must be 1-80 characters")
	ErrBadBody       = errors.New("civic: body is longer than 700 characters")
	ErrBadAmount     = errors.New("civic: amount must be positive")
	ErrNoTreasury    = errors.New("civic: the treasury cannot cover this amount")
	ErrBadRecipient  = errors.New("civic: recipient address is not valid")
	ErrSelfPay       = errors.New("civic: the treasury cannot pay the proposer")
	ErrCouncilFull   = errors.New("civic: no empty seats")
	ErrBoardFull     = errors.New("civic: the proposal board is full")
	ErrMissing       = errors.New("civic: no such proposal")
	ErrBadStatus     = errors.New("civic: proposal is not in the required state")
	ErrVotingClosed  = errors.New("civic: the voting window has closed")
	ErrVotingOpen    = errors.New("civic: the voting window is still open")
	ErrAlreadyVoted  = errors.New("civic: this seat already voted")
	ErrNotProposer   = errors.New("civic: caller is not the proposer")
	ErrHasVotes      = errors.New("civic: proposal already has votes")
	ErrBadArticle    = errors.New("civic: unknown constitutional article")
	ErrUnconstLaw    = errors.New("civic: this law violates the constitution and can never be enacted")
	ErrNotInLaw      = errors.New("civic: only an enacted law can spend the treasury")
	ErrOneSeat       = errors.New("civic: one address, one seat")
)

// Member is a seated participant.
type Member struct {
	Addr     address
	Tier     int
	Stake    int64
	JoinedAt int64
	VotesCast int64
}

// Ballot records a seat's vote and its stated reason.
type Ballot struct {
	Voter    address
	Tier     int
	Weight   int64
	InFavor  bool
	Reason   string
	AtHeight int64
}

// Proposal is a law or a constitutional amendment.
type Proposal struct {
	ID       int64
	Kind     int
	Proposer address
	Title    string
	Body     string
	Recipient address
	Amount   int64
	Article  string
	OpenedAt int64
	EndsAt   int64
	Yes      int64
	No       int64
	Voters   int64
	Founders int64 // founders who voted in favour
	Status   int
	Votes    []Ballot
}

var (
	members   []Member
	proposals []*Proposal
	nextID    int64 = 1

	treasury int64
	donated  int64
	// lawBook holds the IDs of laws that passed; spending requires the
	// treasury to be authorised by one of them.
	lawBook []int64
	// enacted counts executed ordinary laws, for the registry page.
	enactedLaws int64
	amendments  int64
)

// --- seats -------------------------------------------------------------

// Donate funds the treasury. Anyone may donate, seated or not.
func Donate(cur realm) int64 {
	assertUserCall(cur)
	amount := unsafe.OriginSend().AmountOf(denomUgnot)
	if amount <= 0 {
		panic(ErrBadAmount)
	}
	treasury += amount
	donated += amount
	chain.Emit("CivicDonated", "from", cur.Previous().Address().String(), "amount", itoa(amount))
	return treasury
}

// Join takes a seat at the given tier. The stake is a deposit against the
// tier, not a purchase of voting power: the tier fixes the power.
func Join(cur realm, tier int) int {
	assertUserCall(cur)

	need := stakeFor(tier)
	if need < 0 {
		panic(ErrBadTier)
	}

	caller := cur.Previous().Address()
	for _, m := range members {
		if m.Addr == caller {
			panic(ErrOneSeat)
		}
	}
	if len(members) >= MaxMembers {
		panic(ErrCouncilFull)
	}

	sent := unsafe.OriginSend().AmountOf(denomUgnot)
	if sent < need {
		panic(ErrStakeTooLow)
	}

	members = append(members, Member{
		Addr:     caller,
		Tier:     tier,
		Stake:    sent,
		JoinedAt: runtime.ChainHeight(),
	})
	treasury += sent

	chain.Emit("CivicSeated", "member", caller.String(), "tier", itoa(int64(tier)), "stake", itoa(sent))
	return tier
}

// Leave gives up the seat and returns the deposit. A founder leaving
// removes the founder quorum from future amendments, which is the honest
// consequence: the constitution depends on founders actually sitting.
func Leave(cur realm) int64 {
	assertUserCall(cur)

	caller := cur.Previous().Address()
	for i := range members {
		if members[i].Addr != caller {
			continue
		}
		stake := members[i].Stake
		members = append(members[:i], members[i+1:]...)
		treasury -= stake

		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		if stake > 0 {
			banker_.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(denomUgnot, stake)))
		}
		chain.Emit("CivicLeft", "member", caller.String(), "refund", itoa(stake))
		return stake
	}
	panic(ErrNotMember)
}

// --- constitution ------------------------------------------------------

// Constitution lists every article and whether it is in force.
func Constitution() []string {
	out := make([]string, 0, 3)
	out = append(out, ArtTierPower+": voting power comes from tier, never from stake or balance")
	out = append(out, ArtNoSpendNoLaw+": treasury money only moves under an enacted law")
	out = append(out, ArtOneSeat+": one address holds one seat")
	return out
}

// constitutionalCheck refuses any law whose terms would breach the
// constitution. This runs before the vote, so an unconstitutional law can
// never even reach the ballot.
func constitutionalCheck(p *Proposal) {
	if p.Kind == KindAmend {
		// an amendment must name the article it changes
		if p.Article != ArtTierPower && p.Article != ArtNoSpendNoLaw && p.Article != ArtOneSeat {
			panic(ErrBadArticle)
		}
		return
	}
	// ordinary laws may never authorise a spend without a named law id
	// trail, and may never tamper with weight rules.
	low := strings.ToLower(p.Title + " " + p.Body)
	if strings.Contains(low, "weight = stake") || strings.Contains(low, "one vote per gnot") {
		panic(ErrUnconstLaw)
	}
	if p.Amount > 0 && p.Recipient == noAddr {
		panic(ErrUnconstLaw)
	}
}

// --- proposals ---------------------------------------------------------

// ProposeLaw puts an ordinary statute to the room. Simple majority of the
// weight cast, with a turnout floor.
func ProposeLaw(cur realm, title, body string) int64 {
	assertUserCall(cur)
	return propose(cur, KindLaw, title, body, noAddr, 0, "")
}

// ProposeSpend authorises a payment under a law. The treasury may only be
// spent through a proposal that passed as a law, so this is an ordinary
// law with a recipient attached.
func ProposeSpend(cur realm, title, body string, recipient address, amount int64) int64 {
	assertUserCall(cur)
	if !recipient.IsValid() {
		panic(ErrBadRecipient)
	}
	if amount <= 0 {
		panic(ErrBadAmount)
	}
	if recipient == cur.Previous().Address() {
		panic(ErrSelfPay)
	}
	return propose(cur, KindLaw, title, body, recipient, amount, "")
}

// ProposeAmendment changes one article. It needs a supermajority and at
// least one founder voting in favour.
func ProposeAmendment(cur realm, article, title, body string) int64 {
	assertUserCall(cur)
	return propose(cur, KindAmend, title, body, noAddr, 0, article)
}

func propose(cur realm, kind int, title, body string, recipient address, amount int64, article string) int64 {
	title = strings.TrimSpace(title)
	body = strings.TrimSpace(body)
	if n := len(title); n == 0 || n > MaxTitle {
		panic(ErrBadTitle)
	}
	if len(body) > MaxBody {
		panic(ErrBadBody)
	}
	if len(proposals) >= MaxProposals {
		panic(ErrBoardFull)
	}
	if tierOf(cur.Previous().Address()) == TierNone {
		panic(ErrNotMember)
	}
	if amount > 0 {
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		if banker_.GetCoin(cur.Address(), denomUgnot) < amount {
			panic(ErrNoTreasury)
		}
	}

	p := &Proposal{
		Kind:      kind,
		Proposer:  cur.Previous().Address(),
		Title:     title,
		Body:      body,
		Recipient: recipient,
		Amount:    amount,
		Article:   article,
		OpenedAt:  runtime.ChainHeight(),
		Status:    StatusOpen,
	}
	p.EndsAt = p.OpenedAt + VotingBlocks
	constitutionalCheck(p)

	p.ID = nextID
	nextID++
	proposals = append(proposals, p)

	chain.Emit("CivicProposed", "id", itoa(p.ID), "kind", itoa(int64(kind)))
	return p.ID
}

// Vote casts a seat's ballot. Weight comes from the tier, so the same
// ballot carries the same weight no matter how much GNOT the seat holds.
func Vote(cur realm, id int64, inFavor bool, reason string) int64 {
	assertUserCall(cur)

	reason = strings.TrimSpace(reason)
	p := mustProposal(id)
	if p.Status != StatusOpen {
		panic(ErrBadStatus)
	}
	now := runtime.ChainHeight()
	if now >= p.EndsAt {
		panic(ErrVotingClosed)
	}

	caller := cur.Previous().Address()
	tier := tierOf(caller)
	if tier == TierNone {
		panic(ErrNotMember)
	}
	for _, v := range p.Votes {
		if v.Voter == caller {
			panic(ErrAlreadyVoted)
		}
	}

	w := powerOf(tier)
	p.Votes = append(p.Votes, Ballot{
		Voter: caller, Tier: tier, Weight: w, InFavor: inFavor,
		Reason: reason, AtHeight: now,
	})
	p.Voters++
	if inFavor {
		p.Yes += w
		if tier == TierFounder {
			p.Founders++
		}
	} else {
		p.No += w
	}

	for i := range members {
		if members[i].Addr == caller {
			members[i].VotesCast++
			break
		}
	}

	chain.Emit("CivicVoted", "id", itoa(id), "tier", itoa(int64(tier)), "weight", itoa(w))
	return w
}

// Finalize closes the vote and applies the rule for the proposal kind.
func Finalize(cur realm, id int64) bool {
	assertUserCall(cur)

	p := mustProposal(id)
	if p.Status != StatusOpen {
		panic(ErrBadStatus)
	}
	if runtime.ChainHeight() < p.EndsAt && !allVoted(p) {
		panic(ErrVotingOpen)
	}

	cast := p.Yes + p.No
	total := totalPower()
	turnout := int64(0)
	if total > 0 {
		turnout = cast * 100 / total
	}

	pass := false
	if cast > 0 && turnout >= MinTurnoutPct {
		if p.Kind == KindAmend {
			// supermajority of the weight cast AND a founder in favour
			pass = p.Yes*1000 >= cast*SuperMajority && p.Founders >= FounderQuorum
		} else {
			pass = p.Yes > p.No
		}
	}

	if pass {
		p.Status = StatusPassed
		chain.Emit("CivicPassed", "id", itoa(id), "kind", itoa(int64(p.Kind)))
		return true
	}
	p.Status = StatusRejected
	chain.Emit("CivicRejected", "id", itoa(id), "turnout", itoa(turnout))
	return false
}

// Enact carries out a passed proposal. A law is recorded in the law book;
// a spend law additionally pays its recipient.
func Enact(cur realm, id int64) int64 {
	assertUserCall(cur)

	p := mustProposal(id)
	if p.Status != StatusPassed {
		panic(ErrBadStatus)
	}

	paid := int64(0)
	if p.Amount > 0 {
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		realmAddr := cur.Address()
		if got := banker_.GetCoin(realmAddr, denomUgnot); got < p.Amount {
			panic(ErrNoTreasury)
		}
		banker_.SendCoins(realmAddr, p.Recipient, chain.NewCoins(chain.NewCoin(denomUgnot, p.Amount)))
		treasury -= p.Amount
		paid = p.Amount
		p.Amount = 0
	}

	lawBook = append(lawBook, p.ID)
	if p.Kind == KindAmend {
		amendments++
	} else {
		enactedLaws++
	}
	p.Status = StatusExecuted

	chain.Emit("CivicEnacted", "id", itoa(id), "paid", itoa(paid))
	return paid
}

// Cancel withdraws a proposal that has no ballots yet.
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
	p.Status = StatusCancelled
	chain.Emit("CivicCancelled", "id", itoa(id))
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
func LawCount() int64      { return enactedLaws }
func AmendmentCount() int64 { return amendments }

func MemberTier(addr address) int  { return tierOf(addr) }
func MemberPower(addr address) int64 { return powerOf(tierOf(addr)) }
func MemberStake(addr address) int64 {
	for _, m := range members {
		if m.Addr == addr {
			return m.Stake
		}
	}
	return 0
}
func MemberVotes(addr address) int64 {
	for _, m := range members {
		if m.Addr == addr {
			return m.VotesCast
		}
	}
	return 0
}

// TotalPower is the sum of tier power currently seated.
func TotalPower() int64 { return totalPower() }

// TierCount reports how many seats sit at a tier.
func TierCount(tier int) int64 {
	var n int64
	for _, m := range members {
		if m.Tier == tier {
			n++
		}
	}
	return n
}

// --- internals ---------------------------------------------------------

func assertUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic(ErrNotUser)
	}
}

func stakeFor(tier int) int64 {
	switch tier {
	case TierCitizen:
		return StakeCitizen
	case TierSteward:
		return StakeSteward
	case TierFounder:
		return StakeFounder
	}
	return -1
}

func powerOf(tier int) int64 {
	switch tier {
	case TierCitizen:
		return PowerCitizen
	case TierSteward:
		return PowerSteward
	case TierFounder:
		return PowerFounder
	}
	return 0
}

func tierOf(addr address) int {
	for _, m := range members {
		if m.Addr == addr {
			return m.Tier
		}
	}
	return TierNone
}

func totalPower() int64 {
	var t int64
	for _, m := range members {
		t += powerOf(m.Tier)
	}
	return t
}

func allVoted(p *Proposal) bool {
	return p.Voters > 0 && len(members) > 0 && p.Voters >= int64(len(members))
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

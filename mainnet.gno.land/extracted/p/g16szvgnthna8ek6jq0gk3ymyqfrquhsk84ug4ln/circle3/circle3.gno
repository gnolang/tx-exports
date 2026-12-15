// Package circle3 holds the rules of a savings circle with deposits,
// round deadlines, offers to take less, and joining by member vote:
// a newcomer asks to join (locking the deposit) and every current member
// must say yes. No yes from everyone in time, or any no, refunds the deposit. It never moves coins itself:
// every action returns the payments to make and the record events to store.
package circle3

import "errors"

var (
	ErrBadAmount     = errors.New("amount must be more than 0")
	ErrBadSize       = errors.New("a circle needs 2 to 20 people")
	ErrBadDeposit    = errors.New("the deposit cannot be negative")
	ErrBadPeriod     = errors.New("a round must last between 10 seconds and 30 days")
	ErrFull          = errors.New("this circle is full")
	ErrAlreadyMember = errors.New("you already joined this circle")
	ErrNotMember     = errors.New("you are not in this circle")
	ErrNotStarted    = errors.New("waiting for more people to join")
	ErrFinished      = errors.New("this circle has finished")
	ErrAlreadyPaid   = errors.New("you already paid this round")
	ErrWrongAmount   = errors.New("wrong amount for this circle")
	ErrWrongDeposit  = errors.New("wrong deposit for this circle")
	ErrTooEarly      = errors.New("the round deadline has not passed yet")
	ErrAlreadyTaken  = errors.New("you already had your turn")
	ErrBadOffer      = errors.New("you can offer to take at most half of the pot less")

	ErrBadVoteTime   = errors.New("the vote time must be between 10 seconds and 30 days")
	ErrStarted       = errors.New("this circle has already started, so no one else can join")
	ErrAlreadyAsked  = errors.New("you already asked to join this circle")
	ErrNoRequest     = errors.New("there is no open request to join from that person")
	ErrAlreadyVoted  = errors.New("you already voted on this request")
	ErrNoMembers     = errors.New("this circle has no members yet")
	ErrNoSeat        = errors.New("every seat is taken or held for returning members")
	ErrNotFounder    = errors.New("the first member of a circle joins by creating it")
	ErrNotCarried    = errors.New("only members of the finished circle can rejoin directly")
	ErrNotFinished   = errors.New("that circle has not finished yet")
	ErrBadNextSize   = errors.New("the next circle must have at least as many seats as the last one (up to 20)")
	ErrHasMembers    = errors.New("this circle already has its first member")
)

// Request states.
const (
	Pending   = "pending"
	Admitted  = "admitted"
	Rejected  = "rejected" // someone said no
	Expired   = "expired"  // not everyone said yes in time
	Cancelled = "cancelled"
	Closed    = "closed" // the circle filled up or the seat was taken
)

// Request is someone asking to join. Their deposit is held until the vote ends.
type Request struct {
	Addr     string
	Deposit  int64
	Deadline int64
	Status   string
	Yes      []string
	No       []string
}

// Transfer is a payment the realm must make out of the coins it holds.
type Transfer struct {
	To     string
	Amount int64
}

// Event is something that belongs on a saver's public record.
// Kind is one of: "ontime", "late", "missed", "defaulted", "finished".
type Event struct {
	Addr string
	Kind string
}

type Result struct {
	Transfers []Transfer
	Events    []Event
	Winner    string // set when a round paid out
}

type Circle struct {
	name    string
	amount  int64 // each person's share per round
	size    int
	deposit int64 // locked by each person when joining
	period  int64 // seconds per round
	clean   bool  // only savers with no missed payments may join

	members   []string // join order = default payout order
	paid      []bool   // paid (or covered) this round
	contrib   []int64  // what each member put into this round's pot
	dep       []int64  // deposit still held
	offer     []int64  // "I will take this much less" (this round)
	got       []bool   // already had their turn
	earned    []int64  // discounts received from others' offers
	missed    []int    // missed rounds in this circle
	defaulted []bool

	round    int
	done     bool
	deadline int64

	voteWindow int64      // seconds a request stays open
	requests   []*Request // every request ever made (history)
	carry      []string   // members of the previous circle, who may rejoin directly
	carryUntil int64      // seats stay held for them until this time
}

func New(name string, amount int64, size int, deposit, period, voteWindow int64, clean bool) (*Circle, error) {
	if amount <= 0 {
		return nil, ErrBadAmount
	}
	if size < 2 || size > 20 {
		return nil, ErrBadSize
	}
	if deposit < 0 {
		return nil, ErrBadDeposit
	}
	if period < 10 || period > 30*24*3600 {
		return nil, ErrBadPeriod
	}
	if voteWindow < 10 || voteWindow > 30*24*3600 {
		return nil, ErrBadVoteTime
	}
	return &Circle{name: name, amount: amount, size: size, deposit: deposit, period: period, voteWindow: voteWindow, clean: clean}, nil
}

// NewNext starts the next circle after a finished one: same share, deposit,
// round length and vote time, possibly more seats. The founder must have been
// in the finished circle. Everyone else from it can rejoin with JoinCarried
// (their seats are held for one vote window); newcomers ask and are voted in.
func NewNext(prev *Circle, founder, name string, size int, now int64) (*Circle, error) {
	if !prev.done {
		return nil, ErrNotFinished
	}
	if prev.indexOf(founder) < 0 {
		return nil, ErrNotMember
	}
	if size < prev.size || size > 20 {
		return nil, ErrBadNextSize
	}
	c, err := New(name, prev.amount, size, prev.deposit, prev.period, prev.voteWindow, prev.clean)
	if err != nil {
		return nil, err
	}
	c.carry = prev.Members()
	c.carryUntil = now + prev.voteWindow
	return c, nil
}

// Found makes the first member of a circle: the one who created it.
func (c *Circle) Found(addr string, sent int64, now int64) error {
	if len(c.members) > 0 {
		return ErrHasMembers
	}
	if len(c.carry) > 0 && !c.inCarry(addr) {
		return ErrNotCarried
	}
	if sent != c.deposit {
		return ErrWrongDeposit
	}
	c.addMember(addr, sent, now)
	return nil
}

// JoinCarried lets a member of the previous circle confirm and rejoin
// without a vote, by locking the deposit.
func (c *Circle) JoinCarried(addr string, sent int64, now int64) error {
	if c.IsFull() {
		return ErrStarted
	}
	if c.indexOf(addr) >= 0 {
		return ErrAlreadyMember
	}
	if !c.inCarry(addr) {
		return ErrNotCarried
	}
	if sent != c.deposit {
		return ErrWrongDeposit
	}
	c.addMember(addr, sent, now)
	return nil
}

// addMember seats someone. The first round's deadline starts when the last seat is taken.
func (c *Circle) addMember(addr string, sent int64, now int64) {
	c.members = append(c.members, addr)
	c.paid = append(c.paid, false)
	c.contrib = append(c.contrib, 0)
	c.dep = append(c.dep, sent)
	c.offer = append(c.offer, 0)
	c.got = append(c.got, false)
	c.earned = append(c.earned, 0)
	c.missed = append(c.missed, 0)
	c.defaulted = append(c.defaulted, false)
	if c.IsFull() {
		c.deadline = now + c.period
	}
}

// Pay records one share. If it completes the round, the pot pays out.
func (c *Circle) Pay(addr string, amount int64, now int64) (Result, error) {
	var r Result
	if c.done {
		return r, ErrFinished
	}
	if !c.IsFull() {
		return r, ErrNotStarted
	}
	i := c.indexOf(addr)
	if i < 0 {
		return r, ErrNotMember
	}
	if amount != c.amount {
		return r, ErrWrongAmount
	}
	if c.paid[i] {
		return r, ErrAlreadyPaid
	}
	c.paid[i] = true
	c.contrib[i] = amount
	if now <= c.deadline {
		r.Events = append(r.Events, Event{addr, "ontime"})
	} else {
		r.Events = append(r.Events, Event{addr, "late"})
	}
	if c.PaidCount() == c.size {
		c.resolve(&r, now)
	}
	return r, nil
}

// Offer says "I will take this much less when it is my turn".
// 0 withdraws the offer. Only people who have not had their turn can offer.
func (c *Circle) Offer(addr string, discount int64) error {
	if c.done {
		return ErrFinished
	}
	if !c.IsFull() {
		return ErrNotStarted
	}
	i := c.indexOf(addr)
	if i < 0 {
		return ErrNotMember
	}
	if c.got[i] {
		return ErrAlreadyTaken
	}
	if discount < 0 || discount > c.Pot()/2 {
		return ErrBadOffer
	}
	c.offer[i] = discount
	return nil
}

// Settle closes a round whose deadline has passed. Anyone may call it.
// Each person who did not pay has their deposit used; if it is not enough
// they are marked defaulted and the pot is smaller.
func (c *Circle) Settle(now int64) (Result, error) {
	var r Result
	if c.done {
		return r, ErrFinished
	}
	if !c.IsFull() {
		return r, ErrNotStarted
	}
	if now < c.deadline {
		return r, ErrTooEarly
	}
	for i, m := range c.members {
		if c.paid[i] {
			continue
		}
		cover := c.amount
		r.Events = append(r.Events, Event{m, "missed"})
		c.missed[i]++
		if c.dep[i] < cover {
			cover = c.dep[i]
			c.defaulted[i] = true
			r.Events = append(r.Events, Event{m, "defaulted"})
		}
		c.dep[i] -= cover
		c.contrib[i] = cover
		c.paid[i] = true
	}
	c.resolve(&r, now)
	return r, nil
}

// leader is who would get the pot now: the highest offer wins,
// a tie goes to whoever joined first, and with no offers it is join order.
func (c *Circle) leader() int {
	best := -1
	for i := range c.members {
		if c.got[i] {
			continue
		}
		if best < 0 || c.offer[i] > c.offer[best] {
			best = i
		}
	}
	return best
}

func (c *Circle) resolve(r *Result, now int64) {
	w := c.leader()
	var pot int64
	for _, x := range c.contrib {
		pot += x
	}
	disc := c.offer[w]
	if disc > pot {
		disc = pot
	}
	others := int64(c.size - 1)
	each := disc / others
	total := each * others
	for i, m := range c.members {
		if i == w {
			continue
		}
		if each > 0 {
			r.Transfers = append(r.Transfers, Transfer{m, each})
			c.earned[i] += each
		}
	}
	if pot-total > 0 {
		r.Transfers = append(r.Transfers, Transfer{c.members[w], pot - total})
	}
	r.Winner = c.members[w]
	c.got[w] = true
	for i := range c.members {
		c.paid[i] = false
		c.contrib[i] = 0
		c.offer[i] = 0
	}
	c.round++
	if c.round >= c.size {
		c.done = true
		for i, m := range c.members {
			if c.dep[i] > 0 {
				r.Transfers = append(r.Transfers, Transfer{m, c.dep[i]})
				c.dep[i] = 0
			}
			if !c.defaulted[i] {
				r.Events = append(r.Events, Event{m, "finished"})
			}
		}
		return
	}
	c.deadline = now + c.period
}

func (c *Circle) Name() string    { return c.name }
func (c *Circle) Amount() int64   { return c.amount }
func (c *Circle) Size() int       { return c.size }
func (c *Circle) Deposit() int64  { return c.deposit }
func (c *Circle) Period() int64   { return c.period }
func (c *Circle) CleanOnly() bool { return c.clean }
func (c *Circle) Round() int      { return c.round }
func (c *Circle) Done() bool      { return c.done }
func (c *Circle) Deadline() int64 { return c.deadline }
func (c *Circle) IsFull() bool    { return len(c.members) == c.size }
func (c *Circle) Pot() int64      { return c.amount * int64(c.size) }

// Turn is who would get the pot if the round closed now.
func (c *Circle) Turn() string {
	if !c.IsFull() || c.done {
		return ""
	}
	return c.members[c.leader()]
}

func (c *Circle) Members() []string {
	out := make([]string, len(c.members))
	copy(out, c.members)
	return out
}

func (c *Circle) HasPaid(addr string) bool { i := c.indexOf(addr); return i >= 0 && c.paid[i] }
func (c *Circle) DepositLeft(addr string) int64 {
	if i := c.indexOf(addr); i >= 0 {
		return c.dep[i]
	}
	return 0
}
func (c *Circle) OfferOf(addr string) int64 {
	if i := c.indexOf(addr); i >= 0 {
		return c.offer[i]
	}
	return 0
}
func (c *Circle) HadTurn(addr string) bool { i := c.indexOf(addr); return i >= 0 && c.got[i] }
func (c *Circle) Earned(addr string) int64 {
	if i := c.indexOf(addr); i >= 0 {
		return c.earned[i]
	}
	return 0
}
func (c *Circle) Missed(addr string) int { i := c.indexOf(addr); if i >= 0 { return c.missed[i] }; return 0 }
func (c *Circle) Defaulted(addr string) bool {
	i := c.indexOf(addr)
	return i >= 0 && c.defaulted[i]
}

func (c *Circle) PaidCount() int {
	n := 0
	for _, p := range c.paid {
		if p {
			n++
		}
	}
	return n
}

func (c *Circle) indexOf(addr string) int {
	for i, m := range c.members {
		if m == addr {
			return i
		}
	}
	return -1
}

// ---- Joining by vote ----

func (c *Circle) inCarry(addr string) bool {
	for _, m := range c.carry {
		if m == addr {
			return true
		}
	}
	return false
}

// reserved is how many seats are still held for returning members.
func (c *Circle) reserved(now int64) int {
	if now >= c.carryUntil {
		return 0
	}
	n := 0
	for _, m := range c.carry {
		if c.indexOf(m) < 0 {
			n++
		}
	}
	return n
}

func (c *Circle) pending(addr string) *Request {
	for _, r := range c.requests {
		if r.Addr == addr && r.Status == Pending {
			return r
		}
	}
	return nil
}

func contains(list []string, a string) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}

// Request asks to join. The deposit (sent) is held until the vote ends.
// Nobody can ask once the circle has started (every seat taken).
func (c *Circle) Request(addr string, sent int64, now int64) error {
	if c.done {
		return ErrFinished
	}
	if c.IsFull() {
		return ErrStarted
	}
	if len(c.members) == 0 {
		return ErrNoMembers
	}
	if c.indexOf(addr) >= 0 {
		return ErrAlreadyMember
	}
	if c.pending(addr) != nil {
		return ErrAlreadyAsked
	}
	if c.inCarry(addr) && now < c.carryUntil {
		return ErrNotCarried // use JoinCarried: no vote needed
	}
	if len(c.members)+c.reserved(now) >= c.size {
		return ErrNoSeat
	}
	if sent != c.deposit {
		return ErrWrongDeposit
	}
	c.requests = append(c.requests, &Request{Addr: addr, Deposit: sent, Deadline: now + c.voteWindow, Status: Pending})
	return nil
}

func (c *Circle) refund(r *Request, status string, res *Result) {
	r.Status = status
	if r.Deposit > 0 {
		res.Transfers = append(res.Transfers, Transfer{r.Addr, r.Deposit})
	}
}

// Vote records a member's yes or no on someone's request.
// Any no rejects it. Everyone who is a member right now must say yes to admit.
// A vote after the time is up does nothing except refund the request.
func (c *Circle) Vote(voter, requester string, yes bool, now int64) (Result, error) {
	var res Result
	r := c.pending(requester)
	if r == nil {
		return res, ErrNoRequest
	}
	if c.indexOf(voter) < 0 {
		return res, ErrNotMember
	}
	if now > r.Deadline {
		c.refund(r, Expired, &res)
		return res, nil
	}
	if contains(r.Yes, voter) || contains(r.No, voter) {
		return res, ErrAlreadyVoted
	}
	if !yes {
		r.No = append(r.No, voter)
		c.refund(r, Rejected, &res)
		return res, nil
	}
	r.Yes = append(r.Yes, voter)
	for _, m := range c.members {
		if !contains(r.Yes, m) {
			return res, nil // still waiting for someone
		}
	}
	if len(c.members)+c.reserved(now) >= c.size {
		c.refund(r, Closed, &res)
		return res, nil
	}
	r.Status = Admitted
	c.addMember(r.Addr, r.Deposit, now)
	if c.IsFull() {
		// the circle has started: everyone still waiting gets their deposit back
		for _, o := range c.requests {
			if o.Status == Pending {
				c.refund(o, Closed, &res)
			}
		}
	}
	return res, nil
}

// Cancel lets someone take back their own open request.
func (c *Circle) Cancel(addr string) (Result, error) {
	var res Result
	r := c.pending(addr)
	if r == nil {
		return res, ErrNoRequest
	}
	c.refund(r, Cancelled, &res)
	return res, nil
}

// Sweep refunds every request whose vote time is over. Anyone may call it.
func (c *Circle) Sweep(now int64) Result {
	var res Result
	for _, r := range c.requests {
		if r.Status == Pending && now > r.Deadline {
			c.refund(r, Expired, &res)
		}
	}
	return res
}

func (c *Circle) VoteWindow() int64  { return c.voteWindow }
func (c *Circle) CarryUntil() int64  { return c.carryUntil }
func (c *Circle) Carry() []string    { return append([]string(nil), c.carry...) }
func (c *Circle) IsMember(a string) bool { return c.indexOf(a) >= 0 }

// Requests returns every request (open and settled), oldest first.
func (c *Circle) Requests() []Request {
	out := make([]Request, len(c.requests))
	for i, r := range c.requests {
		out[i] = *r
		out[i].Yes = append([]string(nil), r.Yes...)
		out[i].No = append([]string(nil), r.No...)
	}
	return out
}

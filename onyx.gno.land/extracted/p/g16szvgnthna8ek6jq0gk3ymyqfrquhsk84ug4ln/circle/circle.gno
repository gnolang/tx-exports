package circle

import "errors"

var (
	ErrBadAmount     = errors.New("amount must be more than 0")
	ErrBadSize       = errors.New("a circle needs 2 to 20 people")
	ErrFull          = errors.New("this circle is full")
	ErrAlreadyMember = errors.New("you already joined this circle")
	ErrNotMember     = errors.New("you are not in this circle")
	ErrNotStarted    = errors.New("waiting for more people to join")
	ErrFinished      = errors.New("this circle has finished")
	ErrAlreadyPaid   = errors.New("you already paid this round")
	ErrWrongAmount   = errors.New("wrong amount for this circle")
)

type Circle struct {
	name    string
	amount  int64    // each person's share per round
	size    int      // number of people
	members []string // join order = payout order
	paid    []bool   // who paid this round (same order as members)
	round   int      // starts at 0
	done    bool
}

func New(name string, amount int64, size int) (*Circle, error) {
	if amount <= 0 {
		return nil, ErrBadAmount
	}
	if size < 2 || size > 20 {
		return nil, ErrBadSize
	}
	return &Circle{name: name, amount: amount, size: size}, nil
}

func (c *Circle) Join(addr string) error {
	if c.IsFull() {
		return ErrFull
	}
	if c.indexOf(addr) >= 0 {
		return ErrAlreadyMember
	}
	c.members = append(c.members, addr)
	c.paid = append(c.paid, false)
	return nil
}

// Pay records one share. If it completes the round,
// it returns who gets the pot and how much.
func (c *Circle) Pay(addr string, amount int64) (winner string, pot int64, err error) {
	if c.done {
		return "", 0, ErrFinished
	}
	if !c.IsFull() {
		return "", 0, ErrNotStarted
	}
	i := c.indexOf(addr)
	if i < 0 {
		return "", 0, ErrNotMember
	}
	if amount != c.amount {
		return "", 0, ErrWrongAmount
	}
	if c.paid[i] {
		return "", 0, ErrAlreadyPaid
	}
	c.paid[i] = true
	if c.PaidCount() < c.size {
		return "", 0, nil
	}
	winner, pot = c.members[c.round], c.Pot()
	c.nextRound()
	return winner, pot, nil
}

func (c *Circle) nextRound() {
	for i := range c.paid {
		c.paid[i] = false
	}
	c.round++
	if c.round >= c.size {
		c.done = true
	}
}

func (c *Circle) Name() string  { return c.name }
func (c *Circle) Amount() int64 { return c.amount }
func (c *Circle) Size() int     { return c.size }
func (c *Circle) Round() int    { return c.round }
func (c *Circle) Done() bool    { return c.done }
func (c *Circle) IsFull() bool  { return len(c.members) == c.size }
func (c *Circle) Pot() int64    { return c.amount * int64(c.size) }

func (c *Circle) Turn() string {
	if !c.IsFull() || c.done {
		return ""
	}
	return c.members[c.round]
}

func (c *Circle) Members() []string {
	out := make([]string, len(c.members))
	copy(out, c.members)
	return out
}

func (c *Circle) HasPaid(addr string) bool {
	i := c.indexOf(addr)
	return i >= 0 && c.paid[i]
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

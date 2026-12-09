package balablu

// Market maths and the shapes of the realm's data. Integers only (Gno has no
// math/big, and results must be deterministic); all amounts are practice
// points.
//
// Each claim has a constant-product pool (like an FPMM): FACT and BALABLU
// reserves whose product never shrinks. The price of FACT is
// BALABLU / (FACT + BALABLU). A winning share pays 1 point.

const (
	StatusOpen       = 0 // trading
	StatusChallenged = 1 // a ruling is running: trading paused, objections open
	StatusEscalated  = 2 // three objections: the council decides
	StatusFact       = 3 // settled: true
	StatusBalablu    = 4 // settled: false ("that's bla-bla")
	StatusVoid       = 5 // withdrawn by the council: every stake refunded

	KindFact     = "fact"     // a statement about the world as it is
	KindForecast = "forecast" // settles on a date, from a named source
	KindCheck    = "check"    // a project due-diligence checklist item

	StartPoints = 1000 // practice points every new player gets, once
	PoolSize    = 1000 // liquidity each claim's pool starts with
	MaxBet      = 500  // biggest single bet
	MaxOpenBy   = 3    // open claims one (non-council) player may propose
	MaxSources  = 8    // evidence links per claim
	BaseBond    = 50   // the bond for a first challenge; each objection doubles it
	MaxObjects  = 3    // the third objection sends a ruling to the council
	ProjectCost = 100  // points to open a project page
	MaxCouncil  = 21
)

// Position is what one player holds in one claim. Cost is what they paid for
// the shares they still hold, used for realized profit (season scores).
type Position struct {
	Yes       int64
	No        int64
	Cost      int64
	Collected bool
}

// Source is a piece of evidence attached to a claim.
type Source struct {
	URL   string
	Quote string
	By    address
}

// Bond is the stake behind one step of a ruling: a challenge or an objection.
type Bond struct {
	Who        address
	Fact       bool   // the outcome this bond argues for
	Amount     int64
	Paid       int64  // what it returned at settlement (stake + winnings)
	Correction string // for a BALABLU bond: the corrected sentence, if any
}

// Ruling is how a claim gets settled without trusting one party: someone
// proposes an outcome with a bond, anyone may object by doubling the bond
// (which flips the proposal), and after the third objection the council
// decides. If a window passes with no objection, anyone may finalize it.
type Ruling struct {
	Proposed   int // StatusFact or StatusBalablu
	Bonds      []*Bond
	Objections int
	Started    int64 // unix seconds
	Deadline   int64 // unix seconds; 0 while escalated
	ByCouncil  bool  // the council opened it (no bond)
}

// Claim is one statement the crowd can bet on.
type Claim struct {
	ID          int
	Text        string
	Rule        string // "FACT if …, BALABLU if …"
	Kind        string
	PageSlug    string
	Author      address
	Yes, No     int64 // pool reserves
	Status      int
	Volume      int64
	Created     int64 // unix seconds
	Settles     int64 // forecasts: betting closes and the outcome is known at this time (unix); 0 = none
	SettleBy    string
	Resolved    int64 // unix seconds, 0 while open
	Corrects    int   // this claim is the corrected line of claim N
	CorrectedBy int   // a ruling replaced this claim's line with claim N
	Votes       map[address]int
	Pos         map[address]*Position
	Traders     []address
	Sources     []*Source
	Ruling      *Ruling
}

func ceilDiv(a, b int64) int64 {
	return (a + b - 1) / b
}

// isqrt is floor(sqrt(n)) for n >= 0 (Newton's method).
func isqrt(n int64) int64 {
	if n < 2 {
		return n
	}
	x := n
	y := (x + 1) / 2
	for y < x {
		x = y
		y = (x + n/x) / 2
	}
	return x
}

// YesBP is the crowd's chance that the claim is a FACT, in basis points.
func (c *Claim) YesBP() int64 {
	return c.No * 10000 / (c.Yes + c.No)
}

func (c *Claim) Settled() bool {
	return c.Status == StatusFact || c.Status == StatusBalablu || c.Status == StatusVoid
}

// newPools starts a market at a chosen prior (1..99 percent FACT).
func newPools(priorPct int64) (yes, no int64) {
	no = PoolSize * priorPct / 100
	yes = PoolSize - no
	return
}

// quoteBuy: how many shares `amt` points buy, and the pools after.
func (c *Claim) quoteBuy(yes bool, amt int64) (shares, ny, nn int64) {
	k := c.Yes * c.No
	if yes {
		nn = c.No + amt
		ny = ceilDiv(k, nn)
		shares = c.Yes + amt - ny
	} else {
		ny = c.Yes + amt
		nn = ceilDiv(k, ny)
		shares = c.No + amt - nn
	}
	return
}

// quoteSell: how many points selling `shares` of one side returns, and the
// pools after. Solves (A-a)(B-a) = k for a, rounded down.
func (c *Claim) quoteSell(yes bool, shares int64) (out, ny, nn int64) {
	k := c.Yes * c.No
	a, b := c.Yes, c.No
	if yes {
		a += shares
	} else {
		b += shares
	}
	d := a - b
	disc := d*d + 4*k
	r := isqrt(disc)
	if r*r < disc {
		r++ // round the root up so the payout rounds down
	}
	out = (a + b - r) / 2
	for out > 0 && (a-out)*(b-out) < k {
		out--
	}
	if out < 0 {
		out = 0
	}
	ny, nn = a-out, b-out
	return
}

// valueOf marks a position at today's price (rounded down), or at its final
// value once the claim is settled.
func (c *Claim) valueOf(p *Position) int64 {
	if p == nil {
		return 0
	}
	switch c.Status {
	case StatusFact:
		return p.Yes
	case StatusBalablu:
		return p.No
	case StatusVoid:
		return p.Cost
	}
	bp := c.YesBP()
	return (p.Yes*bp + p.No*(10000-bp)) / 10000
}

// window is how long a ruling stays open to objections: longer when more is
// at stake, so a big market can't be settled while everyone is asleep.
func window(volume int64) int64 {
	switch {
	case volume < 500:
		return 10 * 60
	case volume < 5000:
		return 60 * 60
	case volume < 50000:
		return 6 * 60 * 60
	}
	return 24 * 60 * 60
}

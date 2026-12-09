package balablu

// Market math for one claim. Integers only (Gno has no math/big and we want
// deterministic results), all amounts are practice points.
//
// Each claim has a constant-product pool (like Uniswap / an FPMM): YES and NO
// reserves whose product never shrinks. The price of YES is No/(Yes+No).
// A winning share pays 1 point; a losing share pays 0.

const (
	StatusOpen    = 0
	StatusFact    = 1 // the claim turned out true
	StatusBalablu = 2 // the claim turned out false ("that's bla-bla")

	StartPoints = 1000 // practice points every new player gets, once
	PoolSize    = 1000 // liquidity each claim's pool starts with
	MaxBet      = 500  // biggest single bet
	MaxOpenBy   = 3    // open claims one (non-council) player may propose
	MaxSources  = 5    // evidence links per claim
)

// Position is what one player holds in one claim.
type Position struct {
	Yes       int64
	No        int64
	Collected bool
}

// Source is a piece of evidence attached to a claim.
type Source struct {
	URL   string
	Quote string
	By    address
}

// Claim is one statement the crowd can bet on.
type Claim struct {
	ID       int
	Text     string
	Rule     string // how the council will decide: "FACT if …, BALABLU if …"
	PageSlug string
	Author   address
	Yes, No  int64 // pool reserves
	Status   int
	Volume   int64
	Created  int64 // block height
	Resolved int64 // block height, 0 while open
	Votes    map[address]int
	Pos      map[address]*Position
	Traders  []address
	Sources  []*Source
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

// newPools starts a market at a chosen prior (1..99 percent FACT).
func newPools(priorPct int64) (yes, no int64) {
	no = PoolSize * priorPct / 100
	yes = PoolSize - no
	return
}

// quoteBuy: how many shares `amt` points buy, and the pools after.
// The pool mints `amt` complete sets, keeps the side you don't want, and gives
// you enough of your side to keep Yes*No constant (rounded in the pool's favour).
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

// quoteSell: how many points selling `shares` of one side returns (early
// cash-out), and the pools after. Solves (A-a)(B-a) = k for a, rounded down.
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
	}
	bp := c.YesBP()
	return (p.Yes*bp + p.No*(10000-bp)) / 10000
}

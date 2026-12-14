package curve_v2

// Pool is a constant-product pool. The fee is taken from the input, stays in
// the reserves and so deepens liquidity for good. There is no way to remove
// liquidity from a Pool.
type Pool struct {
	q      uint64 // quote reserve (ugnot)
	t      uint64 // token reserve
	feeBps uint64
}

// NewPool returns a pool with the given reserves and fee.
func NewPool(quote, token, feeBps uint64) (*Pool, error) {
	if quote == 0 || token == 0 || feeBps > MaxFeeBps {
		return nil, ErrBadPool
	}
	return &Pool{q: quote, t: token, feeBps: feeBps}, nil
}

func (p *Pool) Quote() uint64  { return p.q }
func (p *Pool) Token() uint64  { return p.t }
func (p *Pool) FeeBps() uint64 { return p.feeBps }

// K returns the reserve product as a 128-bit number.
func (p *Pool) K() (hi, lo uint64) { return mul(p.q, p.t) }

// SpotPrice returns floor(quote*scale/token).
func (p *Pool) SpotPrice(scale uint64) uint64 {
	v, _ := mulDivFloor(p.q, scale, p.t)
	return v
}

func (p *Pool) quoteBuy(quoteIn uint64) (tokensOut, newQ, newT uint64, err error) {
	if quoteIn == 0 {
		return 0, 0, 0, ErrZeroAmount
	}
	newQ, ok := add(p.q, quoteIn)
	if !ok {
		return 0, 0, 0, ErrOverflow
	}
	net := quoteIn - FeeCeil(quoteIn, p.feeBps)
	newT, ok = mulDivCeil(p.q, p.t, p.q+net) // p.q+net <= newQ, no overflow
	if !ok || newT > p.t || newT == 0 {
		return 0, 0, 0, ErrInvariant
	}
	return p.t - newT, newQ, newT, nil
}

// QuoteBuy returns the tokens that quoteIn would buy. It can be 0 for dust.
func (p *Pool) QuoteBuy(quoteIn uint64) (uint64, error) {
	out, _, _, err := p.quoteBuy(quoteIn)
	return out, err
}

// Buy swaps quoteIn for tokens and updates the reserves.
func (p *Pool) Buy(quoteIn uint64) (uint64, error) {
	out, nq, nt, err := p.quoteBuy(quoteIn)
	if err != nil {
		return 0, err
	}
	p.q, p.t = nq, nt
	return out, nil
}

func (p *Pool) quoteSell(tokensIn uint64) (quoteOut, newQ, newT uint64, err error) {
	if tokensIn == 0 {
		return 0, 0, 0, ErrZeroAmount
	}
	newT, ok := add(p.t, tokensIn)
	if !ok {
		return 0, 0, 0, ErrOverflow
	}
	net := tokensIn - FeeCeil(tokensIn, p.feeBps)
	newQ, ok = mulDivCeil(p.q, p.t, p.t+net)
	if !ok || newQ > p.q || newQ == 0 {
		return 0, 0, 0, ErrInvariant
	}
	return p.q - newQ, newQ, newT, nil
}

// QuoteSell returns the quote that tokensIn would fetch. It can be 0 for dust.
func (p *Pool) QuoteSell(tokensIn uint64) (uint64, error) {
	out, _, _, err := p.quoteSell(tokensIn)
	return out, err
}

// Sell swaps tokensIn for quote and updates the reserves.
func (p *Pool) Sell(tokensIn uint64) (uint64, error) {
	out, nq, nt, err := p.quoteSell(tokensIn)
	if err != nil {
		return 0, err
	}
	p.q, p.t = nq, nt
	return out, nil
}

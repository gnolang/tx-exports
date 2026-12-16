package laws

import "errors"

const (
	PriceScale         int64 = 1_000_000
	BpsScale           int64 = 10_000
	MaxCompositeLeaves int   = 8
)

var (
	ErrInvalidLawParams = errors.New("laws: invalid curve parameters")
	ErrNonCanonicalLaw  = errors.New("laws: non-canonical law implementation rejected (Class-3 defense)")
	ErrCompositeLeafCap = errors.New("laws: composite law exceeds MaxCompositeLeaves (8)")
)

type MarketContext struct {
	BlockHeight      int64
	LastPrice        int64
	VaultBase        int64
	VaultQuote       int64
	CumulativeFilled int64
}

type Law interface {
	Kind() string
	Demand(price int64, ctx MarketContext) int64
	Describe() string
	Clone() Law
}

func leafCount(l Law) int {
	if c, ok := l.(*CompositeLaw); ok && c != nil {
		return c.leaves
	}
	return 1
}

func IsCanonical(l Law) bool {
	if l == nil {
		return false
	}
	switch v := l.(type) {
	case *AvellanedaStoikov:
		return v != nil && v.valid
	case *ConcentratedBand:
		return v != nil && v.valid
	case *DutchTWAMM:
		return v != nil && v.valid
	case *PiecewiseLadder:
		return v != nil && v.valid && len(v.knots) > 0 && len(v.knots) <= 16
	case *CompositeLaw:
		return v != nil &&
			v.valid &&
			v.leaves >= 2 &&
			v.leaves <= MaxCompositeLeaves &&
			IsCanonical(v.a) &&
			IsCanonical(v.b) &&
			leafCount(v.a)+leafCount(v.b) == v.leaves
	default:
		return false
	}
}

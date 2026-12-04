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

// MarketContext carries pure value-only snapshot data into a Law evaluation.
// SECURITY (gno-security.md Class 1a/1b): NEVER contains a `realm` capability token.
type MarketContext struct {
	BlockHeight      int64 // Current runtime.ChainHeight()
	LastPrice        int64 // Last uniform Walrasian clearing price (scaled by PriceScale)
	VaultBase        int64 // Current escrowed base balance of the vault
	VaultQuote       int64 // Current escrowed quote balance of the vault
	CumulativeFilled int64 // Cumulative base units already filled by this vault across prior batches
}

// Law is a pure, deterministic, monotonically non-increasing pricing manifold.
// Demand(price, ctx) returns signed base quantity (>0 buy base, <0 sell base, 0 neutral).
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

// IsCanonical enforces a nominal concrete-type allowlist (gno-security.md Class-3)
// plus constructor-seal validation and CompositeLaw leaf bounds.
// Unlike unexported marker methods (which are bypassable via struct embedding in Gno),
// a concrete type switch rejects any foreign or embedded wrapper type.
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

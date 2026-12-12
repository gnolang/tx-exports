// Package fee is Ostracon's fee math: pure functions, no state, no chain
// access, so it can be audited once and imported by any version or realm.
//
// Amounts are in an asset's smallest unit (ugnot, or 10^-6 of a 6-decimal
// token). The math never needs to know decimals: a fraction of an amount is
// the same fraction whatever the unit.
package fee

import (
	"math"
	"math/bits"
)

const MaxBps = 10000

// Who bears the fees, named after the bank charge codes. The value is the
// payer's share of the fee, in bps.
const (
	ShareBEN uint16 = 0     // beneficiary (merchant) bears all fees; deducted from the payment
	ShareSHA uint16 = 5000  // shared: payer adds half on top, merchant bears the other half
	ShareOUR uint16 = 10000 // payer adds all fees on top; merchant receives the full credit
)

// MulDiv returns a*b/d, rounded down or up, through a 128-bit intermediate
// so a*b cannot overflow. Needs a, b >= 0 and d > 0; panics if the result
// does not fit int64.
func MulDiv(a, b, d int64, roundUp bool) int64 {
	if a < 0 || b < 0 || d <= 0 {
		panic("fee: MulDiv needs a, b >= 0 and d > 0")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(d) {
		panic("fee: overflow")
	}
	q, r := bits.Div64(hi, lo, uint64(d))
	if roundUp && r != 0 {
		q++
	}
	if q > math.MaxInt64 {
		panic("fee: overflow")
	}
	return int64(q)
}

// Of is the fee on amount at bps, rounded up: a payment is never fee-free
// just because it is small.
func Of(amount int64, bps uint16) int64 {
	return MulDiv(amount, int64(bps), MaxBps, true)
}

// Rates are the fees that apply to one invoice.
type Rates struct {
	ProtocolBps   uint16 // to the protocol's fee recipient
	OperatorBps   uint16 // to a third party named on the invoice (0 if none)
	PayerShareBps uint16 // ShareBEN, ShareSHA, ShareOUR, or anything in between
}

func (r Rates) Validate() {
	if r.ProtocolBps > MaxBps || r.OperatorBps > MaxBps ||
		int(r.ProtocolBps)+int(r.OperatorBps) > MaxBps {
		panic("fee: total fee above 100%")
	}
	if r.PayerShareBps > MaxBps {
		panic("fee: payer share above 100%")
	}
}

// Breakdown is how one payment is divided. Nothing is left over:
//
//	ProtocolFee + OperatorFee + ToPayees == Sent
//
// Credit is what counts toward the invoice. Sent - Credit is the part of the
// fee the payer added on top.
type Breakdown struct {
	Sent        int64
	Credit      int64
	ProtocolFee int64
	OperatorFee int64
	ToPayees    int64
}

// onTop is the payer's part of the fee on credit c. Rounded down, so any
// rounding falls on the merchant side, never on the payer.
func (r Rates) onTop(c int64) int64 {
	f := Of(c, r.ProtocolBps) + Of(c, r.OperatorBps)
	return MulDiv(f, int64(r.PayerShareBps), MaxBps, false)
}

// Gross is the exact amount a payer must send for credit to count toward the
// invoice. Frontends show this; Split(Gross(c)).Credit == c.
func (r Rates) Gross(credit int64) int64 {
	if credit < 0 {
		panic("fee: negative credit")
	}
	g := credit + r.onTop(credit)
	if g < credit {
		panic("fee: overflow")
	}
	return g
}

// Split divides a payment of sent. Credit is the largest c with Gross(c) <= sent;
// if sent is not an exact Gross, the few units above it go to the payees.
func (r Rates) Split(sent int64) Breakdown {
	r.Validate()
	if sent <= 0 {
		panic("fee: payment must be positive")
	}
	// Exact-rate estimate, then correct for rounding (a few steps at most;
	// Gross is strictly increasing).
	const scale = MaxBps * MaxBps
	rate := (int64(r.ProtocolBps) + int64(r.OperatorBps)) * int64(r.PayerShareBps)
	c := MulDiv(sent, scale, scale+rate, false)
	for c > 0 && r.Gross(c) > sent {
		c--
	}
	for c < sent && r.Gross(c+1) <= sent {
		c++
	}
	b := Breakdown{
		Sent:        sent,
		Credit:      c,
		ProtocolFee: Of(c, r.ProtocolBps),
		OperatorFee: Of(c, r.OperatorBps),
	}
	b.ToPayees = sent - b.ProtocolFee - b.OperatorFee
	if b.Credit == 0 || b.ToPayees < 0 {
		panic("fee: payment too small to cover its fees")
	}
	return b
}

// Shares divides amount by bps weights (which must add up to MaxBps). Each
// share is rounded down; the remainder goes to the first recipient, so the
// shares always add up to amount exactly.
func Shares(amount int64, bps []uint16) []int64 {
	if amount < 0 {
		panic("fee: negative amount")
	}
	total := 0
	for _, b := range bps {
		total += int(b) // int, not uint16: a uint16 sum can wrap around to 10000
	}
	if len(bps) == 0 || total != MaxBps {
		panic("fee: shares must add up to 10000 bps")
	}
	out := make([]int64, len(bps))
	var given int64
	for i, b := range bps {
		out[i] = MulDiv(amount, int64(b), MaxBps, false)
		given += out[i]
	}
	out[0] += amount - given
	return out
}

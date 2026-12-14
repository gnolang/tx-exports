// Package curve holds the pure math for a bonding-curve token launch and for
// the constant-product pool the token graduates into.
//
// It never touches funds, never reads a clock and never imports a realm. A
// realm authenticates callers, moves coins and tokens, and asks this package
// what the numbers are.
//
// # Units
//
// Everything is uint64. Token amounts are in the token's smallest unit and
// quote amounts (GNOT) are in ugnot. Reserve products reach about 1e22, which
// does not fit in 64 bits, so every multiply-then-divide goes through
// math/bits Mul64 and Div64 and keeps a 128-bit intermediate. Nothing here
// can silently wrap, an operation that would overflow reports an error or
// refuses to trade.
//
// # The curve
//
// The curve is constant product over virtual reserves (vx tokens, vy quote)
// with vx*vy never decreasing. Real tokens sold is VX0-vx and real quote
// raised is vy-VY0. Every rounding goes in favour of the curve or pool, so a
// buy followed by a sell can never return more than was paid.
//
// # Fees
//
// Fee helpers take basis points and round up. The curve itself is fee free,
// the realm takes the fee from the gross amount before calling the curve. The
// Pool applies its fee internally and keeps it in its reserves.
package curve_v2

package hireling

import "math"

// ISqrt returns floor(sqrt(x)) with the integer Newton method. It panics on a
// negative input.
func ISqrt(x int64) int64 {
	if x < 0 {
		panic("hireling: negative input")
	}
	if x < 2 {
		return x
	}
	// 2^32 is above sqrt(MaxInt64), so the first guess is never too small and
	// r + x/r cannot overflow.
	r := int64(1) << 32
	for {
		y := (r + x/r) / 2
		if y >= r {
			return r
		}
		r = y
	}
}

// TrustScore implements PRD 6.1:
// floor(sqrt(G) * 10 * (1 + 0.1*N') * (1 - 0.25*strikes)), G in whole GNOT.
// Since 10*(1+0.1*N') = 10+N' and 1-0.25*s = (4-s)/4, it is computed as
// ISqrt(G * (10+N')^2 * (4-s)^2 / 16), which is exact for whole-GNOT G.
// A stake with a fraction of a GNOT is truncated to whole GNOT first.
func TrustScore(totalStakeUgnot int64, diverseVouchers int, strikes int) int64 {
	if diverseVouchers < 0 || strikes < 0 {
		panic("hireling: negative input")
	}
	if strikes >= StrikeLimit {
		return 0
	}
	// TODO(#12): awaiting Ancung: a negative totalStakeUgnot is undecided.
	// Today a stake above -1_000_000 truncates to 0 (score 0); only a stake at
	// or below -1_000_000 reaches ISqrt and panics.
	g := totalStakeUgnot / 1_000_000
	n := diverseVouchers
	if n > DiversityCap {
		n = DiversityCap
	}
	m := int64(10 + n)
	s := int64(4 - strikes)
	k := m * m * s * s // at most 3600
	// Defensive (NFR-04): unreachable for any int64 stake, since g <= 9.2e12.
	if g > math.MaxInt64/k {
		return math.MaxInt64
	}
	return ISqrt(g * k / 16)
}

// RequiredSelfStake is MinSelfStake * (1 + bannedAgents).
func RequiredSelfStake(bannedAgents int) int64 {
	return MinSelfStake * int64(1+bannedAgents)
}

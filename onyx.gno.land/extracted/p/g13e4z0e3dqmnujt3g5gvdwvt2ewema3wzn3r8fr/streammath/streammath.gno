// Package streammath provides overflow-safe linear vesting and pro-rata
// cancellation math for GNOT payment streams. All amounts are denominated
// in ugnot (1 GNOT = 1,000,000 ugnot) and timestamps in Unix seconds.
package streammath

import (
	"strconv"
	"strings"
)

const UgnotPerGnot int64 = 1000000

const maxInt64 int64 = 9223372036854775807

// CalcVested returns the total ugnot vested at timestamp now.
func CalcVested(total, start, cliff, end, now int64) int64 {
	if total <= 0 || now <= start || now < cliff {
		return 0
	}
	if end <= start || now >= end {
		return total
	}
	elapsed := now - start
	duration := end - start
	vested := mulDiv(total, elapsed, duration)
	if vested > total {
		return total
	}
	if vested < 0 {
		return 0
	}
	return vested
}

// CalcWithdrawable returns the ugnot currently claimable by the recipient.
func CalcWithdrawable(total, withdrawn, start, cliff, end, now int64) int64 {
	if total <= 0 || withdrawn >= total {
		return 0
	}
	if withdrawn < 0 {
		withdrawn = 0
	}
	vested := CalcVested(total, start, cliff, end, now)
	if vested <= withdrawn {
		return 0
	}
	avail := vested - withdrawn
	remaining := total - withdrawn
	if avail > remaining {
		return remaining
	}
	return avail
}

// CalcCancelSplit splits remaining locked ugnot between recipient (accrued)
// and sender (unvested refund), guaranteeing withdrawn + toRecipient + toSender == total.
func CalcCancelSplit(total, withdrawn, start, cliff, end, now int64) (toRecipient int64, toSender int64) {
	if total <= 0 {
		return 0, 0
	}
	if withdrawn < 0 {
		withdrawn = 0
	}
	if withdrawn >= total {
		return 0, 0
	}
	remaining := total - withdrawn
	toRecipient = CalcWithdrawable(total, withdrawn, start, cliff, end, now)
	if toRecipient > remaining {
		toRecipient = remaining
	}
	toSender = remaining - toRecipient
	return toRecipient, toSender
}

// ProgressBps returns vesting progress in basis points (0..10000).
func ProgressBps(total, vested int64) int64 {
	if total <= 0 || vested <= 0 {
		return 0
	}
	if vested >= total {
		return 10000
	}
	bps := mulDiv(vested, 10000, total)
	if bps < 0 {
		return 0
	}
	if bps > 10000 {
		return 10000
	}
	return bps
}

// RenderBar formats basis points as an ASCII/Unicode progress bar, e.g. "[████████░░] 80.0%".
func RenderBar(bps int64, width int) string {
	if width <= 0 {
		width = 10
	}
	if bps < 0 {
		bps = 0
	}
	if bps > 10000 {
		bps = 10000
	}
	filled := int((bps * int64(width)) / 10000)
	if filled > width {
		filled = width
	}
	var sb strings.Builder
	sb.WriteByte('[')
	for i := 0; i < width; i++ {
		if i < filled {
			sb.WriteString("█")
		} else {
			sb.WriteString("░")
		}
	}
	sb.WriteString("] ")
	whole := bps / 100
	tenth := (bps % 100) / 10
	sb.WriteString(strconv.FormatInt(whole, 10))
	sb.WriteByte('.')
	sb.WriteString(strconv.FormatInt(tenth, 10))
	sb.WriteByte('%')
	return sb.String()
}

// FormatGNOT formats micro-GNOT with trimmed fractional digits (e.g. "1.5 GNOT").
func FormatGNOT(ugnot int64) string {
	if ugnot == 0 {
		return "0 GNOT"
	}
	neg := false
	u := uint64(ugnot)
	if ugnot < 0 {
		neg = true
		u = uint64(-ugnot)
	}
	whole := u / uint64(UgnotPerGnot)
	frac := u % uint64(UgnotPerGnot)

	var sb strings.Builder
	if neg {
		sb.WriteByte('-')
	}
	sb.WriteString(strconv.FormatUint(whole, 10))
	if frac > 0 {
		fstr := strconv.FormatUint(frac, 10)
		for len(fstr) < 6 {
			fstr = "0" + fstr
		}
		fstr = strings.TrimRight(fstr, "0")
		sb.WriteByte('.')
		sb.WriteString(fstr)
	}
	sb.WriteString(" GNOT")
	return sb.String()
}

// mulDiv computes floor((a * b) / c) without signed 64-bit intermediate overflow.
// Assumes a >= 0, b >= 0, c > 0.
func mulDiv(a, b, c int64) int64 {
	if a == 0 || b == 0 {
		return 0
	}
	if c <= 0 {
		panic("streammath: non-positive divisor")
	}
	if a <= maxInt64/b {
		return (a * b) / c
	}
	hi, lo := mul64(uint64(a), uint64(b))
	q := div128(hi, lo, uint64(c))
	if q > uint64(maxInt64) {
		return maxInt64
	}
	return int64(q)
}

func mul64(x, y uint64) (hi, lo uint64) {
	const mask32 = 0xffffffff
	x0, x1 := x&mask32, x>>32
	y0, y1 := y&mask32, y>>32

	p00 := x0 * y0
	p01 := x0 * y1
	p10 := x1 * y0
	p11 := x1 * y1

	mid := (p00 >> 32) + (p01 & mask32) + (p10 & mask32)
	lo = (mid << 32) | (p00 & mask32)
	hi = p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32)
	return hi, lo
}

func div128(hi, lo, d uint64) uint64 {
	var q, r uint64
	// Process high 64 bits then low 64 bits via binary long division.
	for i := 63; i >= 0; i-- {
		bit := (hi >> uint(i)) & 1
		r = (r << 1) | bit
		if r >= d {
			r -= d
		}
	}
	for i := 63; i >= 0; i-- {
		bit := (lo >> uint(i)) & 1
		overflow := (r >> 63) & 1
		r = (r << 1) | bit
		if overflow == 1 || r >= d {
			r -= d
			q |= uint64(1) << uint(i)
		}
	}
	return q
}

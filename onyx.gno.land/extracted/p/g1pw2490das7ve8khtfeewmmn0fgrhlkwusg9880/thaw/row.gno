// Package thaw reads rows of the gno.land genesis allocation sheet and proves them
// against a Merkle root, so a realm can know an account's genesis allocation and
// vesting schedule without trusting anyone.
//
// The sheet is gnolang/independence-day at commit 30ec189, mkgenesis/balances.txt.gz
// (sha256 3379977407b57e617da5d3dcb5b8f0aeb0a739bd51e152bdc1a60fbec0215ec3), the
// exact file misc/deployments/mainnet.gno.land/gen-genesis.sh built mainnet from.
package thaw

import (
	"errors"
	"strconv"
	"strings"
)

// Row is one sheet line: an account's genesis allocation and its vesting schedule.
type Row struct {
	Addr    address
	Total   int64 // ugnot allocated at genesis
	Vesting int64 // ugnot locked by the schedule at genesis; 0 means no schedule
	Start   int64 // unix seconds when linear vesting begins (0 for a cliff)
	End     int64 // unix seconds when everything has vested
	Delayed bool  // a cliff: nothing vests before End
}

var (
	ErrBadRow      = errors.New("thaw: malformed sheet row")
	ErrBadSchedule = errors.New("thaw: invalid vesting schedule")
)

func parseUgnot(s string) (int64, bool) {
	if !strings.HasSuffix(s, "ugnot") {
		return 0, false
	}
	n, err := strconv.ParseInt(strings.TrimSuffix(s, "ugnot"), 10, 64)
	if err != nil || n < 0 {
		return 0, false
	}
	return n, true
}

// ParseRow parses `addr=Nugnot[;vesting=Mugnot,start,end][;type=delayed]`, the only
// shapes the sheet contains. Anything else is rejected rather than guessed at.
func ParseRow(line string) (Row, error) {
	parts := strings.Split(line, ";")
	addr, amount, ok := strings.Cut(parts[0], "=")
	if !ok || len(addr) != 40 || !strings.HasPrefix(addr, "g1") {
		return Row{}, ErrBadRow
	}
	total, ok := parseUgnot(amount)
	if !ok {
		return Row{}, ErrBadRow
	}
	r := Row{Addr: address(addr), Total: total}
	for i, p := range parts[1:] {
		key, val, ok := strings.Cut(p, "=")
		if !ok {
			return Row{}, ErrBadRow
		}
		switch {
		case key == "vesting" && i == 0:
			if err := r.parseVesting(val); err != nil {
				return Row{}, err
			}
		case key == "type" && val == "delayed" && i == 1 && r.Vesting > 0:
			r.Delayed = true
		default:
			return Row{}, ErrBadRow
		}
	}
	if r.Vesting > r.Total {
		return Row{}, ErrBadSchedule
	}
	if r.Vesting > 0 && (r.End <= 0 || r.Start < 0 || (!r.Delayed && r.Start >= r.End)) {
		return Row{}, ErrBadSchedule
	}
	return r, nil
}

func (r *Row) parseVesting(val string) error {
	f := strings.Split(val, ",")
	if len(f) != 3 {
		return ErrBadRow
	}
	v, ok := parseUgnot(f[0])
	if !ok {
		return ErrBadRow
	}
	start, err1 := strconv.ParseInt(f[1], 10, 64)
	end, err2 := strconv.ParseInt(f[2], 10, 64)
	if err1 != nil || err2 != nil {
		return ErrBadRow
	}
	r.Vesting, r.Start, r.End = v, start, end
	return nil
}

// Vested is what has vested by now. It equals tm2's VestingSchedule.VestedCoins,
// floor(amount*elapsed/span), computed without overflow by splitting amount into a
// quotient and remainder of span (both partial products fit in int64).
func (r Row) Vested(now int64) int64 {
	if r.Vesting == 0 {
		return 0
	}
	if now >= r.End {
		return r.Vesting
	}
	if r.Delayed || now <= r.Start {
		return 0
	}
	elapsed, span := now-r.Start, r.End-r.Start
	q, rem := r.Vesting/span, r.Vesting%span
	return q*elapsed + rem*elapsed/span
}

// Locked is what the chain still refuses to let the account transfer at now.
func (r Row) Locked(now int64) int64 { return r.Vesting - r.Vested(now) }

// Spendable is what an account holding balance can transfer at now. Gas can be paid
// out of locked coins, so balance may already sit below Locked; then nothing moves.
func (r Row) Spendable(balance, now int64) int64 {
	locked := r.Locked(now)
	if balance <= locked {
		return 0
	}
	return balance - locked
}

// ThawedBetween is how much unlocks in the window [from, to].
func (r Row) ThawedBetween(from, to int64) int64 {
	if to <= from {
		return 0
	}
	return r.Vested(to) - r.Vested(from)
}

// FullyVestedAt is when nothing is locked any more (0 if nothing ever was).
func (r Row) FullyVestedAt() int64 {
	if r.Vesting == 0 {
		return 0
	}
	return r.End
}

// PermilleVested is the vested share of the schedule in tenths of a percent.
func (r Row) PermilleVested(now int64) int64 {
	if r.Vesting == 0 {
		return 1000
	}
	v := r.Vested(now)
	q, rem := v/r.Vesting, v%r.Vesting
	return q*1000 + rem*1000/r.Vesting
}

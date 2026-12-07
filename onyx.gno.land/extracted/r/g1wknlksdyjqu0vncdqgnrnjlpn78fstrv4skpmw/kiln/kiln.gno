package kiln

// Kiln — a vesting vault whose schedule is a linear function of block height.
//
// A grant is created once, as (total, start, cliff, end), and the beneficiary
// can withdraw whatever has vested so far, as often as they like. Three details
// decide whether the number the contract reports is a number the schedule
// supports, and each of them has a test:
//
//   * the interpolation must be integer arithmetic that cannot overflow. total
//     times elapsed overflows int64 long before a grant gets large, so the
//     multiply-then-divide is done in two steps (quotient, then remainder) that
//     stay inside int64 for any total and any height.
//   * the cliff withholds, it does not reset. Nothing vests before the cliff,
//     but the amount that vests at the cliff is measured from start, not from
//     the cliff — otherwise a one-year cliff on a four-year grant would shorten
//     the whole schedule by a year.
//   * a claim pays the delta between what has vested and what was already
//     claimed. Paying "vested" again would let a beneficiary drain the vault by
//     claiming twice in the same block.
//
// Heights are absolute block heights, read with runtime.ChainHeight(); the vault
// stores no clock of its own, so a claim is reproducible from the chain alone.

import (
	"strconv"

	"chain/runtime"
	"chain/runtime/unsafe"
)

// Grant is one vesting schedule. Start, Cliff and End are absolute heights.
type Grant struct {
	Granter     string
	Beneficiary string
	Label       string
	Total       int64
	Start       int64
	Cliff       int64
	End         int64
	Claimed     int64
}

var grants []Grant

// Create opens a grant and returns its id. The caller is the granter; the
// beneficiary holds the vesting right. The schedule must be well formed:
// 0 <= start <= cliff < end, so the denominator below is never zero.
func Create(cur realm, beneficiary, label string, total, start, cliff, end int64) int {
	if beneficiary == "" {
		panic("kiln: empty beneficiary")
	}
	if total <= 0 {
		panic("kiln: total must be positive")
	}
	if start < 0 || cliff < start || end <= cliff {
		panic("kiln: need 0 <= start <= cliff < end")
	}
	grants = append(grants, Grant{
		Granter:     unsafe.CurrentRealm().Address().String(),
		Beneficiary: beneficiary,
		Label:       label,
		Total:       total,
		Start:       start,
		Cliff:       cliff,
		End:         end,
	})
	return len(grants) - 1
}

func mustGrant(id int) {
	if id < 0 || id >= len(grants) {
		panic("kiln: no such grant: " + strconv.Itoa(id))
	}
}

// mulDiv returns floor(a*b/c) for a >= 0, b >= 0, c > 0 without computing a*b.
// Writing a = q*c + r gives a*b/c = q*b + r*b/c; r < c, so r*b stays small as
// long as c*b fits in int64, which holds for every height a chain can reach.
func mulDiv(a, b, c int64) int64 {
	q := a / c
	r := a % c
	return q*b + (r*b)/c
}

// vestedOf is the only place the schedule is interpreted.
func vestedOf(g Grant, h int64) int64 {
	if h < g.Cliff {
		return 0
	}
	if h >= g.End {
		return g.Total
	}
	return mulDiv(g.Total, h-g.Start, g.End-g.Start)
}

// Claim moves the vested-but-unclaimed amount to the beneficiary and returns it.
// Only the beneficiary may claim; claiming twice in one block pays the second
// time nothing rather than the whole vested amount again.
func Claim(cur realm, id int) int64 {
	mustGrant(id)
	if unsafe.CurrentRealm().Address().String() != grants[id].Beneficiary {
		panic("kiln: only the beneficiary can claim")
	}
	pay := vestedOf(grants[id], runtime.ChainHeight()) - grants[id].Claimed
	if pay <= 0 {
		panic("kiln: nothing vested to claim")
	}
	grants[id].Claimed += pay
	return pay
}

// ---- reads ----------------------------------------------------------------

func GrantCount() int { return len(grants) }

func GranterOf(id int) string {
	if id < 0 || id >= len(grants) {
		return ""
	}
	return grants[id].Granter
}

func BeneficiaryOf(id int) string {
	if id < 0 || id >= len(grants) {
		return ""
	}
	return grants[id].Beneficiary
}

func LabelOf(id int) string {
	if id < 0 || id >= len(grants) {
		return ""
	}
	return grants[id].Label
}

func TotalOf(id int) int64 {
	if id < 0 || id >= len(grants) {
		return 0
	}
	return grants[id].Total
}

func ClaimedOf(id int) int64 {
	if id < 0 || id >= len(grants) {
		return 0
	}
	return grants[id].Claimed
}

func StartOf(id int) int64 {
	if id < 0 || id >= len(grants) {
		return 0
	}
	return grants[id].Start
}

func CliffOf(id int) int64 {
	if id < 0 || id >= len(grants) {
		return 0
	}
	return grants[id].Cliff
}

func EndOf(id int) int64 {
	if id < 0 || id >= len(grants) {
		return 0
	}
	return grants[id].End
}

// VestedAt is the schedule evaluated at an arbitrary height, so the amount can
// be checked without waiting for the chain to reach it.
func VestedAt(id int, h int64) int64 {
	if id < 0 || id >= len(grants) {
		return 0
	}
	return vestedOf(grants[id], h)
}

// Vested is the schedule at the current block height.
func Vested(id int) int64 {
	if id < 0 || id >= len(grants) {
		return 0
	}
	return vestedOf(grants[id], runtime.ChainHeight())
}

// Claimable is what Claim would pay right now.
func Claimable(id int) int64 {
	if id < 0 || id >= len(grants) {
		return 0
	}
	v := vestedOf(grants[id], runtime.ChainHeight()) - grants[id].Claimed
	if v < 0 {
		return 0
	}
	return v
}

// ---- view -----------------------------------------------------------------

func short(a string) string {
	if len(a) <= 12 {
		return a
	}
	return a[:6] + "…" + a[len(a)-4:]
}

func Render(path string) string {
	s := "# Kiln\n\nA vesting vault measured in block heights. Nothing vests before the\n"
	s += "cliff; after it, the vested amount is linear from the start height, not\n"
	s += "from the cliff, and a claim pays only what was not already claimed.\n\n"
	s += "* grants: " + strconv.Itoa(len(grants)) + "\n\n"
	if len(grants) == 0 {
		s += "No grants yet.\n"
		return s
	}
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || id < 0 || id >= len(grants) {
			s += "No grant `" + path + "`.\n"
			return s
		}
		g := grants[id]
		s += "## grant " + strconv.Itoa(id) + " — " + g.Label + "\n\n"
		s += "* granter: " + g.Granter + "\n"
		s += "* beneficiary: " + g.Beneficiary + "\n"
		s += "* total: " + strconv.FormatInt(g.Total, 10) + "\n"
		s += "* start / cliff / end: " + strconv.FormatInt(g.Start, 10) + " / " +
			strconv.FormatInt(g.Cliff, 10) + " / " + strconv.FormatInt(g.End, 10) + "\n"
		s += "* vested now: " + strconv.FormatInt(vestedOf(g, runtime.ChainHeight()), 10) + "\n"
		s += "* claimed: " + strconv.FormatInt(g.Claimed, 10) + "\n"
		return s
	}
	s += "| grant | label | total | start | cliff | end | vested | claimed |\n"
	s += "| --- | --- | --- | --- | --- | --- | --- | --- |\n"
	h := runtime.ChainHeight()
	for id := 0; id < len(grants); id++ {
		g := grants[id]
		s += "| " + strconv.Itoa(id) + " | " + g.Label + " | " +
			strconv.FormatInt(g.Total, 10) + " | " + strconv.FormatInt(g.Start, 10) + " | " +
			strconv.FormatInt(g.Cliff, 10) + " | " + strconv.FormatInt(g.End, 10) + " | " +
			strconv.FormatInt(vestedOf(g, h), 10) + " | " +
			strconv.FormatInt(g.Claimed, 10) + " |\n"
	}
	s += "\nBeneficiary " + short(grants[0].Beneficiary) + " on grant 0; vested is computed from the\n"
	s += "chain height of the block that asks, never from a stored timestamp.\n"
	return s
}

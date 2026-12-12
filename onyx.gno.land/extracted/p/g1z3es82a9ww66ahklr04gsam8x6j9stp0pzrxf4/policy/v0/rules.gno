// Package policy parses and canonicalizes the grant rules string an owner signs.
package policy

import (
	"strconv"
	"strings"
)

// Rules is the parsed constraint set. Zero means unset for every numeric field
// except Budget. Max already folds max_per_call.
type Rules struct {
	Budget       int64
	PeriodBudget int64
	Min          int64
	Max          int64
	ApproveAbove int64
	SubMax       int64
	Period       string // hour | day | week
	Recurrence   int
	Payees       []string // input order; addresses or gno.land/r/ paths
	Charge       []string // input order; realm payees allowed to pull via Charge; subset of Payees
	NotBefore    int64
	Expires      int64
}

// PeriodSeconds returns the window length in seconds, 0 for an unknown period.
func PeriodSeconds(p string) int64 {
	switch p {
	case "hour":
		return 3600
	case "day":
		return 86400
	case "week":
		return 604800
	}
	return 0
}

// String is the canonical form: only canonical keys (never max_per_call), keys
// sorted, zero-valued optionals omitted, payees and charge in input order.
// Parse(String()) yields an equal Rules.
func (m Rules) String() string {
	var parts []string
	add := func(k, v string) { parts = append(parts, k+"="+v) }
	addInt := func(k string, v int64) {
		if v != 0 {
			add(k, strconv.FormatInt(v, 10))
		}
	}
	addInt("approve_above", m.ApproveAbove)
	add("budget", strconv.FormatInt(m.Budget, 10))
	if len(m.Charge) > 0 {
		add("charge", strings.Join(m.Charge, ","))
	}
	addInt("expires", m.Expires)
	addInt("max", m.Max)
	addInt("min", m.Min)
	addInt("not_before", m.NotBefore)
	add("payees", strings.Join(m.Payees, ","))
	add("period", m.Period)
	addInt("period_budget", m.PeriodBudget)
	addInt("recurrence", int64(m.Recurrence))
	addInt("sub_max", m.SubMax)
	return strings.Join(parts, ";")
}

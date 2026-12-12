package policy

import (
	"errors"
	"strconv"
	"strings"
)

const realmPrefix = "gno.land/r/"

var knownKeys = map[string]bool{
	"budget": true, "period": true, "period_budget": true, "recurrence": true,
	"min": true, "max": true, "max_per_call": true, "payees": true,
	"approve_above": true, "sub_max": true, "not_before": true, "expires": true,
	"charge": true,
}

func perr(key, reason string) error {
	return errors.New("policy: " + key + ": " + reason)
}

func isDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func parseInt(key, v string) (int64, error) {
	if strings.HasPrefix(v, "-") && isDigits(v[1:]) {
		return 0, perr(key, "negative")
	}
	if !isDigits(v) {
		return 0, perr(key, "invalid integer")
	}
	n, err := strconv.ParseInt(v, 10, 64)
	if err != nil {
		return 0, perr(key, "invalid integer")
	}
	return n, nil
}

// ValidPayee reports whether p is a g1 address or a gno.land/r/ realm path.
func ValidPayee(p string) bool { return validPayee(p) }

func validPayee(p string) bool {
	if strings.HasPrefix(p, realmPrefix) {
		rest := p[len(realmPrefix):]
		for _, seg := range strings.Split(rest, "/") {
			if seg == "" || seg == ".." {
				return false
			}
		}
		for i := 0; i < len(rest); i++ {
			c := rest[i]
			ok := c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '.' || c == '-' || c == '/'
			if !ok {
				return false
			}
		}
		return true
	}
	return address(p).IsValid()
}

// Parse validates and decodes a `key=value;key=value` rules string.
func Parse(s string) (Rules, error) {
	var r Rules
	if strings.ContainsAny(s, " \t\n\r") {
		return r, errors.New("policy: spaces not allowed")
	}
	raw := map[string]string{}
	if s != "" {
		for _, entry := range strings.Split(s, ";") {
			if entry == "" {
				return r, errors.New("policy: empty entry")
			}
			i := strings.Index(entry, "=")
			if i < 0 {
				return r, perr(entry, "missing value")
			}
			k, v := entry[:i], entry[i+1:]
			if !knownKeys[k] {
				return r, perr(k, "unknown key")
			}
			if _, dup := raw[k]; dup {
				return r, perr(k, "duplicate key")
			}
			if v == "" {
				return r, perr(k, "empty value")
			}
			raw[k] = v
		}
	}

	ints := map[string]int64{}
	for _, k := range []string{"budget", "period_budget", "min", "max", "max_per_call", "approve_above", "sub_max", "not_before", "expires"} {
		if v, ok := raw[k]; ok {
			n, err := parseInt(k, v)
			if err != nil {
				return r, err
			}
			ints[k] = n
		}
	}

	if _, ok := raw["budget"]; !ok {
		return r, perr("budget", "required")
	}
	if ints["budget"] <= 0 {
		return r, perr("budget", "must be > 0")
	}
	r.Budget = ints["budget"]

	if v, ok := raw["recurrence"]; ok {
		n, err := parseInt("recurrence", v)
		if err != nil {
			return r, err
		}
		if n < 1 || int64(int(n)) != n {
			return r, perr("recurrence", "must be >= 1")
		}
		r.Recurrence = int(n)
	}

	r.Period = "day"
	if v, ok := raw["period"]; ok {
		if PeriodSeconds(v) == 0 {
			return r, perr("period", "must be hour, day or week")
		}
		r.Period = v
	}

	r.Min = ints["min"]
	r.Max = ints["max"]
	if mpc, ok := ints["max_per_call"]; ok && (r.Max == 0 || mpc < r.Max) {
		r.Max = mpc
	}
	if r.Max != 0 && r.Min > r.Max {
		return r, perr("min", "must be <= max")
	}

	r.ApproveAbove = ints["approve_above"]
	if r.ApproveAbove != 0 {
		if r.Max != 0 {
			if r.ApproveAbove >= r.Max {
				return r, perr("approve_above", "must be < max")
			}
		} else if r.ApproveAbove >= r.Budget {
			return r, perr("approve_above", "must be < budget")
		}
	}

	r.PeriodBudget = ints["period_budget"]
	if r.PeriodBudget > r.Budget {
		return r, perr("period_budget", "must be <= budget")
	}
	r.SubMax = ints["sub_max"]
	if r.SubMax > r.Budget {
		return r, perr("sub_max", "must be <= budget")
	}

	r.NotBefore = ints["not_before"]
	r.Expires = ints["expires"]
	if r.NotBefore != 0 && r.Expires != 0 && r.Expires <= r.NotBefore {
		return r, perr("expires", "must be > not_before")
	}

	pv, ok := raw["payees"]
	if !ok {
		return r, perr("payees", "required")
	}
	seen := map[string]bool{}
	for _, p := range strings.Split(pv, ",") {
		if !validPayee(p) {
			return r, perr("payees", "invalid payee "+p)
		}
		if seen[p] {
			return r, perr("payees", "duplicate payee "+p)
		}
		seen[p] = true
		r.Payees = append(r.Payees, p)
	}
	if cv, ok := raw["charge"]; ok {
		cseen := map[string]bool{}
		for _, p := range strings.Split(cv, ",") {
			if !strings.HasPrefix(p, realmPrefix) || !validPayee(p) {
				return r, perr("charge", "not a realm payee "+p)
			}
			if !seen[p] {
				return r, perr("charge", "not in payees "+p)
			}
			if cseen[p] {
				return r, perr("charge", "duplicate payee "+p)
			}
			cseen[p] = true
			r.Charge = append(r.Charge, p)
		}
	}
	return r, nil
}

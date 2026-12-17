package policy

import "errors"

func nerr(reason string) error {
	return errors.New("policy: narrow: " + reason)
}

// Narrow checks that child is no broader than parent.
func Narrow(parent, child Rules) error {
	if parent.SubMax == 0 {
		return nerr("delegation not allowed")
	}
	if child.Budget > parent.SubMax {
		return nerr("budget exceeds parent sub_max")
	}
	allowed := map[string]bool{}
	for _, p := range parent.Payees {
		allowed[p] = true
	}
	for _, p := range child.Payees {
		if !allowed[p] {
			return nerr("payee not allowed by parent: " + p)
		}
	}
	pull := map[string]bool{}
	for _, p := range parent.Charge {
		pull[p] = true
	}
	for _, p := range child.Charge {
		if !pull[p] {
			return nerr("charge payee not allowed by parent: " + p)
		}
	}
	if parent.Max > 0 && (child.Max == 0 || child.Max > parent.Max) {
		return nerr("max exceeds parent max")
	}
	if parent.Expires > 0 && child.Expires > parent.Expires {
		return nerr("expires after parent expires")
	}
	if child.SubMax > parent.SubMax {
		return nerr("sub_max exceeds parent sub_max")
	}
	return nil
}

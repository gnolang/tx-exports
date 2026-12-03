package bastion

import (
	"chain"
)

// CallerPolicy governs whether a role or action may be invoked by an EOA user,
// by a crossing smart-contract realm, or by either.
//
// This leverages Gno's explicit interrealm model (`rlm.Previous().IsUserCall()`)
// to prevent confused-deputy and unauthorized cross-realm delegation bugs.
type CallerPolicy uint8

const (
	// PolicyAny permits both direct user calls (EOA) and cross-realm calls.
	PolicyAny CallerPolicy = iota
	// PolicyUserOnly requires rlm.Previous().IsUserCall() == true (direct EOA).
	PolicyUserOnly
	// PolicyRealmOnly requires rlm.Previous().IsUserCall() == false (contract realm).
	PolicyRealmOnly
)

// String returns a human-readable label for the CallerPolicy.
func (p CallerPolicy) String() string {
	switch p {
	case PolicyAny:
		return "ANY"
	case PolicyUserOnly:
		return "USER_ONLY"
	case PolicyRealmOnly:
		return "REALM_ONLY"
	default:
		return "UNKNOWN"
	}
}

// ParseCallerPolicy parses a string label into a CallerPolicy.
func ParseCallerPolicy(s string) (CallerPolicy, bool) {
	switch s {
	case "ANY", "any":
		return PolicyAny, true
	case "USER_ONLY", "user_only":
		return PolicyUserOnly, true
	case "REALM_ONLY", "realm_only":
		return PolicyRealmOnly, true
	default:
		return PolicyAny, false
	}
}

// callerFrame holds the verified identity and origin kind extracted from a
// runtime-validated crossing realm frame.
type callerFrame struct {
	addr       address
	isUserCall bool
}

// verifyCaller validates that rlm is the caller realm's own `cur` frame
// (preventing spoofed realm arguments) and extracts the previous frame's
// address and user-call flag.
// Note: `_ int` precedes `rlm realm` so GnoVM treats this as a non-crossing
// helper rather than a crossing function.
func verifyCaller(_ int, rlm realm) (callerFrame, error) {
	if !rlm.IsCurrent() {
		return callerFrame{}, ErrInvalidRealmContext
	}
	return callerFrame{
		addr:       rlm.Previous().Address(),
		isUserCall: rlm.Previous().IsUserCall(),
	}, nil
}

// SetRolePolicy sets the CallerPolicy for a role.
// Only an account with the role's admin role (or RoleAdmin) may update it.
func (g *Guard) SetRolePolicy(_ int, rlm realm, role string, policy CallerPolicy) error {
	if g == nil {
		return ErrNilGuard
	}
	if role == "" {
		return ErrInvalidRole
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return err
	}
	adminRole := g.GetRoleAdmin(role)
	if err := g.checkRoleFrame(cf, adminRole); err != nil {
		return err
	}
	g.rolePolicies.Set(role, policy)
	chain.Emit(
		EventPolicyUpdated,
		"role", role,
		"policy", policy.String(),
		"by", cf.addr.String(),
	)
	return nil
}

// GetRolePolicy returns the configured CallerPolicy for a role (defaults to PolicyAny).
func (g *Guard) GetRolePolicy(role string) CallerPolicy {
	if g == nil {
		return PolicyAny
	}
	if v := g.rolePolicies.Get(role); v != nil {
		return v.(CallerPolicy)
	}
	return PolicyAny
}

// checkCallerPolicy verifies that the caller frame satisfies the given policy.
func checkCallerPolicy(cf callerFrame, policy CallerPolicy) error {
	switch policy {
	case PolicyAny:
		return nil
	case PolicyUserOnly:
		if !cf.isUserCall {
			return ErrCallerPolicyViolation
		}
		return nil
	case PolicyRealmOnly:
		if cf.isUserCall {
			return ErrCallerPolicyViolation
		}
		return nil
	default:
		return ErrCallerPolicyViolation
	}
}

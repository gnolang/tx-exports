package stoptag

import "strings"

// Role is a bit set of StopTag roles. One address may hold several roles; the
// same-signer rule in ClearRepair still keeps a repair and its clearance with
// two different signers.
type Role uint8

const (
	RoleAdmin      Role = 1 << iota // registers assets and grants staff roles; fixed (adminAddress)
	RoleDesk                        // issues available assets and puts assets on hold
	RoleMaintainer                  // records the repair of a held asset
	RoleInspector                   // clears a recorded repair revision it did not record
)

// adminAddress is the StopTag admin: the stoptag-admin wallet, which also
// deploys the realm and owns its address namespace (see gnomod.toml). It is a
// constant rather than captured from the deployer in init(), so the admin is
// fixed in reviewable source. The admin can also hold the desk role.
const adminAddress = address("g1eu99wwrf3ahhg9r36pf3rdcfj22x9pjrzuezpq")

// staffMember is one address and the staff roles the admin granted it.
type staffMember struct {
	Addr  address
	Roles Role
}

// staff lists staff role holders in grant order, at most MaxStaff entries.
var staff []staffMember

// String returns the role names in r, comma-separated, e.g. "admin,desk".
func (r Role) String() string {
	var names []string
	if r&RoleAdmin != 0 {
		names = append(names, "admin")
	}
	if r&RoleDesk != 0 {
		names = append(names, "desk")
	}
	if r&RoleMaintainer != 0 {
		names = append(names, "maintainer")
	}
	if r&RoleInspector != 0 {
		names = append(names, "inspector")
	}
	return strings.Join(names, ",")
}

// ParseRole maps a GrantRole or RevokeRole argument to a staff role. Only
// "desk", "maintainer" and "inspector" are grantable; the admin is fixed.
func ParseRole(s string) (Role, bool) {
	switch s {
	case "desk":
		return RoleDesk, true
	case "maintainer":
		return RoleMaintainer, true
	case "inspector":
		return RoleInspector, true
	default:
		return 0, false
	}
}

// callerOf returns the signer of the current call. Every exported write starts
// with it. Only a direct user call is accepted (gnokey maketx call, or maketx
// run where it is enabled); a call relayed by another realm is rejected, so no
// realm can borrow a staff member's authority. Roles are therefore derived
// from the signer, never from an argument or from the transaction origin.
func callerOf(cur realm) address {
	if !cur.IsCurrent() {
		panic(ErrInvalidRealm)
	}
	prev := cur.Previous()
	if !prev.IsUser() {
		panic(ErrCallerNotUser)
	}
	return prev.Address()
}

// rolesOf returns every role addr holds, including the fixed admin role.
func rolesOf(addr address) Role {
	var r Role
	if addr == adminAddress {
		r |= RoleAdmin
	}
	for _, m := range staff {
		if m.Addr == addr {
			r |= m.Roles
			break
		}
	}
	return r
}

// hasRole reports whether addr holds role.
func hasRole(addr address, role Role) bool {
	return rolesOf(addr)&role != 0
}

// requireRole panics with the role's error unless addr holds role.
func requireRole(addr address, role Role) {
	if hasRole(addr, role) {
		return
	}
	switch role {
	case RoleAdmin:
		panic(ErrNotAdmin)
	case RoleDesk:
		panic(ErrNotDesk)
	case RoleMaintainer:
		panic(ErrNotMaintainer)
	case RoleInspector:
		panic(ErrNotInspector)
	default:
		panic(ErrInvalidRole)
	}
}

// staffIndex returns the position of addr in staff, or -1. addr must be
// canonical (see canonicalAddress).
func staffIndex(addr address) int {
	for i, m := range staff {
		if m.Addr == addr {
			return i
		}
	}
	return -1
}

// canonicalAddress returns addr in the lowercase bech32 form that signer
// addresses always have, and false when addr is not a valid address. Bech32
// also accepts the all-uppercase spelling of the same address; stored as
// given, that spelling would never match its signer, so a grant would not
// take effect and a revoke would silently miss. Normalize every address
// argument with it before storing or comparing (GrantRole, RevokeRole, and
// Issue's borrower).
func canonicalAddress(addr address) (address, bool) {
	if !addr.IsValid() {
		return "", false
	}
	return address(strings.ToLower(addr.String())), true
}

// GrantRole gives addr one staff role: "desk", "maintainer" or "inspector".
// Only the admin may call it. Granting a role addr already holds is a no-op.
// A new address is refused once MaxStaff addresses hold roles.
func GrantRole(cur realm, addr address, role string) {
	caller := callerOf(cur)
	requireRole(caller, RoleAdmin)
	r, ok := ParseRole(role)
	if !ok {
		panic(ErrInvalidRole)
	}
	addr, ok = canonicalAddress(addr)
	if !ok {
		panic(ErrInvalidAddress)
	}
	if i := staffIndex(addr); i >= 0 {
		staff[i].Roles |= r
		return
	}
	if len(staff) >= MaxStaff {
		panic(ErrStaffLimit)
	}
	staff = append(staff, staffMember{Addr: addr, Roles: r})
}

// RevokeRole removes one staff role from addr. Only the admin may call it.
// Revoking a role addr does not hold is a no-op; an address left with no
// roles is removed from the staff list. Records already made by addr (for
// example a pending repair) stay valid.
func RevokeRole(cur realm, addr address, role string) {
	caller := callerOf(cur)
	requireRole(caller, RoleAdmin)
	r, ok := ParseRole(role)
	if !ok {
		panic(ErrInvalidRole)
	}
	addr, ok = canonicalAddress(addr)
	if !ok {
		panic(ErrInvalidAddress)
	}
	i := staffIndex(addr)
	if i < 0 {
		return
	}
	staff[i].Roles &^= r
	if staff[i].Roles == 0 {
		staff = append(staff[:i], staff[i+1:]...)
	}
}

// RolesOf returns the roles addr holds, comma-separated ("" for none or for
// an invalid address). Read-only: query it with vm/qeval, no transaction
// needed.
func RolesOf(addr address) string {
	addr, ok := canonicalAddress(addr)
	if !ok {
		return ""
	}
	return rolesOf(addr).String()
}

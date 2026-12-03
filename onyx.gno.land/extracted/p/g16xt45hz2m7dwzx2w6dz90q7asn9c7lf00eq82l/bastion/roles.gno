package bastion

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Standard built-in roles. Realms may also define arbitrary custom roles.
const (
	RoleAdmin    = "ADMIN"
	RoleGuardian = "GUARDIAN"
	RoleProposer = "PROPOSER"
	RoleExecutor = "EXECUTOR"
)

// RoleGrant stores metadata about a single account's assignment to a role.
type RoleGrant struct {
	Account   address
	Role      string
	GrantedBy address
	GrantedAt int64 // unix seconds
	ExpiresAt int64 // unix seconds; 0 means no expiration
}

// IsExpired reports whether the role grant has expired at nowUnix.
func (rg *RoleGrant) IsExpired(nowUnix int64) bool {
	if rg == nil {
		return true
	}
	if rg.ExpiresAt <= 0 {
		return false
	}
	return nowUnix >= rg.ExpiresAt
}

// roleMembersTree returns or initializes the AVL tree of members for a role.
func (g *Guard) roleMembersTree(role string, create bool) *avl.Tree {
	if v := g.roles.Get(role); v != nil {
		return v.(*avl.Tree)
	}
	if !create {
		return nil
	}
	t := avl.NewTree()
	g.roles.Set(role, t)
	return t
}

// GetRoleAdmin returns the admin role responsible for managing `role`.
// Defaults to RoleAdmin if not explicitly configured.
func (g *Guard) GetRoleAdmin(role string) string {
	if g == nil {
		return RoleAdmin
	}
	if v := g.roleAdmins.Get(role); v != nil {
		return v.(string)
	}
	return RoleAdmin
}

// SetRoleAdmin configures `adminRole` as the managing role for `role`.
// Only RoleAdmin may restructure the role hierarchy.
func (g *Guard) SetRoleAdmin(_ int, rlm realm, role, adminRole string) error {
	if g == nil {
		return ErrNilGuard
	}
	if role == "" || adminRole == "" {
		return ErrInvalidRole
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return err
	}
	if err := g.checkRoleFrame(cf, RoleAdmin); err != nil {
		return err
	}
	g.roleAdmins.Set(role, adminRole)
	chain.Emit(
		EventRoleAdminChanged,
		"role", role,
		"admin_role", adminRole,
		"by", cf.addr.String(),
	)
	return nil
}

// HasRole reports whether `addr` currently holds an unexpired `role`.
func (g *Guard) HasRole(role string, addr address) bool {
	if g == nil || role == "" || !addr.IsValid() {
		return false
	}
	t := g.roleMembersTree(role, false)
	if t == nil {
		return false
	}
	v := t.Get(addr.String())
	if v == nil {
		return false
	}
	grant := v.(*RoleGrant)
	return !grant.IsExpired(time.Now().Unix())
}

// GetRoleGrant returns the RoleGrant record for (role, addr), if present.
func (g *Guard) GetRoleGrant(role string, addr address) (*RoleGrant, bool) {
	if g == nil || role == "" || !addr.IsValid() {
		return nil, false
	}
	t := g.roleMembersTree(role, false)
	if t == nil {
		return nil, false
	}
	v := t.Get(addr.String())
	if v == nil {
		return nil, false
	}
	return v.(*RoleGrant), true
}

// checkRoleFrame verifies that cf.addr holds `role` (unexpired) AND
// satisfies the role's configured CallerPolicy.
func (g *Guard) checkRoleFrame(cf callerFrame, role string) error {
	addr := cf.addr
	t := g.roleMembersTree(role, false)
	if t == nil {
		return ErrUnauthorized
	}
	v := t.Get(addr.String())
	if v == nil {
		return ErrUnauthorized
	}
	grant := v.(*RoleGrant)
	if grant.IsExpired(time.Now().Unix()) {
		return ErrRoleExpired
	}
	policy := g.GetRolePolicy(role)
	return checkCallerPolicy(cf, policy)
}

// CheckRole verifies that the caller of `rlm` (i.e. `rlm.Previous()`) holds an
// active `role` and satisfies that role's CallerPolicy.
func (g *Guard) CheckRole(_ int, rlm realm, role string) error {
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
	return g.checkRoleFrame(cf, role)
}

// AssertRole panics if CheckRole returns an error.
func (g *Guard) AssertRole(_ int, rlm realm, role string) {
	if err := g.CheckRole(0, rlm, role); err != nil {
		panic(err)
	}
}

// GrantRole grants `role` permanently (no expiration) to `account`.
func (g *Guard) GrantRole(_ int, rlm realm, role string, account address) error {
	return g.GrantRoleWithExpiry(0, rlm, role, account, 0)
}

// GrantRoleWithExpiry grants `role` to `account` until `expiresAtUnix` (0 = permanent).
func (g *Guard) GrantRoleWithExpiry(_ int, rlm realm, role string, account address, expiresAtUnix int64) error {
	if g == nil {
		return ErrNilGuard
	}
	if role == "" {
		return ErrInvalidRole
	}
	if !account.IsValid() {
		return ErrInvalidAddress
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return err
	}
	adminRole := g.GetRoleAdmin(role)
	if err := g.checkRoleFrame(cf, adminRole); err != nil {
		return err
	}
	now := time.Now().Unix()
	grant := &RoleGrant{
		Account:   account,
		Role:      role,
		GrantedBy: cf.addr,
		GrantedAt: now,
		ExpiresAt: expiresAtUnix,
	}
	t := g.roleMembersTree(role, true)
	t.Set(account.String(), grant)
	chain.Emit(
		EventRoleGranted,
		"role", role,
		"account", account.String(),
		"by", cf.addr.String(),
		"expires_at", strconv.FormatInt(expiresAtUnix, 10),
	)
	return nil
}

// activeRoleCount counts unexpired holders of `role`.
func (g *Guard) activeRoleCount(role string) int {
	t := g.roleMembersTree(role, false)
	if t == nil {
		return 0
	}
	now := time.Now().Unix()
	count := 0
	t.Iterate("", "", func(_ string, v any) bool {
		if !v.(*RoleGrant).IsExpired(now) {
			count++
		}
		return false
	})
	return count
}

// RevokeRole revokes `role` from `account`. Prevents removing the last active RoleAdmin.
func (g *Guard) RevokeRole(_ int, rlm realm, role string, account address) error {
	if g == nil {
		return ErrNilGuard
	}
	if role == "" {
		return ErrInvalidRole
	}
	if !account.IsValid() {
		return ErrInvalidAddress
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return err
	}
	adminRole := g.GetRoleAdmin(role)
	if err := g.checkRoleFrame(cf, adminRole); err != nil {
		return err
	}
	if role == RoleAdmin && g.HasRole(RoleAdmin, account) && g.activeRoleCount(RoleAdmin) <= 1 {
		return ErrCannotRemoveLastAdmin
	}
	t := g.roleMembersTree(role, false)
	if t != nil {
		t.Remove(account.String())
	}
	chain.Emit(
		EventRoleRevoked,
		"role", role,
		"account", account.String(),
		"by", cf.addr.String(),
	)
	return nil
}

// RenounceRole lets the caller voluntarily drop their own `role`.
// Prevents dropping the last active RoleAdmin to avoid permanently bricking governance.
func (g *Guard) RenounceRole(_ int, rlm realm, role string) error {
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
	caller := cf.addr
	if !g.HasRole(role, caller) {
		return ErrUnauthorized
	}
	if role == RoleAdmin && g.activeRoleCount(RoleAdmin) <= 1 {
		return ErrCannotRemoveLastAdmin
	}
	t := g.roleMembersTree(role, false)
	if t != nil {
		t.Remove(caller.String())
	}
	chain.Emit(
		EventRoleRevoked,
		"role", role,
		"account", caller.String(),
		"by", caller.String(),
	)
	return nil
}

// ListRoles returns all registered role names in deterministic lexicographic order.
func (g *Guard) ListRoles() []string {
	if g == nil {
		return nil
	}
	out := make([]string, 0, g.roles.Size())
	g.roles.Iterate("", "", func(key string, _ any) bool {
		out = append(out, key)
		return false
	})
	return out
}

// ListRoleMembers returns all active (unexpired) grants for `role`.
func (g *Guard) ListRoleMembers(role string) []*RoleGrant {
	if g == nil {
		return nil
	}
	t := g.roleMembersTree(role, false)
	if t == nil {
		return nil
	}
	now := time.Now().Unix()
	out := make([]*RoleGrant, 0, t.Size())
	t.Iterate("", "", func(_ string, v any) bool {
		rg := v.(*RoleGrant)
		if !rg.IsExpired(now) {
			out = append(out, rg)
		}
		return false
	})
	return out
}

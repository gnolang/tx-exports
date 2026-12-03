// Package bastion provides a composable security and governance primitive for
// Gno.land realms:
//   - Hierarchical RBAC with role expiration and unforgeable realm auth
//   - Gno-native CallerPolicy (UserOnly / RealmOnly / Any) across crossing() frames
//   - Global & per-scope Circuit Breaker (Pausable)
//   - Velocity Rate Limiter with optional automatic circuit-breaker trip
//   - Timelock + M-of-N Multisig operation queue with Guardian emergency cancel
//
// Authority-mutating methods follow the Gno v1.8+ unforgeable realm pattern:
//
//	guard.GrantRole(0, cur, bastion.RoleGuardian, addr)
//
// The caller passes its own `cur` realm; bastion verifies `rlm.IsCurrent()` and
// extracts the principal from `rlm.Previous()`.
package bastion

import (
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Canonical chain.Emit event names.
const (
	EventRoleGranted         = "BastionRoleGranted"
	EventRoleRevoked         = "BastionRoleRevoked"
	EventRoleAdminChanged    = "BastionRoleAdminChanged"
	EventPolicyUpdated       = "BastionPolicyUpdated"
	EventPaused              = "BastionPaused"
	EventUnpaused            = "BastionUnpaused"
	EventRateLimitConfigured = "BastionRateLimitConfigured"
	EventRateLimitTripped    = "BastionRateLimitTripped"
	EventTimelockConfigured  = "BastionTimelockConfigured"
	EventOperationProposed   = "BastionOperationProposed"
	EventOperationApproved   = "BastionOperationApproved"
	EventOperationExecuted   = "BastionOperationExecuted"
	EventOperationCancelled  = "BastionOperationCancelled"
)

// Default timelock parameters.
const (
	DefaultMinDelaySec    int64 = 60        // 1 minute default (configurable for mainnet e.g. 86400)
	DefaultGracePeriodSec int64 = 7 * 86400 // 7 days
	DefaultThreshold      int   = 1
)

// Guard is a self-contained, composable security & governance controller
// designed to be embedded in any Gno.land realm.
type Guard struct {
	name           string
	roles          *avl.Tree // roleName -> *avl.Tree (addr.String() -> *RoleGrant)
	roleAdmins     *avl.Tree // roleName -> adminRoleName (string)
	rolePolicies   *avl.Tree // roleName -> CallerPolicy
	globalPause    PauseState
	scopePauses    *avl.Tree // scope -> *PauseState
	rateLimits     *avl.Tree // scope -> *RateLimit
	minDelaySec    int64
	gracePeriodSec int64
	threshold      int
	opSeq          seqid.ID
	operations     *avl.Tree // seqid.ID.String() -> *Operation
}

// NewGuard creates a new Guard instance bootstrapped with `initialAdmin` holding
// RoleAdmin, RoleGuardian, RoleProposer, and RoleExecutor.
func NewGuard(name string, initialAdmin address) *Guard {
	if !initialAdmin.IsValid() {
		panic(ErrInvalidAddress)
	}
	if name == "" {
		name = "Bastion Guard"
	}
	g := &Guard{
		name:           name,
		roles:          avl.NewTree(),
		roleAdmins:     avl.NewTree(),
		rolePolicies:   avl.NewTree(),
		globalPause:    PauseState{Scope: "GLOBAL"},
		scopePauses:    avl.NewTree(),
		rateLimits:     avl.NewTree(),
		minDelaySec:    DefaultMinDelaySec,
		gracePeriodSec: DefaultGracePeriodSec,
		threshold:      DefaultThreshold,
		operations:     avl.NewTree(),
	}

	now := time.Now().Unix()
	bootstrapRoles := []string{RoleAdmin, RoleGuardian, RoleProposer, RoleExecutor}
	for _, r := range bootstrapRoles {
		t := avl.NewTree()
		t.Set(initialAdmin.String(), &RoleGrant{
			Account:   initialAdmin,
			Role:      r,
			GrantedBy: initialAdmin,
			GrantedAt: now,
			ExpiresAt: 0,
		})
		g.roles.Set(r, t)
	}
	return g
}

// Name returns the human-readable label of this Guard.
func (g *Guard) Name() string {
	if g == nil {
		return ""
	}
	return g.name
}

// RenderSummary returns a clean Markdown security posture summary suitable for
// direct embedding inside any host realm's Render(path) on gnoweb.
func (g *Guard) RenderSummary() string {
	if g == nil {
		return "_Bastion Guard not initialized._\n"
	}
	var sb strings.Builder
	now := time.Now().Unix()

	status := "ACTIVE"
	if g.globalPause.Paused {
		status = "PAUSED (" + g.globalPause.Reason + ")"
	}

	sb.WriteString(ufmt.Sprintf("### Security Posture — %s\n\n", g.name))
	sb.WriteString(ufmt.Sprintf("- **Circuit Breaker:** `%s`\n", status))
	sb.WriteString(ufmt.Sprintf("- **Timelock:** min delay `%ds` | grace `%ds` | threshold `%d` approvals\n",
		g.minDelaySec, g.gracePeriodSec, g.threshold))
	sb.WriteString(ufmt.Sprintf("- **Roles Configured:** `%d` | **Queued Ops:** `%d` | **Rate Limits:** `%d`\n\n",
		g.roles.Size(), g.operations.Size(), g.rateLimits.Size()))

	pausedScopes := g.ListPausedScopes()
	if len(pausedScopes) > 0 {
		sb.WriteString("**Paused Scopes:** ")
		for i, ps := range pausedScopes {
			if i > 0 {
				sb.WriteString(", ")
			}
			sb.WriteString(ufmt.Sprintf("`%s` (%s)", ps.Scope, ps.Reason))
		}
		sb.WriteString("\n\n")
	}

	rls := g.ListRateLimits()
	if len(rls) > 0 {
		sb.WriteString("| Scope | Consumed / Max | Remaining | Window | Auto-Pause |\n")
		sb.WriteString("| :--- | :---: | :---: | :---: | :---: |\n")
		for _, rl := range rls {
			rem := rl.Remaining(now)
			consumed := rl.MaxAmount - rem
			sb.WriteString(ufmt.Sprintf("| `%s` | %d / %d | %d | %ds | %t |\n",
				rl.Scope, consumed, rl.MaxAmount, rem, rl.WindowSec, rl.AutoPause))
		}
		sb.WriteString("\n")
	}

	return sb.String()
}

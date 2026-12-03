package bastion

import (
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	admin    = testutils.TestAddress("admin")
	guardian = testutils.TestAddress("guardian")
	proposer = testutils.TestAddress("proposer")
	executor = testutils.TestAddress("executor")
	attacker = testutils.TestAddress("attacker")
	realmPkg = "gno.land/r/demo/caller_realm"
)

func TestBootstrapAndRoleHierarchy(cur realm, t *testing.T) {
	g := NewGuard("CoreGuard", admin)
	uassert.Equal(t, "CoreGuard", g.Name())
	uassert.True(t, g.HasRole(RoleAdmin, admin))
	uassert.True(t, g.HasRole(RoleGuardian, admin))
	uassert.True(t, g.HasRole(RoleProposer, admin))
	uassert.True(t, g.HasRole(RoleExecutor, admin))
	uassert.False(t, g.HasRole(RoleAdmin, attacker))

	// Grant custom role hierarchy: SECURITY_LEAD manages OPERATOR
	testing.SetRealm(testing.NewUserRealm(admin))
	func(cur realm) {
		urequire.NoError(t, g.GrantRole(0, cur, "SECURITY_LEAD", guardian))
		urequire.NoError(t, g.SetRoleAdmin(0, cur, "OPERATOR", "SECURITY_LEAD"))
	}(cross(cur))

	// Attacker cannot grant OPERATOR
	testing.SetRealm(testing.NewUserRealm(attacker))
	func(cur realm) {
		uassert.ErrorIs(t, g.GrantRole(0, cur, "OPERATOR", attacker), ErrUnauthorized)
	}(cross(cur))

	// SECURITY_LEAD (guardian) CAN grant OPERATOR
	testing.SetRealm(testing.NewUserRealm(guardian))
	func(cur realm) {
		urequire.NoError(t, g.GrantRole(0, cur, "OPERATOR", executor))
	}(cross(cur))
	uassert.True(t, g.HasRole("OPERATOR", executor))

	// Cannot remove last admin
	testing.SetRealm(testing.NewUserRealm(admin))
	func(cur realm) {
		uassert.ErrorIs(t, g.RevokeRole(0, cur, RoleAdmin, admin), ErrCannotRemoveLastAdmin)
		uassert.ErrorIs(t, g.RenounceRole(0, cur, RoleAdmin), ErrCannotRemoveLastAdmin)
	}(cross(cur))
}

func TestRoleExpiration(cur realm, t *testing.T) {
	g := NewGuard("ExpiryGuard", admin)
	now := time.Now().Unix()

	testing.SetRealm(testing.NewUserRealm(admin))
	func(cur realm) {
		// Expires 1 second in the past -> immediately expired
		urequire.NoError(t, g.GrantRoleWithExpiry(0, cur, "TEMP_OP", executor, now-1))
		// Expires 3600 seconds in the future -> active
		urequire.NoError(t, g.GrantRoleWithExpiry(0, cur, "TEMP_OP", proposer, now+3600))
	}(cross(cur))

	uassert.False(t, g.HasRole("TEMP_OP", executor))
	uassert.True(t, g.HasRole("TEMP_OP", proposer))

	testing.SetRealm(testing.NewUserRealm(executor))
	func(cur realm) {
		uassert.ErrorIs(t, g.CheckRole(0, cur, "TEMP_OP"), ErrRoleExpired)
	}(cross(cur))
}

func TestCallerPolicyUserOnlyVsRealmOnly(cur realm, t *testing.T) {
	g := NewGuard("PolicyGuard", admin)
	codeRealm := testing.NewCodeRealm(realmPkg)

	testing.SetRealm(testing.NewUserRealm(admin))
	func(cur realm) {
		urequire.NoError(t, g.GrantRole(0, cur, "HUMAN_OP", proposer))
		urequire.NoError(t, g.GrantRole(0, cur, "HUMAN_OP", codeRealm.Address()))
		urequire.NoError(t, g.SetRolePolicy(0, cur, "HUMAN_OP", PolicyUserOnly))

		urequire.NoError(t, g.GrantRole(0, cur, "CONTRACT_OP", proposer))
		urequire.NoError(t, g.GrantRole(0, cur, "CONTRACT_OP", codeRealm.Address()))
		urequire.NoError(t, g.SetRolePolicy(0, cur, "CONTRACT_OP", PolicyRealmOnly))
	}(cross(cur))

	// EOA passes PolicyUserOnly, fails PolicyRealmOnly
	testing.SetRealm(testing.NewUserRealm(proposer))
	func(cur realm) {
		urequire.NoError(t, g.CheckRole(0, cur, "HUMAN_OP"))
		uassert.ErrorIs(t, g.CheckRole(0, cur, "CONTRACT_OP"), ErrCallerPolicyViolation)
	}(cross(cur))

	// Code realm fails PolicyUserOnly, passes PolicyRealmOnly
	testing.SetRealm(codeRealm)
	func(cur realm) {
		uassert.ErrorIs(t, g.CheckRole(0, cur, "HUMAN_OP"), ErrCallerPolicyViolation)
		urequire.NoError(t, g.CheckRole(0, cur, "CONTRACT_OP"))
	}(cross(cur))
}

func TestUnforgeableRealmContext(cur realm, t *testing.T) {
	g := NewGuard("ForgeGuard", admin)
	testing.SetRealm(testing.NewUserRealm(admin))

	// Capture an outer realm frame and attempt to pass it inside a nested cross(cur)
	outer := cur
	func(cur realm) {
		// `outer.IsCurrent()` is false inside nested `cur`, must be rejected
		uassert.ErrorIs(t, g.GrantRole(0, outer, RoleGuardian, attacker), ErrInvalidRealmContext)
	}(cross(cur))
}

func TestCircuitBreakerAndRateLimiter(cur realm, t *testing.T) {
	g := NewGuard("BreakerGuard", admin)

	testing.SetRealm(testing.NewUserRealm(admin))
	func(cur realm) {
		urequire.NoError(t, g.GrantRole(0, cur, RoleGuardian, guardian))
		urequire.NoError(t, g.SetRateLimit(0, cur, "withdraw", 1000, 3600, true))
	}(cross(cur))

	// Consume within limit
	urequire.NoError(t, g.CheckAndConsume("withdraw", 400))
	urequire.NoError(t, g.CheckAndConsume("withdraw", 500))

	// Exceed limit -> returns ErrRateLimitExceeded AND auto-pauses "withdraw" scope
	uassert.ErrorIs(t, g.CheckAndConsume("withdraw", 200), ErrRateLimitExceeded)
	uassert.True(t, g.IsScopePaused("withdraw"))
	uassert.False(t, g.IsPaused()) // global still active
	uassert.ErrorIs(t, g.CheckNotPaused("withdraw"), ErrScopePaused)
	urequire.NoError(t, g.CheckNotPaused("deposit")) // other scopes unaffected

	// Guardian cannot unpause (admin-only), but Guardian can trigger global pause
	testing.SetRealm(testing.NewUserRealm(guardian))
	func(cur realm) {
		uassert.ErrorIs(t, g.UnpauseScope(0, cur, "withdraw"), ErrUnauthorized)
		urequire.NoError(t, g.Pause(0, cur, "anomaly detected"))
	}(cross(cur))
	uassert.True(t, g.IsPaused())

	// Admin unpauses both global and scope
	testing.SetRealm(testing.NewUserRealm(admin))
	func(cur realm) {
		urequire.NoError(t, g.Unpause(0, cur))
		urequire.NoError(t, g.UnpauseScope(0, cur, "withdraw"))
	}(cross(cur))
	uassert.False(t, g.IsPaused())
	uassert.False(t, g.IsScopePaused("withdraw"))
}

func TestTimelockMultisigLifecycle(cur realm, t *testing.T) {
	g := NewGuard("TimelockGuard", admin)

	testing.SetRealm(testing.NewUserRealm(admin))
	func(cur realm) {
		urequire.NoError(t, g.GrantRole(0, cur, RoleProposer, proposer))
		urequire.NoError(t, g.GrantRole(0, cur, RoleExecutor, executor))
		urequire.NoError(t, g.GrantRole(0, cur, RoleGuardian, guardian))
		// 2-of-N approvals required, min delay 10s, grace 3600s
		urequire.NoError(t, g.SetTimelockConfig(0, cur, 10, 3600, 2))
	}(cross(cur))

	// Propose with delay below minDelay -> rejected
	testing.SetRealm(testing.NewUserRealm(proposer))
	var opID uint64
	func(cur realm) {
		_, err := g.Propose(0, cur, "vault", "withdraw", "500000ugnot", 5)
		uassert.ErrorIs(t, err, ErrInvalidDelay)

		var err2 error
		opID, err2 = g.Propose(0, cur, "vault", "withdraw", "500000ugnot", 10)
		urequire.NoError(t, err2)

		// Proposer already counted as approval #1 -> cannot double approve
		uassert.ErrorIs(t, g.Approve(0, cur, opID), ErrAlreadyApproved)
	}(cross(cur))

	// Execute with only 1/2 approvals -> rejected
	testing.SetRealm(testing.NewUserRealm(executor))
	func(cur realm) {
		_, err := g.MarkExecuted(0, cur, opID)
		uassert.ErrorIs(t, err, ErrInsufficientApprovals)
	}(cross(cur))

	// Second approval by admin -> reaches 2/2
	testing.SetRealm(testing.NewUserRealm(admin))
	func(cur realm) {
		urequire.NoError(t, g.Approve(0, cur, opID))
	}(cross(cur))

	// Execute immediately before delay elapses -> ErrOperationNotReady
	testing.SetRealm(testing.NewUserRealm(executor))
	func(cur realm) {
		_, err := g.MarkExecuted(0, cur, opID)
		uassert.ErrorIs(t, err, ErrOperationNotReady)
	}(cross(cur))

	// Advance chain blocks so time passes > 10s
	testing.SkipHeights(5)

	// Now executor succeeds
	testing.SetRealm(testing.NewUserRealm(executor))
	func(cur realm) {
		op, err := g.MarkExecuted(0, cur, opID)
		urequire.NoError(t, err)
		uassert.Equal(t, OpExecuted.String(), op.Status.String())
		uassert.Equal(t, "vault", op.Target)
		uassert.Equal(t, "withdraw", op.Action)

		// Cannot execute twice
		_, err2 := g.MarkExecuted(0, cur, opID)
		uassert.ErrorIs(t, err2, ErrOperationNotPending)
	}(cross(cur))

	// Guardian emergency cancel on a new pending operation
	var opID2 uint64
	testing.SetRealm(testing.NewUserRealm(proposer))
	func(cur realm) {
		var err error
		opID2, err = g.Propose(0, cur, "vault", "drain", "9999999ugnot", 10)
		urequire.NoError(t, err)
	}(cross(cur))

	testing.SetRealm(testing.NewUserRealm(guardian))
	func(cur realm) {
		urequire.NoError(t, g.Cancel(0, cur, opID2, "suspicious drain proposal"))
	}(cross(cur))

	op2, ok := g.GetOperation(opID2)
	urequire.True(t, ok)
	uassert.Equal(t, OpCancelled.String(), op2.Status.String())
	uassert.Equal(t, "suspicious drain proposal", op2.CancelReason)
}

func TestRenderSummary(cur realm, t *testing.T) {
	g := NewGuard("RenderGuard", admin)
	summary := g.RenderSummary()
	uassert.NotEmpty(t, summary)
}

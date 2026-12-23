package idox_v2

import (
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

var (
	adminAddr     address
	policy        GuardrailPolicy
	vaultSeq      seqid.ID
	vaults        *avl.Tree // seqid string -> *ProjectVault
	profiles      *avl.Tree // address string -> *BuilderProfile
	auditLogs     []*AuditLog
	dailySpent    int64
	windowStartBk int64
)

func init(cur realm) {
	adminAddr = cur.Previous().Address()
	if adminAddr == "" {
		adminAddr = cur.Address()
	}
	windowStartBk = runtime.ChainHeight()

	vaults = avl.NewTree()
	profiles = avl.NewTree()

	policy = GuardrailPolicy{
		AgentAddr:         adminAddr,
		MaxSinglePayout:   50_000_000,  // 50 GNOT cap per milestone (in ugnot)
		DailySpendLimit:   150_000_000, // 150 GNOT rolling 24h cap
		CooldownBlocks:    10,          // Minimum blocks between AI approvals
		RequireBadgeMatch: true,
	}
}

func SetGuardrailPolicy(cur realm, agent address, maxSingle int64, dailyLimit int64, cooldown int64, requireBadge bool, paused bool) {
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: admin only")
	}
	pausedUntil := int64(0)
	if paused {
		pausedUntil = runtime.ChainHeight() + DefaultPauseBlocks
		if policy.PausedUntilBlock > pausedUntil {
			pausedUntil = policy.PausedUntilBlock
		}
	}
	policy = GuardrailPolicy{
		AgentAddr:         agent,
		GuardianAddr:      policy.GuardianAddr,
		MaxSinglePayout:   maxSingle,
		DailySpendLimit:   dailyLimit,
		CooldownBlocks:    cooldown,
		RequireBadgeMatch: requireBadge,
		PausedUntilBlock:  pausedUntil,
	}
	auditLogs = append(auditLogs, &AuditLog{BlockHeight: runtime.ChainHeight(), ProjectID: 0, MilestoneID: 0, Action: "SET_POLICY", Reason: "Admin updated guardrail policy"})
}

// SetGuardian lets adminAddr assign or clear ("") the fast-response pause guardian.
func SetGuardian(cur realm, guardian address) {
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: admin only")
	}
	policy.GuardianAddr = guardian
}

// TriggerEmergencyPause lets GuardianAddr (or adminAddr) halt automated AI payouts
// for up to MaxPauseBlocks without granting rights to lift pauses early or alter limits.
func TriggerEmergencyPause(cur realm, durationBlocks int64) int64 {
	caller := cur.Previous().Address()
	if caller != adminAddr && (policy.GuardianAddr == "" || caller != policy.GuardianAddr) {
		panic("unauthorized: guardian or admin only")
	}
	if durationBlocks <= 0 || durationBlocks > MaxPauseBlocks {
		panic("pause duration must be between 1 and MaxPauseBlocks")
	}
	until := runtime.ChainHeight() + durationBlocks
	if until > policy.PausedUntilBlock {
		policy.PausedUntilBlock = until
	}
	auditLogs = append(auditLogs, &AuditLog{BlockHeight: runtime.ChainHeight(), ProjectID: 0, MilestoneID: 0, Action: "EMERGENCY_PAUSE", Reason: "Bounded circuit breaker engaged"})
	return policy.PausedUntilBlock
}

var pendingAdmin address

func Admin() address {
	return adminAddr
}

func PendingAdmin() address {
	return pendingAdmin
}

func ProposeAdmin(cur realm, candidate address) {
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: admin only")
	}
	if !candidate.IsValid() {
		panic("invalid admin address")
	}
	pendingAdmin = candidate
}

func CancelAdminTransfer(cur realm) {
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: admin only")
	}
	pendingAdmin = ""
}

func AcceptAdmin(cur realm) {
	caller := cur.Previous().Address()
	if pendingAdmin == "" || caller != pendingAdmin {
		panic("unauthorized: caller is not pending admin")
	}
	adminAddr = pendingAdmin
	pendingAdmin = ""
	auditLogs = append(auditLogs, &AuditLog{
		BlockHeight: runtime.ChainHeight(),
		ProjectID:   0,
		MilestoneID: 0,
		Action:      "ADMIN_TRANSFERRED",
		Reason:      "2-step admin transfer accepted by " + adminAddr.String(),
	})
}

func GetVaultReleased(projectID uint64) int64 {
	return getVault(projectID).ReleasedAmount
}

func getOrCreateProfile(addr address, handle string) *BuilderProfile {
	key := addr.String()
	if raw := profiles.Get(key); raw != nil {
		return raw.(*BuilderProfile)
	}
	p := &BuilderProfile{
		Addr:   addr,
		Handle: handle,
		Badges: avl.NewTree(),
	}
	profiles.Set(key, p)
	return p
}

func getVault(projectID uint64) *ProjectVault {
	key := seqid.ID(projectID).String()
	raw := vaults.Get(key)
	if raw == nil {
		panic("project vault not found")
	}
	return raw.(*ProjectVault)
}

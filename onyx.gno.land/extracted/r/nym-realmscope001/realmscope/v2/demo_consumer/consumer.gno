package demo_consumer

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nym-realmscope001/realmscope/v2/registry"
)

const (
	selfPkgPath     = "gno.land/r/nym-realmscope001/realmscope/v2/demo_consumer"
	registryPkgPath = "gno.land/r/nym-realmscope001/realmscope/v2/registry"
	upstreamSysPkg  = "gno.land/r/sys/users"
	consumerWebPath = "/r/nym-realmscope001/realmscope/v2/demo_consumer"
)

var (
	approvedExecutions int
	lastApprovedPkg    string
	lastExecutor       address
)

// VerifyDependencyGuard performs a read-only cross-realm check against the on-chain
// RealmScope registry to verify whether targetPkg meets minScore.
func VerifyDependencyGuard(targetPkg string, minScore int) string {
	clean := strings.TrimSpace(targetPkg)
	if clean == "" {
		return "BLOCKED: targetPkg must not be empty"
	}
	if minScore < 0 || minScore > 100 {
		return "BLOCKED: minScore must be between 0 and 100"
	}

	rec, ok := registry.GetLatestAuditForPkg(clean)
	if !ok {
		return ufmt.Sprintf("BLOCKED: %s has no on-chain RealmScope attestation", clean)
	}
	if rec.Score < minScore {
		return ufmt.Sprintf(
			"BLOCKED: %s scored %d/100 (Grade %s), below required threshold %d/100",
			clean,
			rec.Score,
			rec.Grade,
			minScore,
		)
	}
	return ufmt.Sprintf(
		"APPROVED: %s verified at %d/100 (Grade %s · Blast %s %d%%)",
		clean,
		rec.Score,
		rec.Grade,
		rec.BlastTier,
		rec.BlastScore,
	)
}

// ExecuteGuardedAction is a programmable on-chain circuit breaker: it validates caller
// context and refuses execution unless targetPkg has a live RealmScope audit >= minScore.
func ExecuteGuardedAction(cur realm, targetPkg string, minScore int) string {
	if !cur.IsCurrent() {
		panic("demo_consumer: invalid realm context")
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("demo_consumer: invalid caller address")
	}
	if minScore < 0 || minScore > 100 {
		panic("demo_consumer: minScore must be between 0 and 100")
	}

	clean := strings.TrimSpace(targetPkg)
	rec, ok := registry.GetLatestAuditForPkg(clean)
	if !ok {
		panic("demo_consumer: circuit breaker tripped — unaudited target " + clean)
	}
	if rec.Score < minScore {
		panic(ufmt.Sprintf(
			"demo_consumer: circuit breaker tripped — %s score %d < minScore %d",
			clean,
			rec.Score,
			minScore,
		))
	}

	approvedExecutions++
	lastApprovedPkg = clean
	lastExecutor = caller

	chain.Emit(
		"GuardedActionApproved",
		"targetPkg", clean,
		"score", strconv.Itoa(rec.Score),
		"grade", rec.Grade,
		"executor", caller.String(),
	)

	return ufmt.Sprintf("EXECUTED #%d: %s passed guard (%d/100 Grade %s)", approvedExecutions, clean, rec.Score, rec.Grade)
}

// GetExecutionCount returns total circuit-breaker-approved executions.
func GetExecutionCount() int {
	return approvedExecutions
}

// Render demonstrates live cross-realm composability: importing RealmScope's on-chain
// registry to display real-time security shields and circuit-breaker status in gnoweb.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# 🔗 RealmScope Live Cross-Realm Consumer Demo\n\n")
	b.WriteString("This realm imports `gno.land/r/nym-realmscope001/realmscope/v2/registry` directly on Onyx-1 to enforce **programmable on-chain security circuit breakers** and embed live security shields.\n\n")

	b.WriteString("## Live Embedded Security Shields (Cross-Realm)\n\n")
	b.WriteString("**1. Self Attestation (`demo_consumer`):**\n\n")
	b.WriteString(registry.RenderBadgeCard(selfPkgPath) + "\n\n")
	b.WriteString("**2. Registry Dependency (`realmscope/registry`):**\n\n")
	b.WriteString(registry.RenderBadgeCard(registryPkgPath) + "\n\n")
	b.WriteString("**3. Upstream System Realm (`r/sys/users`):**\n\n")
	b.WriteString(registry.RenderBadgeCard(upstreamSysPkg) + "\n\n")

	b.WriteString("---\n\n")
	b.WriteString("## On-Chain Security Circuit Breaker\n\n")
	b.WriteString(ufmt.Sprintf("- **Guard Check (`r/sys/users`, minScore=70):** `%s`\n", VerifyDependencyGuard(upstreamSysPkg, 70)))
	b.WriteString(ufmt.Sprintf("- **Guard Check (`r/sys/users`, minScore=90):** `%s`\n", VerifyDependencyGuard(upstreamSysPkg, 90)))
	b.WriteString(ufmt.Sprintf("- **Approved Executions:** `%d`\n", approvedExecutions))
	if lastApprovedPkg != "" {
		b.WriteString(ufmt.Sprintf("- **Last Approved Target:** `%s` (by `%s`)\n", lastApprovedPkg, lastExecutor.String()))
	}
	b.WriteString("\n### Interactive Actions (GnoConnect / Adena)\n\n")
	b.WriteString(ufmt.Sprintf(
		"[⚡ Run Guarded Action (minScore=70)](%s$help&func=ExecuteGuardedAction&targetPkg=%s&minScore=70) | [🛡️ Open RealmScope Registry](/r/nym-realmscope001/realmscope/v2/registry)\n",
		consumerWebPath,
		upstreamSysPkg,
	))
	return b.String()
}

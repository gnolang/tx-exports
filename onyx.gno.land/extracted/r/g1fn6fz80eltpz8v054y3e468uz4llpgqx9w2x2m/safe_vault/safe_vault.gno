// Package safe_vault is a live composable DeFi Treasury Consumer Realm on Gno.land (onyx-1)
// demonstrating real cross-realm security gating by importing VeriRealm and querying
// verirealm.IsTrusted(targetPath, minTrustScore) on-chain before approving any integration.
package safe_vault

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1fn6fz80eltpz8v054y3e468uz4llpgqx9w2x2m/verirealm"
)

// GateDecision records an immutable on-chain composability decision enforced via VeriRealm.
type GateDecision struct {
	TargetPath  string
	Allowed     bool
	Score       int
	Grade       string
	Critical    int
	Reason      string
	Caller      address
	BlockHeight int64
}

var (
	minTrustScore = 85
	approved      = avl.NewTree() // targetPath -> *GateDecision
	blocked       = avl.NewTree() // targetPath -> *GateDecision
	totalApproved int
	totalBlocked  int
)

// ApproveIntegration queries VeriRealm on-chain across realms before permitting a treasury integration.
// Returns true and whitelists targetPath iff verirealm.IsTrusted(targetPath, 85) passes;
// otherwise records the blocked decision on-chain, emits IntegrationBlocked, and returns false.
func ApproveIntegration(cur realm, targetPath string) bool {
	if !cur.IsCurrent() {
		panic("safe_vault: invalid realm execution context")
	}
	cleanTarget := strings.TrimSpace(targetPath)
	if !strings.HasPrefix(cleanTarget, "gno.land/") {
		panic("safe_vault: targetPath must begin with gno.land/")
	}

	caller := cur.Previous().Address()
	score, grade, crit, found := verirealm.LatestScore(cleanTarget)
	trusted := verirealm.IsTrusted(cleanTarget, minTrustScore)

	if trusted {
		dec := &GateDecision{
			TargetPath:  cleanTarget,
			Allowed:     true,
			Score:       score,
			Grade:       grade,
			Critical:    crit,
			Reason:      "Passed VeriRealm cross-realm trust gate (>= 85, 0 critical)",
			Caller:      caller,
			BlockHeight: runtime.ChainHeight(),
		}
		approved.Set(cleanTarget, dec)
		totalApproved++

		chain.Emit(
			"IntegrationApproved",
			"target", cleanTarget,
			"score", strconv.Itoa(score),
			"grade", grade,
			"min_score", strconv.Itoa(minTrustScore),
			"caller", caller.String(),
		)
		return true
	}

	reason := "Not yet audited in VeriRealm registry"
	if found && crit > 0 {
		reason = "Blocked: critical capability-security finding present"
	} else if found {
		reason = ufmt.Sprintf("Blocked: score %d/100 (%s) below required threshold %d", score, grade, minTrustScore)
	}

	dec := &GateDecision{
		TargetPath:  cleanTarget,
		Allowed:     false,
		Score:       score,
		Grade:       grade,
		Critical:    crit,
		Reason:      reason,
		Caller:      caller,
		BlockHeight: runtime.ChainHeight(),
	}
	blocked.Set(cleanTarget, dec)
	totalBlocked++

	chain.Emit(
		"IntegrationBlocked",
		"target", cleanTarget,
		"score", strconv.Itoa(score),
		"grade", grade,
		"reason", reason,
		"caller", caller.String(),
	)
	return false
}

// IsApproved returns true iff targetPath passed VeriRealm cross-realm verification.
func IsApproved(targetPath string) bool {
	return approved.Has(strings.TrimSpace(targetPath))
}

// Stats returns live cross-realm gate enforcement counters.
func Stats() (approvedCount int, blockedCount int, requiredScore int) {
	return totalApproved, totalBlocked, minTrustScore
}

// Render displays the live gnoweb audit log of cross-realm decisions enforced by VeriRealm.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# SafeVault — Live Composable Consumer of VeriRealm (`onyx-1`)\n\n")
	b.WriteString(ufmt.Sprintf("Enforces live cross-realm audit gating via `verirealm.IsTrusted(target, %d)` before approving external integrations.\n\n", minTrustScore))
	b.WriteString(ufmt.Sprintf("- **Approved Integrations:** **%d**\n", totalApproved))
	b.WriteString(ufmt.Sprintf("- **Blocked Unsafe Integrations:** **%d**\n", totalBlocked))
	b.WriteString(ufmt.Sprintf("- **Required Trust Score:** **%d/100 (0 Critical)**\n\n", minTrustScore))

	b.WriteString("## Approved Realms (PASSED VeriRealm Trust Gate)\n\n")
	if approved.Size() == 0 {
		b.WriteString("_None yet._\n\n")
	} else {
		b.WriteString("| Realm Path | VeriRealm Score | Block | Decision |\n|---|---:|---:|---|\n")
		n := 0
		approved.Iterate("", "", func(_ string, val any) bool {
			if n >= 25 {
				return true
			}
			d := val.(*GateDecision)
			b.WriteString(ufmt.Sprintf("| `%s` | **%d/100 (%s)** | #%d | ALLOWED |\n", d.TargetPath, d.Score, d.Grade, d.BlockHeight))
			n++
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Blocked Realms (REJECTED by VeriRealm Trust Gate)\n\n")
	if blocked.Size() == 0 {
		b.WriteString("_None yet._\n\n")
	} else {
		b.WriteString("| Realm Path | VeriRealm Score | Block | Rejection Reason |\n|---|---:|---:|---|\n")
		n := 0
		blocked.Iterate("", "", func(_ string, val any) bool {
			if n >= 25 {
				return true
			}
			d := val.(*GateDecision)
			b.WriteString(ufmt.Sprintf("| `%s` | **%d/100 (%s)** | #%d | %s |\n", d.TargetPath, d.Score, d.Grade, d.BlockHeight, d.Reason))
			n++
			return false
		})
		b.WriteString("\n")
	}
	return b.String()
}

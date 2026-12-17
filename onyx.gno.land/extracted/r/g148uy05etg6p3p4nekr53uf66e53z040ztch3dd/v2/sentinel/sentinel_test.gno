package sentinel

import (
	"strings"
	"testing"
)

const (
	ownerEOA = address("g1owner999999999999999999999999999999991")
	agentEOA = address("g1agent999999999999999999999999999999992")
)

func TestRealmEndToEndFirewallAndRender(cur realm, t *testing.T) {
	// 1. Owner registers Vault #2 with 2-strike circuit breaker
	testing.SetRealm(testing.NewUserRealm(ownerEOA))
	vid := RegisterVault(
		cross(cur),
		"Alpha DeFi MCP Agent",
		agentEOA,
		300_000,   // max single tx: 0.3 GNOT
		500_000,   // window limit:  0.5 GNOT
		100,       // 100 blocks window
		0,         // 0 block cooldown for unit test same-height checks
		2,         // trip circuit breaker on 2 consecutive violations
		"gno.land/r/gnoswap/router,gno.land/r/demo/boards",
		"Swap,Post",
	)
	if vid < 2 {
		t.Fatalf("expected vault ID >= 2, got %d", vid)
	}

	// 2. Dry-Run valid intent
	dry := DryRunIntent(vid, agentEOA, "gno.land/r/gnoswap/router", "Swap", 200_000)
	if !strings.HasPrefix(dry, "ALLOW") {
		t.Fatalf("expected DryRun ALLOW, got: %s", dry)
	}

	// 3. Agent executes valid transaction #1 (200,000 ugnot)
	testing.SetRealm(testing.NewUserRealm(agentEOA))
	res1 := ExecuteGuarded(cross(cur), vid, "gno.land/r/gnoswap/router", "Swap", 200_000, "")
	if !strings.HasPrefix(res1, "ALLOW:") {
		t.Fatalf("expected execution ALLOW, got: %s", res1)
	}

	// 4. Agent attempts 350,000 ugnot -> exceeds single tx cap (Strike 1/2)
	res2 := ExecuteGuarded(cross(cur), vid, "gno.land/r/gnoswap/router", "Swap", 350_000, "")
	if !strings.HasPrefix(res2, "BLOCK_MAX_TX_EXCEEDED:") {
		t.Fatalf("expected BLOCK_MAX_TX_EXCEEDED, got: %s", res2)
	}

	// 5. Agent hallucinates unknown drainer contract -> Strike 2/2 -> TRIPS CIRCUIT BREAKER!
	res3 := ExecuteGuarded(cross(cur), vid, "gno.land/r/hacker/drainer", "DrainAll", 10_000, "")
	if !strings.Contains(res3, "CIRCUIT BREAKER TRIPPED") {
		t.Fatalf("expected CIRCUIT BREAKER TRIPPED, got: %s", res3)
	}

	// 6. Even a tiny valid call is now blocked while Circuit Breaker is OPEN
	res4 := ExecuteGuarded(cross(cur), vid, "gno.land/r/gnoswap/router", "Swap", 10_000, "")
	if !strings.HasPrefix(res4, "BLOCK_CIRCUIT_OPEN:") {
		t.Fatalf("expected BLOCK_CIRCUIT_OPEN, got: %s", res4)
	}

	// 7. Verify gnoweb Render() multi-page routes reflect frozen state & incidents
	dash := Render("")
	if !strings.Contains(dash, "OPEN (FROZEN)") || !strings.Contains(dash, "Alpha DeFi MCP Agent") {
		t.Fatalf("dashboard render missing frozen status:\n%s", dash)
	}
	detail := Render("vault/2")
	if !strings.Contains(detail, "ALERT — CIRCUIT BREAKER IS OPEN") {
		t.Fatalf("vault detail missing alert banner:\n%s", detail)
	}
	incPage := Render("incidents")
	if !strings.Contains(incPage, "gno.land/r/hacker/drainer") {
		t.Fatalf("incidents page missing hallucinated target:\n%s", incPage)
	}

	// 8. Owner audits and resets Circuit Breaker -> Agent recovers!
	testing.SetRealm(testing.NewUserRealm(ownerEOA))
	ResetCircuitBreaker(cross(cur), vid)

	testing.SetRealm(testing.NewUserRealm(agentEOA))
	res5 := ExecuteGuarded(cross(cur), vid, "gno.land/r/gnoswap/router", "Swap", 100_000, "")
	if !strings.HasPrefix(res5, "ALLOW:") {
		t.Fatalf("expected recovery ALLOW after owner reset, got: %s", res5)
	}
}

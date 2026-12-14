package rulepay

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"
)

var (
	ownerAddr     = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	recipientAddr = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	agentAddr     = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	keeperAddr    = address("g1vd5xzunv09047h6lta047h6lta047h6lhsyveh")
)

func reset(cur realm) {
	admin = ""
	agent = ""
	rules = nil
	prices = nil
	executions = nil
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	SetAgent(cross(cur), agentAddr)
	pkgAddr := chain.PackageAddress("gno.land/r/g1xxcmcydwrthfxhhxpgrk85pmk3u7m0wa2vf0v3/rulepay/v1")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 1_000_000_000}})
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func mustAbort(t *testing.T, msg string, f func()) {
	t.Helper()
	r := revive(f)
	if r == nil {
		t.Fatalf("expected abort %q, got none", msg)
	}
	if !strings.Contains(toStr(r), msg) {
		t.Fatalf("expected abort containing %q, got %v", msg, r)
	}
}

func toStr(v any) string {
	if s, ok := v.(string); ok {
		return s
	}
	return "non-string abort"
}

func createOneShot(cur realm, locked int64, threshold int64) int {
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(chain.Coins{{"ugnot", locked}})
	return CreateRule(cross(cur), recipientAddr, "SOL", DirAtOrBelow, threshold, locked, 0, time.Now().Unix()+86400)
}

func TestOneShotExecutesWhenPriceCrosses(cur realm, t *testing.T) {
	reset(cur)
	now := time.Now().Unix()
	id := createOneShot(cur, 5000, 100_000_000) // pay when SOL <= $100

	// No price yet: execute must abort.
	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	mustAbort(t, "no attested price", func() { Execute(cross(cur), id) })

	// Price above threshold: still no payout.
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	PostPrice(cross(cur), "SOL", 120_000_000, now)
	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	mustAbort(t, "price condition not met", func() { Execute(cross(cur), id) })

	// Price crosses: keeper (anyone) triggers, recipient is paid in full.
	before := balance(recipientAddr)
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	PostPrice(cross(cur), "SOL", 99_500_000, now+60)
	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	paid := Execute(cross(cur), id)
	if paid != 5000 {
		t.Fatalf("paid = %d, want 5000", paid)
	}
	if got := balance(recipientAddr) - before; got != 5000 {
		t.Fatalf("recipient balance delta = %d, want 5000", got)
	}
	// One-shot is closed now.
	mustAbort(t, "rule is not active", func() { Execute(cross(cur), id) })
}

func TestDCADripsAndCancelRefunds(cur realm, t *testing.T) {
	reset(cur)
	now := time.Now().Unix()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(chain.Coins{{"ugnot", 9000}})
	id := CreateRule(cross(cur), recipientAddr, "GNOT", DirAtOrBelow, 2_000_000, 3000, 3600, now+7*86400)

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	PostPrice(cross(cur), "GNOT", 1_500_000, now)

	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	if paid := Execute(cross(cur), id); paid != 3000 {
		t.Fatalf("first drip = %d, want 3000", paid)
	}
	// Interval not elapsed.
	mustAbort(t, "DCA interval has not elapsed", func() { Execute(cross(cur), id) })

	// Non-owner cannot cancel; owner cancels and gets the remainder back.
	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	mustAbort(t, "only the rule owner", func() { CancelRule(cross(cur), id) })
	before := balance(ownerAddr)
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	if refund := CancelRule(cross(cur), id); refund != 6000 {
		t.Fatalf("refund = %d, want 6000", refund)
	}
	if got := balance(ownerAddr) - before; got != 6000 {
		t.Fatalf("owner balance delta = %d, want 6000", got)
	}
}

func TestPriceAttestationGuards(cur realm, t *testing.T) {
	reset(cur)
	now := time.Now().Unix()
	// Non-agent cannot post.
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	mustAbort(t, "only the registered agent", func() { PostPrice(cross(cur), "SOL", 1, now) })
	// Replay / stale observation rejected.
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	PostPrice(cross(cur), "SOL", 100_000_000, now)
	mustAbort(t, "stale or replayed", func() { PostPrice(cross(cur), "SOL", 99_000_000, now) })
	// Future observation rejected.
	mustAbort(t, "from the future", func() { PostPrice(cross(cur), "SOL", 99_000_000, now+10_000) })
	// Bad symbol rejected (also keeps Render injection-safe).
	mustAbort(t, "symbol", func() { PostPrice(cross(cur), "SO L<script>", 99_000_000, now+10) })
}

func TestCreateRuleGuards(cur realm, t *testing.T) {
	reset(cur)
	now := time.Now().Unix()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	// No coins attached.
	testing.SetOriginSend(chain.Coins{})
	mustAbort(t, "attach ugnot", func() {
		CreateRule(cross(cur), recipientAddr, "SOL", DirAtOrBelow, 100, 100, 0, now+3600)
	})
	// One-shot amount must equal locked amount.
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	mustAbort(t, "full locked amount", func() {
		CreateRule(cross(cur), recipientAddr, "SOL", DirAtOrBelow, 100, 500, 0, now+3600)
	})
	// Past expiry rejected.
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	mustAbort(t, "expiry", func() {
		CreateRule(cross(cur), recipientAddr, "SOL", DirAtOrBelow, 100, 1000, 0, now-10)
	})
}

func TestRenderDashboard(cur realm, t *testing.T) {
	reset(cur)
	now := time.Now().Unix()
	id := createOneShot(cur, 5000, 100_000_000)
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	PostPrice(cross(cur), "SOL", 99_000_000, now)
	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	Execute(cross(cur), id)

	out := Render("")
	for _, want := range []string{"# RulePay", "SOL: $99.000000", "rule 1", "paid 5000ugnot"} {
		if !strings.Contains(out, want) {
			t.Fatalf("Render missing %q in:\n%s", want, out)
		}
	}
	if Render("rule/99") != "404: unknown rule" {
		t.Fatalf("unknown rule render mismatch")
	}
}

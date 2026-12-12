package keel

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"

	kr "gno.land/p/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/keelrate"
)

const V = Unit // 1 vUSD

func reset() {
	agents, agentOf, depositors, stakes, faucetAt = avl.NewTree(), avl.NewTree(), avl.NewTree(), avl.NewTree(), avl.NewTree()
	agentSeq = 0
	idle, outstanding, totalShares, pendingQuoted = 0, 0, 0, 0
	grossProfit, grossLoss, coverReceived, depositorsN = 0, 0, 0, 0
	events = nil
	paused = false
	admin = deployer
}

func fund(a address, amt int64) { mustOK(ledger.Mint(a, amt)) }

func aborts(f func()) (msg string) {
	defer func() {
		r := recover()
		if r == nil {
			return
		}
		switch e := r.(type) {
		case string:
			msg = e
		case error:
			msg = e.Error()
		default:
			msg = "panic"
		}
	}()
	f()
	return ""
}

func expectAbort(t *testing.T, want string, f func()) {
	t.Helper()
	got := aborts(f)
	if got == "" {
		t.Fatalf("expected abort containing %q, got none", want)
	}
	if !strings.Contains(got, want) {
		t.Fatalf("expected abort containing %q, got %q", want, got)
	}
}

func eq(t *testing.T, what string, got, want int64) {
	t.Helper()
	if got != want {
		t.Fatalf("%s: got %d want %d", what, got, want)
	}
}

// solvency: the realm's token balance always covers every internal bucket.
func checkSolvent(t *testing.T) {
	t.Helper()
	sum := idle
	agents.Iterate("", "", func(_ string, v any) bool {
		a := v.(*Agent)
		sum += a.Collateral + a.PoolAssets
		return false
	})
	if bal := BalanceOf(vaultAddr); bal < sum {
		t.Fatalf("insolvent: realm holds %d, owes %d", bal, sum)
	}
}

// setupAgent registers an agent with collateral and returns it.
func setupAgent(t *testing.T, seed string, coll int64) (*Agent, address) {
	addr := testutils.TestAddress(seed)
	fund(addr, coll+10_000*V)
	registerAgent(addr, 1, "Agent-"+seed, "test strategy")
	postCollateral(addr, 1, coll)
	return agentByAddr(addr), addr
}

func TestFaucetRateLimit(t *testing.T) {
	reset()
	u := testutils.TestAddress("faucet_u")
	faucet(u, 10)
	eq(t, "balance", BalanceOf(u), FaucetAmount)
	expectAbort(t, "faucet cooldown", func() { faucet(u, 10+FaucetCooldown-1) })
	faucet(u, 10+FaucetCooldown)
	eq(t, "balance", BalanceOf(u), 2*FaucetAmount)
}

func TestDepositWithdrawCooldown(t *testing.T) {
	reset()
	u := testutils.TestAddress("dep_u")
	fund(u, 1_000*V)
	s := deposit(u, 100, 500*V)
	eq(t, "shares", s, 500*V*kr.VirtualShares)
	eq(t, "idle", idle, 500*V)
	expectAbort(t, "minimum deposit", func() { deposit(u, 100, V-1) })

	requestWithdraw(u, 100, s/2)
	expectAbort(t, "already queued", func() { requestWithdraw(u, 101, 1) })
	expectAbort(t, "cooldown", func() { completeWithdraw(u, 100+WithdrawCooldown-1) })
	out := completeWithdraw(u, 100+WithdrawCooldown)
	if out > 250*V || out < 250*V-1 {
		t.Fatalf("withdraw out %d", out)
	}
	eq(t, "balance", BalanceOf(u), 500*V+out)
	eq(t, "pendingQuoted", pendingQuoted, 0)

	// cancel path
	requestWithdraw(u, 300, s/4)
	cancelWithdraw(u)
	eq(t, "pending", getDepositor(u).Pending, 0)
	checkSolvent(t)
}

func TestDonationDoesNotMovePrice(t *testing.T) {
	reset()
	att := testutils.TestAddress("donor")
	vic := testutils.TestAddress("victim")
	fund(att, 10_001*V)
	fund(vic, 100*V)
	deposit(att, 1, V)
	// donate straight to the realm's token balance
	mustOK(ledger.Transfer(att, vaultAddr, 10_000*V))
	s := deposit(vic, 2, 100*V)
	eq(t, "victim shares at par", s, 100*V*kr.VirtualShares)
	checkSolvent(t)
}

func TestAllocationCapAndProbation(t *testing.T) {
	reset()
	lp := testutils.TestAddress("cap_lp")
	fund(lp, 100_000*V)
	deposit(lp, 1, 100_000*V)
	a, addr := setupAgent(t, "cap_agent", 500*V)
	bd := a.breakdown(1)
	if !bd.Probation || bd.Tier != kr.TierB {
		t.Fatalf("new agent should be probation tier B: %+v", bd)
	}
	// tier B: min(3% of 100k = 3000, 2x 500 = 1000) = 1000
	eq(t, "cap", a.capOf(1), 1_000*V)
	expectAbort(t, "over allocation cap", func() { draw(addr, 2, 1_000*V+1, 100) })
	expectAbort(t, "term must be", func() { draw(addr, 2, 100*V, 1) })
	draw(addr, 2, 1_000*V, 100)
	eq(t, "outstanding", outstanding, 1_000*V)
	expectAbort(t, "repay the open draw", func() { draw(addr, 3, 10*V, 100) })
	expectAbort(t, "repay drawn capital", func() { withdrawCollateral(addr, 3, 1) })
	checkSolvent(t)
}

func TestNoCollateralNoDraw(t *testing.T) {
	reset()
	lp := testutils.TestAddress("nc_lp")
	fund(lp, 10_000*V)
	deposit(lp, 1, 10_000*V)
	addr := testutils.TestAddress("nc_agent")
	registerAgent(addr, 1, "Naked", "")
	expectAbort(t, "collateral first", func() { draw(addr, 2, 10*V, 100) })
}

func TestProfitRaisesSharePriceAndPaysPremium(t *testing.T) {
	reset()
	lp := testutils.TestAddress("p_lp")
	uw := testutils.TestAddress("p_uw")
	fund(lp, 100_000*V)
	fund(uw, 1_000*V)
	deposit(lp, 1, 100_000*V)
	a, addr := setupAgent(t, "p_agent", 500*V)
	underwrite(uw, 1, a.ID, 200*V)
	expectAbort(t, "cannot underwrite themselves", func() { underwrite(addr, 1, a.ID, 10*V) })

	before := kr.ToAssets(getDepositor(lp).Shares, TotalAssets(), totalShares, false)
	draw(addr, 2, 1_000*V, 100)
	balBefore := BalanceOf(addr)
	repay(addr, 50, 1_100*V) // +100 profit
	// premium 15, agent fee 10, vault 75
	eq(t, "pool", a.PoolAssets, 215*V)
	eq(t, "agent fee", BalanceOf(addr), balBefore-1_100*V+10*V)
	after := kr.ToAssets(getDepositor(lp).Shares, TotalAssets(), totalShares, false)
	if after-before < 75*V-1 || after-before > 75*V {
		t.Fatalf("LP gain %d want ~75 vUSD", after-before)
	}
	if a.Cycles != 1 || a.PnL != 100*V || a.History[0].Status != "on time" {
		t.Fatalf("track not updated: %+v", a)
	}
	// underwriter unstakes after cooldown with premium
	st := getStake(a.ID, uw)
	requestUnstake(uw, 60, a.ID, st.Shares)
	expectAbort(t, "cooldown", func() { completeUnstake(uw, 60+UnstakeCooldown-1, a.ID) })
	out := completeUnstake(uw, 60+UnstakeCooldown, a.ID)
	if out < 215*V-1 || out > 215*V {
		t.Fatalf("unstake %d", out)
	}
	eq(t, "underwriters", int64(a.Underwriters), 0)
	checkSolvent(t)
}

func TestLossTakenFromCollateralFirst(t *testing.T) {
	reset()
	lp := testutils.TestAddress("l_lp")
	fund(lp, 100_000*V)
	deposit(lp, 1, 100_000*V)
	a, addr := setupAgent(t, "l_agent", 500*V)
	draw(addr, 2, 1_000*V, 100)
	ta := TotalAssets()
	repay(addr, 50, 800*V) // -200 loss, collateral covers it
	eq(t, "collateral", a.Collateral, 300*V)
	eq(t, "vault unchanged", TotalAssets(), ta)
	eq(t, "grossLoss", grossLoss, 0)
	if a.MaxDD != 2000 {
		t.Fatalf("maxDD %d", a.MaxDD)
	}
	checkSolvent(t)
}

func TestLateRepaymentPenalised(t *testing.T) {
	reset()
	lp := testutils.TestAddress("late_lp")
	fund(lp, 100_000*V)
	deposit(lp, 1, 100_000*V)
	a, addr := setupAgent(t, "late_agent", 500*V)
	draw(addr, 2, 100*V, 50)
	repay(addr, 60, 100*V) // deadline 52
	if a.Late != 1 || a.History[0].Status != "late" {
		t.Fatal("late not recorded")
	}
	if a.breakdown(60).Penalty != kr.LatePenalty {
		t.Fatal("late penalty missing")
	}
}

func TestDefaultSlashingOrder(t *testing.T) {
	reset()
	lp := testutils.TestAddress("d_lp")
	uw := testutils.TestAddress("d_uw")
	keeper := testutils.TestAddress("d_keeper")
	fund(lp, 100_000*V)
	fund(uw, 1_000*V)
	deposit(lp, 1, 100_000*V)
	a, addr := setupAgent(t, "d_agent", 500*V)
	underwrite(uw, 1, a.ID, 300*V)
	draw(addr, 2, 1_000*V, 100) // deadline 102
	_ = keeper

	expectAbort(t, "not in default yet", func() { markDefault(102+GraceBlocks, a.ID) })
	// underwriters cannot flee once the agent is overdue
	st := getStake(a.ID, uw)
	requestUnstake(uw, 103, a.ID, st.Shares)
	expectAbort(t, "past its deadline", func() { completeUnstake(uw, 103+UnstakeCooldown, a.ID) })
	expectAbort(t, "past its deadline", func() { underwrite(lp, 103, a.ID, 10*V) })

	ta := TotalAssets()
	markDefault(103+GraceBlocks, a.ID)
	// 1000 shortfall: 500 collateral, 300 cover, 200 vault loss
	eq(t, "collateral", a.Collateral, 0)
	eq(t, "pool", a.PoolAssets, 0)
	eq(t, "coverPaid", a.CoverPaid, 300*V)
	eq(t, "vault loss", grossLoss, 200*V)
	eq(t, "total assets", TotalAssets(), ta-200*V)
	if !a.Defaulted || a.breakdown(400).Total > kr.DefaultCeiling || a.capOf(400) != 0 {
		t.Fatal("default not reflected in rating")
	}
	expectAbort(t, "in default", func() { draw(addr, 500, 10*V, 100) })
	expectAbort(t, "no open draw", func() { markDefault(600, a.ID) })
	checkSolvent(t)
}

func TestWithdrawBearsLossDuringCooldown(t *testing.T) {
	reset()
	lp := testutils.TestAddress("wb_lp")
	fund(lp, 10_000*V)
	deposit(lp, 1, 10_000*V)
	a, addr := setupAgent(t, "wb_agent", 100*V)
	draw(addr, 2, 200*V, 20) // cap: tier B, 2x100 = 200
	s := getDepositor(lp).Shares
	requestWithdraw(lp, 3, s/2) // quoted ~5000
	q := getDepositor(lp).Quoted
	markDefault(23+GraceBlocks, a.ID) // 100 vault loss
	out := completeWithdraw(lp, 3+WithdrawCooldown+GraceBlocks)
	if out >= q {
		t.Fatalf("withdrawal dodged the loss: out %d quoted %d", out, q)
	}
	checkSolvent(t)
}

func TestLiquidityReserve(t *testing.T) {
	reset()
	lp := testutils.TestAddress("r_lp")
	fund(lp, 1_000*V)
	deposit(lp, 1, 1_000*V)
	eq(t, "available", Available(), 900*V)
	requestWithdraw(lp, 1, getDepositor(lp).Shares/2)
	// queued 500 > 10% reserve
	if Available() > 500*V {
		t.Fatalf("available %d ignores queued withdrawal", Available())
	}
}

func TestAccessControl(t *testing.T) {
	reset()
	stranger := testutils.TestAddress("stranger")
	expectAbort(t, "not a registered agent", func() { draw(stranger, 1, 10*V, 100) })
	expectAbort(t, "not a registered agent", func() { repay(stranger, 1, 0) })
	expectAbort(t, "not a registered agent", func() { postCollateral(stranger, 1, 1) })
	expectAbort(t, "admin only", func() { setPaused(stranger, true) })
	expectAbort(t, "admin only", func() { setDemo(stranger, 1, true) })
	expectAbort(t, "invalid name", func() { registerAgent(stranger, 1, "[x](javascript:evil)", "") })
	expectAbort(t, "invalid strategy", func() { registerAgent(stranger, 1, "Okay", "<script>") })
	expectAbort(t, "no vault position", func() { requestWithdraw(stranger, 1, 1) })

	a, _ := setupAgent(t, "ac_agent", 200*V)
	setDemo(deployer, a.ID, true)
	if !a.Demo {
		t.Fatal("demo flag")
	}
	setPaused(deployer, true)
	fund(stranger, 10*V)
	expectAbort(t, "paused", func() { deposit(stranger, 1, 5*V) })
	expectAbort(t, "paused", func() { faucet(stranger, 1) })
	setPaused(deployer, false)
}

func TestRegistryBound(t *testing.T) {
	reset()
	for i := 0; i < MaxAgents; i++ {
		registerAgent(testutils.TestAddress("bound"+itoa(i)), 1, "Bot-"+itoa(i), "")
	}
	expectAbort(t, "registry is full", func() { registerAgent(testutils.TestAddress("one_more"), 1, "Late", "") })
	// re-registering updates instead of adding
	registerAgent(testutils.TestAddress("bound0"), 2, "Renamed", "new")
	eq(t, "agents", int64(agents.Size()), MaxAgents)
}

func TestRenderAndJSON(t *testing.T) {
	reset()
	lp := testutils.TestAddress("rj_lp")
	fund(lp, 1_000*V)
	deposit(lp, 1, 1_000*V)
	a, addr := setupAgent(t, "rj_agent", 200*V)
	setDemo(deployer, a.ID, true)
	draw(addr, 2, 25*V, 100)
	repay(addr, 10, 27*V)
	home := Render("")
	for _, want := range []string{"Agent leaderboard", "Agent-rj_agent", "`demo`", "$help&func=Faucet", "Share price"} {
		if !strings.Contains(home, want) {
			t.Fatalf("home missing %q", want)
		}
	}
	page := Render("agent/" + itoa(a.ID))
	for _, want := range []string{"Score", "Performance", "Track record", "on time", "func=Underwrite"} {
		if !strings.Contains(page, want) {
			t.Fatalf("agent page missing %q", want)
		}
	}
	if !strings.Contains(Render("rules"), "AAA") || !strings.Contains(Render("nope"), "Not found") {
		t.Fatal("rules/404")
	}
	if !strings.Contains(Render("account/"+lp.String()), "Vault:") {
		t.Fatal("account page")
	}
	js := StateJSON()
	if !strings.HasPrefix(js, "{") || !strings.Contains(js, "\"agents\":[{") || !strings.Contains(js, "\"grade\"") {
		t.Fatalf("state json: %s", js)
	}
	if !strings.Contains(AgentJSON(a.ID), "\"history\":[{") || AgentJSON(999) != "null" {
		t.Fatal("agent json")
	}
	if !strings.Contains(AccountJSON(lp), "\"shares\"") {
		t.Fatal("account json")
	}
}

func TestPublicEntryUsesCaller(cur realm, t *testing.T) {
	reset()
	u := testutils.TestAddress("pub_u")
	testing.SetRealm(testing.NewUserRealm(u))
	Faucet(cross(cur))
	eq(t, "faucet via public entry", BalanceOf(u), FaucetAmount)
	testing.SetRealm(testing.NewUserRealm(u))
	Deposit(cross(cur), 10*V)
	if getDepositor(u) == nil {
		t.Fatal("deposit not attributed to caller")
	}
}

func TestTinyOrInstantCyclesDoNotCount(t *testing.T) {
	reset()
	lp := testutils.TestAddress("cnt_lp")
	fund(lp, 100_000*V)
	deposit(lp, 1, 100_000*V)
	a, addr := setupAgent(t, "cnt_agent", 500*V) // cap 1000
	// tiny loan held long enough: does not count (10 < 25% of 1000)
	draw(addr, 10, 10*V, 100)
	repay(addr, 10+MinTerm, 10*V)
	// meaningful loan repaid instantly: does not count
	draw(addr, 40, 500*V, 100)
	repay(addr, 41, 500*V)
	// meaningful loan held MinTerm blocks: counts
	draw(addr, 50, 300*V, 100)
	repay(addr, 50+MinTerm, 300*V)
	if a.Cycles != 3 || a.Counted != 1 {
		t.Fatalf("cycles %d counted %d", a.Cycles, a.Counted)
	}
	if a.breakdown(80).Experience != 1 || !a.breakdown(80).Probation {
		t.Fatalf("farmed experience: %+v", a.breakdown(80))
	}
}

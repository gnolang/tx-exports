package wardline

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

var (
	ownerAddr     address = "g196gjcxq9ryglzmnrd88zv59exlupuv96v3hwmg"
	agentAddr     address = "g1t2tm842hlm0pczptcv7fqhm4ha888upnjk6hdt"
	recipientAddr address = "g12wyqdcwxnyzhqx32x8l0muvksczrgz554c9t7l"
	strangerAddr  address = "g1xtr2ur9x3v9mjh0k3wj6r8dga23s5392nqhjdq"
	auditorAddr   address = "g1tqgnx295lkump9qrgvazwge4ua8r0ud3mmdp2x"
)

func realmAddr() address {
	return chain.PackageAddress("gno.land/r/g196gjcxq9ryglzmnrd88zv59exlupuv96v3hwmg/wardline")
}

func coins(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin("ugnot", n))
}

func bal(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

func reset() {
	initialized = false
	owner = ""
	paused = false
	globalMaxPerTx = 0
	allowlistEnabled = false
	allowlist = map[address]bool{}
	sessions = map[string]*Session{}
	treasury = 0
	totalDeposited = 0
	totalSpent = 0
	payouts = nil
}

func bootstrap() {
	reset()
	initOnce(ownerAddr)
}

// fund credits both the real bank balance and the origin-send envelope, then
// accounts for it through Deposit so treasury stays consistent with the bank.
func fund(cur realm, n int64) {
	testing.IssueCoins(realmAddr(), coins(n))
	testing.SetOriginSend(coins(n))
	Deposit(cross(cur))
	testing.SetOriginSend(nil)
}

func expectPanic(t *testing.T, label string, fn func()) {
	deferred := false
	func() {
		defer func() {
			if r := recover(); r != nil {
				deferred = true
			}
		}()
		fn()
	}()
	if !deferred {
		t.Fatal("expected panic: " + label)
	}
}

func eqInt(t *testing.T, label string, got, want int64) {
	if got != want {
		t.Fatalf(label + ": got " + itoa(got) + " want " + itoa(want))
	}
}

func itoa(n int64) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var buf []byte
	for n > 0 {
		buf = append([]byte{byte('0' + n%10)}, buf...)
		n /= 10
	}
	if neg {
		return "-" + string(buf)
	}
	return string(buf)
}

// ===========================================================================
// Pure-check tests (no crossing: panics are recoverable here)
// ===========================================================================

func TestInitOnce(t *testing.T) {
	bootstrap()
	if owner != ownerAddr {
		t.Fatal("owner not bound")
	}
	expectPanic(t, "re-init", func() { initOnce(ownerAddr) })
}

func TestCheckOwner(t *testing.T) {
	bootstrap()
	checkOwner(ownerAddr) // no panic
	expectPanic(t, "stranger", func() { checkOwner(strangerAddr) })
}

func TestCheckAddSession(t *testing.T) {
	bootstrap()
	checkAddSession("s1", agentAddr, 100, 50)
	sessions["s1"] = &Session{Name: "s1", Agent: agentAddr, Active: true}
	expectPanic(t, "duplicate", func() { checkAddSession("s1", agentAddr, 1, 1) })
	expectPanic(t, "empty name", func() { checkAddSession("", agentAddr, 1, 1) })
	expectPanic(t, "empty agent", func() { checkAddSession("s2", "", 1, 1) })
	expectPanic(t, "negative allowance", func() { checkAddSession("s3", agentAddr, -1, 1) })
}

func newAgentSession() {
	sessions["agent"] = &Session{Name: "agent", Agent: agentAddr, Allowance: 500, MaxPerTx: 200, Active: true}
	globalMaxPerTx = 1000
	treasury = 1000
}

func TestCheckSpendRules(t *testing.T) {
	bootstrap()
	newAgentSession()

	checkSpend(agentAddr, "agent", recipientAddr, 100) // no panic

	expectPanic(t, "wrong caller", func() { checkSpend(strangerAddr, "agent", recipientAddr, 10) })
	expectPanic(t, "unknown session", func() { checkSpend(agentAddr, "nope", recipientAddr, 10) })
	expectPanic(t, "zero amount", func() { checkSpend(agentAddr, "agent", recipientAddr, 0) })
	expectPanic(t, "negative amount", func() { checkSpend(agentAddr, "agent", recipientAddr, -5) })
	expectPanic(t, "over session cap", func() { checkSpend(agentAddr, "agent", recipientAddr, 201) })
	expectPanic(t, "over allowance", func() { checkSpend(agentAddr, "agent", recipientAddr, 501) })

	paused = true
	expectPanic(t, "paused", func() { checkSpend(agentAddr, "agent", recipientAddr, 10) })
	paused = false

	sessions["agent"].ReadOnly = true
	expectPanic(t, "read-only", func() { checkSpend(agentAddr, "agent", recipientAddr, 10) })
	sessions["agent"].ReadOnly = false

	globalMaxPerTx = 50
	expectPanic(t, "over global cap", func() { checkSpend(agentAddr, "agent", recipientAddr, 60) })
	globalMaxPerTx = 1000

	treasury = 10
	expectPanic(t, "insufficient treasury", func() { checkSpend(agentAddr, "agent", recipientAddr, 20) })
	treasury = 1000

	allowlistEnabled = true
	expectPanic(t, "not allowlisted", func() { checkSpend(agentAddr, "agent", recipientAddr, 10) })
	allowlist[recipientAddr] = true
	checkSpend(agentAddr, "agent", recipientAddr, 10) // now allowed
}

func TestCheckSpendExpired(t *testing.T) {
	bootstrap()
	newAgentSession()
	testing.SetHeight(100)
	sessions["agent"].Expiry = 99
	expectPanic(t, "expired", func() { checkSpend(agentAddr, "agent", recipientAddr, 10) })
}

func TestCheckWithdraw(t *testing.T) {
	bootstrap()
	treasury = 500
	checkWithdraw(ownerAddr, 200) // no panic
	expectPanic(t, "stranger", func() { checkWithdraw(strangerAddr, 1) })
	expectPanic(t, "zero", func() { checkWithdraw(ownerAddr, 0) })
	expectPanic(t, "overdraw", func() { checkWithdraw(ownerAddr, 1000) })
}

// ===========================================================================
// Crossing happy-path tests (real banker transfers + native balances)
// ===========================================================================

func TestDeposit(cur realm, t *testing.T) {
	bootstrap()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	fund(cur, 1000)
	eqInt(t, "treasury", treasury, 1000)
	eqInt(t, "totalDeposited", totalDeposited, 1000)
	eqInt(t, "realm balance", bal(realmAddr()), 1000)
}

func TestSpendHappyPath(cur realm, t *testing.T) {
	bootstrap()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	AddSession(cross(cur), "agent", agentAddr, 500, 200, 0, false)
	fund(cur, 1000)

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	Spend(cross(cur), "agent", recipientAddr, 100, "compute")

	eqInt(t, "allowance", sessions["agent"].Allowance, 400)
	eqInt(t, "spent", sessions["agent"].Spent, 100)
	eqInt(t, "treasury", treasury, 900)
	eqInt(t, "totalSpent", totalSpent, 100)
	eqInt(t, "recipient balance", bal(recipientAddr), 100)
	eqInt(t, "realm balance", bal(realmAddr()), 900)
	if len(payouts) != 1 || payouts[0].Amount != 100 || payouts[0].To != recipientAddr {
		t.Fatal("payout not recorded correctly")
	}
}

func TestWithdraw(cur realm, t *testing.T) {
	bootstrap()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	fund(cur, 500)
	Withdraw(cross(cur), recipientAddr, 200, "ops")
	eqInt(t, "treasury", treasury, 300)
	eqInt(t, "recipient", bal(recipientAddr), 200)
	eqInt(t, "realm", bal(realmAddr()), 300)
}

func TestPauseUnpauseTransfer(cur realm, t *testing.T) {
	bootstrap()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	AddSession(cross(cur), "agent", agentAddr, 500, 200, 0, false)
	fund(cur, 1000)
	Pause(cross(cur))
	Unpause(cross(cur))
	TransferOwnership(cross(cur), auditorAddr)
	if owner != auditorAddr {
		t.Fatal("ownership not transferred")
	}
}

func TestRender(cur realm, t *testing.T) {
	bootstrap()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	AddSession(cross(cur), "agent", agentAddr, 500, 200, 0, false)
	fund(cur, 1000)

	out := Render("")
	for _, want := range []string{
		"# WardLine Treasury",
		"owner: " + ownerAddr.String(),
		"treasury: 1000 ugnot",
		"## session agent",
		"agent: " + agentAddr.String(),
		"sessions: 1",
	} {
		if !strings.Contains(out, want) {
			t.Fatal("Render() missing: " + want)
		}
	}

	detail := Render("session/agent")
	if !strings.Contains(detail, "allowance: 500") {
		t.Fatal("session detail missing allowance")
	}
	if !strings.Contains(Render("session/nope"), "session not found") {
		t.Fatal("missing not-found branch")
	}

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	Spend(cross(cur), "agent", recipientAddr, 25, "x")
	payoutsView := Render("payouts")
	if !strings.Contains(payoutsView, "agent -> "+recipientAddr.String()) {
		t.Fatal("payouts view missing entry")
	}
}

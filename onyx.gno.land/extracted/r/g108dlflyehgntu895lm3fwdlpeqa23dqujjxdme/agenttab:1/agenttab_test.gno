package agenttab

import (
	"chain"
	"testing"
)

// 测试用地址（格式合法的 g1 地址占位）。
const (
	testOwner  = address("g1owner000000000000000000000000000000000")
	testAgent  = address("g1agent000000000000000000000000000000000")
	testAgent2 = address("g1agent20000000000000000000000000000000")
	testPayee  = address("g1payee000000000000000000000000000000000")
	testPayee2 = address("g1payee20000000000000000000000000000000")
	testRealm  = address("g1realm000000000000000000000000000000000")
	testNow    = int64(1_800_000_000) // 任意固定时间点
)

// fakeBanker 是内存版 banker：只记 ugnot 余额。
type fakeBanker struct {
	balances map[string]int64
}

func newFakeBanker(realmBalance int64) *fakeBanker {
	return &fakeBanker{balances: map[string]int64{testRealm.String(): realmBalance}}
}

func (f *fakeBanker) GetCoins(addr address) chain.Coins {
	return chain.NewCoins(chain.NewCoin(denom, f.balances[addr.String()]))
}
func (f *fakeBanker) GetCoin(addr address, d string) int64 {
	if d != denom {
		return 0
	}
	return f.balances[addr.String()]
}
func (f *fakeBanker) SendCoins(from, to address, amt chain.Coins) {
	v := amt.AmountOf(denom)
	if f.balances[from.String()] < v {
		panic("fakeBanker: insufficient")
	}
	f.balances[from.String()] -= v
	f.balances[to.String()] += v
}
func (f *fakeBanker) TotalCoin(d string) int64 { return 0 }
func (f *fakeBanker) IssueCoin(addr address, d string, amount int64) {
	f.balances[addr.String()] += amount
}
func (f *fakeBanker) RemoveCoin(addr address, d string, amount int64) {
	f.balances[addr.String()] -= amount
}

// setup 重置全部状态到已知基线：日限额 100、单笔 10（ugnot 小额便于算账）。
func setup() *fakeBanker {
	owner = testOwner
	agent = testAgent
	dailyLimit = 100
	perTxLimit = 10
	paused = false
	spentDay = 0
	spentToday = 0
	payeeCap = make(map[string]int64)
	payeeOrder = nil
	payeeSpent = make(map[string]int64)
	totalFunded = 0
	totalPaid = 0
	payCount = 0
	log = nil
	addPayee(testOwner, testPayee, 0)
	return newFakeBanker(10_000)
}

// expectPanic 断言 fn 会 panic。
func expectPanic(t *testing.T, name string, fn func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: expected panic, got none", name)
		}
	}()
	fn()
}

// 正常付款：记账与转账都发生。
func TestPayOK(t *testing.T) {
	b := setup()
	pay(testAgent, testPayee, 7, "api-credits", testNow, b, testRealm)
	if spentToday != 7 || totalPaid != 7 || payCount != 1 {
		t.Fatalf("accounting wrong: spent=%d total=%d count=%d", spentToday, totalPaid, payCount)
	}
	if b.balances[testPayee.String()] != 7 {
		t.Fatalf("payee balance = %d, want 7", b.balances[testPayee.String()])
	}
}

// 非 agent（含 owner 本人）不能付款。
func TestOnlyAgentCanPay(t *testing.T) {
	b := setup()
	expectPanic(t, "owner pays", func() { pay(testOwner, testPayee, 1, "", testNow, b, testRealm) })
	expectPanic(t, "stranger pays", func() { pay(testPayee, testPayee, 1, "", testNow, b, testRealm) })
}

// 白名单外收款方被拒。
func TestWhitelistReject(t *testing.T) {
	b := setup()
	expectPanic(t, "non-whitelisted", func() { pay(testAgent, testPayee2, 1, "", testNow, b, testRealm) })
}

// 单笔超限被拒，恰等于上限可付。
func TestPerTxLimit(t *testing.T) {
	b := setup()
	expectPanic(t, "over per-tx", func() { pay(testAgent, testPayee, 11, "", testNow, b, testRealm) })
	pay(testAgent, testPayee, 10, "", testNow, b, testRealm)
}

// 日限额累计封顶。
func TestDailyLimit(t *testing.T) {
	b := setup()
	for i := 0; i < 10; i++ {
		pay(testAgent, testPayee, 10, "", testNow, b, testRealm)
	}
	if spentToday != 100 {
		t.Fatalf("spentToday = %d, want 100", spentToday)
	}
	expectPanic(t, "over daily", func() { pay(testAgent, testPayee, 1, "", testNow, b, testRealm) })
}

// 跨 UTC 日自动重置额度；时钟回拨不重置。
func TestDayRollover(t *testing.T) {
	b := setup()
	for i := 0; i < 10; i++ {
		pay(testAgent, testPayee, 10, "", testNow, b, testRealm)
	}
	nextDay := testNow + 86400
	pay(testAgent, testPayee, 10, "", nextDay, b, testRealm)
	if spentToday != 10 {
		t.Fatalf("after rollover spentToday = %d, want 10", spentToday)
	}
	// 回到昨天的时间付款仍计入今天（单调日切）。
	pay(testAgent, testPayee, 10, "", testNow, b, testRealm)
	if spentToday != 20 {
		t.Fatalf("clock rollback spentToday = %d, want 20", spentToday)
	}
}

// per-payee 子上限独立于全局日限额。
func TestPerPayeeCap(t *testing.T) {
	b := setup()
	addPayee(testOwner, testPayee2, 15)
	pay(testAgent, testPayee2, 10, "", testNow, b, testRealm)
	expectPanic(t, "over payee cap", func() { pay(testAgent, testPayee2, 6, "", testNow, b, testRealm) })
	pay(testAgent, testPayee2, 5, "", testNow, b, testRealm)
	// 另一个收款方不受影响。
	pay(testAgent, testPayee, 10, "", testNow, b, testRealm)
}

// pause 熔断，unpause 恢复；非 owner 不能 pause。
func TestPause(t *testing.T) {
	b := setup()
	expectPanic(t, "agent pauses", func() { setPaused(testAgent, true) })
	setPaused(testOwner, true)
	expectPanic(t, "pay while paused", func() { pay(testAgent, testPayee, 1, "", testNow, b, testRealm) })
	setPaused(testOwner, false)
	pay(testAgent, testPayee, 1, "", testNow, b, testRealm)
}

// 轮换 agent 后旧 key 立即失效。
func TestRotateAgent(t *testing.T) {
	b := setup()
	setAgent(testOwner, testAgent2)
	expectPanic(t, "old agent pays", func() { pay(testAgent, testPayee, 1, "", testNow, b, testRealm) })
	pay(testAgent2, testPayee, 1, "", testNow, b, testRealm)
}

// 余额不足被拒且不记账。
func TestInsufficientBalance(t *testing.T) {
	b := setup()
	b.balances[testRealm.String()] = 5
	expectPanic(t, "insufficient", func() { pay(testAgent, testPayee, 10, "", testNow, b, testRealm) })
	if spentToday != 0 || payCount != 0 {
		t.Fatalf("failed pay must not record: spent=%d count=%d", spentToday, payCount)
	}
}

// owner 提款不受 pause/限额影响；非 owner 不能提。
func TestWithdraw(t *testing.T) {
	b := setup()
	setPaused(testOwner, true)
	withdraw(testOwner, 500, b, testRealm)
	if b.balances[testOwner.String()] != 500 {
		t.Fatalf("owner balance = %d, want 500", b.balances[testOwner.String()])
	}
	expectPanic(t, "agent withdraws", func() { withdraw(testAgent, 1, b, testRealm) })
}

// 管理函数仅 owner；限额必须为正；移出白名单后不可付。
func TestAdminGuards(t *testing.T) {
	b := setup()
	expectPanic(t, "agent setLimits", func() { setLimits(testAgent, 1, 1) })
	expectPanic(t, "zero daily", func() { setLimits(testOwner, 0, 1) })
	expectPanic(t, "agent addPayee", func() { addPayee(testAgent, testPayee2, 0) })
	removePayee(testOwner, testPayee)
	expectPanic(t, "pay removed payee", func() { pay(testAgent, testPayee, 1, "", testNow, b, testRealm) })
}

// Render 包含关键状态。
func TestRender(t *testing.T) {
	b := setup()
	pay(testAgent, testPayee, 7, "api-credits", testNow, b, testRealm)
	out := Render("")
	for _, want := range []string{"Agent Tab", "Active", testPayee.String(), "api-credits"} {
		if !contains(out, want) {
			t.Fatalf("Render missing %q", want)
		}
	}
}

// contains 是 strings.Contains 的本地替身（避免测试文件多引包亦可，此处保持简单）。
func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

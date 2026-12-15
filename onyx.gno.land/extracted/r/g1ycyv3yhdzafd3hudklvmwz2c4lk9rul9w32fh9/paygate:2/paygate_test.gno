package paygate

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

const (
	providerAddr = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	buyerAddr    = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	price        = int64(100) // ugnot per call in these tests
)

func reset() {
	services = nil
	receipts = nil
	credits = make(map[string]int64)
	balances = make(map[string]int64)
	escrowHeld = 0
	totalCalls = 0
	totalVolume = 0
}

// fundRealm credits the realm address the way a real send envelope
// would, so refunds/withdrawals have coins to send.
func fundRealm(amount int64) {
	testing.IssueCoins(
		chain.PackageAddress("gno.land/r/g1ycyv3yhdzafd3hudklvmwz2c4lk9rul9w32fh9/paygate"),
		chain.Coins{{Denom: "ugnot", Amount: amount}},
	)
}

func coinBalance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func mustAbort(t *testing.T, substr string, f func()) {
	t.Helper()
	r := revive(f)
	if r == nil {
		t.Fatalf("expected abort containing %q, got success", substr)
	}
	msg, _ := r.(string)
	if !strings.Contains(msg, substr) {
		t.Fatalf("expected abort containing %q, got %q", substr, msg)
	}
}

func eq(t *testing.T, what string, got, want int64) {
	t.Helper()
	if got != want {
		t.Fatalf("%s: got %d, want %d", what, got, want)
	}
}

// setup registers one service as provider and buys 10 credits as buyer.
func setup(cur realm, t *testing.T) int64 {
	t.Helper()
	reset()
	testing.SetRealm(testing.NewUserRealm(providerAddr))
	testing.SetOriginSend(nil)
	id := RegisterService(cross(cur), "Weather API", "Forecast per call", price)
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	testing.SetOriginSend(nil)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10 * price}})
	eq(t, "credits after buy", BuyCredits(cross(cur), id, 10), 10)
	fundRealm(10 * price)
	return id
}

func TestFullMoneyPath(cur realm, t *testing.T) {
	id := setup(cur, t)
	eq(t, "escrow after buy", EscrowHeld(), 10*price)
	eq(t, "buyer credits", CreditOf(buyerAddr, id), 10)

	// Three paid calls.
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	testing.SetOriginSend(nil)
	for i := int64(1); i <= 3; i++ {
		eq(t, "receipt id", CallService(cross(cur), id, "job-1"), i)
	}
	eq(t, "credits after 3 calls", CreditOf(buyerAddr, id), 7)
	eq(t, "provider balance", ProviderBalanceOf(providerAddr), 3*price)
	eq(t, "receipts", ReceiptCount(), 3)
	eq(t, "escrow unchanged by calls", EscrowHeld(), 10*price)

	// Refund 2 unused credits: buyer gets coins back.
	before := coinBalance(buyerAddr)
	RefundCredits(cross(cur), id, 2)
	eq(t, "credits after refund", CreditOf(buyerAddr, id), 5)
	eq(t, "buyer coins after refund", coinBalance(buyerAddr)-before, 2*price)
	eq(t, "escrow after refund", EscrowHeld(), 8*price)

	// Provider withdraws earnings.
	testing.SetRealm(testing.NewUserRealm(providerAddr))
	testing.SetOriginSend(nil)
	pBefore := coinBalance(providerAddr)
	Withdraw(cross(cur), 3*price)
	eq(t, "provider coins after withdraw", coinBalance(providerAddr)-pBefore, 3*price)
	eq(t, "provider balance after withdraw", ProviderBalanceOf(providerAddr), 0)
	eq(t, "escrow after withdraw", EscrowHeld(), 5*price)

	// Invariant: escrow == unused credits value + provider balances.
	eq(t, "invariant", EscrowHeld(),
		CreditOf(buyerAddr, id)*price+ProviderBalanceOf(providerAddr))
}

func TestBuyCreditsRejectsWrongPayment(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(providerAddr))
	testing.SetOriginSend(nil)
	id := RegisterService(cross(cur), "Weather API", "", price)

	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	testing.SetOriginSend(nil)
	// Underpayment.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 9 * price}})
	mustAbort(t, "send exactly 1000ugnot", func() { BuyCredits(cross(cur), id, 10) })
	// Overpayment is also rejected: exact envelope only.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 11 * price}})
	mustAbort(t, "send exactly 1000ugnot", func() { BuyCredits(cross(cur), id, 10) })
	// No envelope at all.
	testing.SetOriginSend(nil)
	mustAbort(t, "send exactly 1000ugnot", func() { BuyCredits(cross(cur), id, 10) })
	// Wrong denom, right amount.
	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: 10 * price}})
	mustAbort(t, "send exactly 1000ugnot", func() { BuyCredits(cross(cur), id, 10) })
	// Right ugnot plus a second denom smuggled in.
	testing.SetOriginSend(chain.Coins{
		{Denom: "ugnot", Amount: 10 * price},
		{Denom: "uatom", Amount: 1},
	})
	mustAbort(t, "send exactly 1000ugnot", func() { BuyCredits(cross(cur), id, 10) })

	eq(t, "no credits minted by bad payments", CreditOf(buyerAddr, id), 0)
	eq(t, "no escrow from bad payments", EscrowHeld(), 0)
}

// The phantom-payment attack: an intermediary realm presents an envelope
// that never landed here. BuyCredits must refuse non-user calls even
// when the envelope amount is exactly right.
func TestBuyCreditsRejectsIntermediaryRealm(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(providerAddr))
	testing.SetOriginSend(nil)
	id := RegisterService(cross(cur), "Weather API", "", price)

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/evil"))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10 * price}})
	mustAbort(t, "direct user call", func() { BuyCredits(cross(cur), id, 10) })
	eq(t, "escrow stays empty", EscrowHeld(), 0)
}

func TestCallRefundWithdrawGuards(cur realm, t *testing.T) {
	id := setup(cur, t)

	// A stranger with no credits cannot call, refund, or withdraw.
	stranger := address("g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx")
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginSend(nil)
	mustAbort(t, "no credits", func() { CallService(cross(cur), id, "") })
	mustAbort(t, "refund exceeds", func() { RefundCredits(cross(cur), id, 1) })
	mustAbort(t, "withdraw exceeds", func() { Withdraw(cross(cur), 1) })
	mustAbort(t, "only the provider", func() { SetActive(cross(cur), id, false) })

	// Buyer cannot refund more than unused, nor withdraw provider money.
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	testing.SetOriginSend(nil)
	mustAbort(t, "refund exceeds", func() { RefundCredits(cross(cur), id, 11) })
	mustAbort(t, "withdraw exceeds", func() { Withdraw(cross(cur), 1) })
	mustAbort(t, "positive", func() { Withdraw(cross(cur), 0) })
	mustAbort(t, "unknown service", func() { CallService(cross(cur), 99, "") })

	// Spend all credits; the next call must abort.
	for i := 0; i < 10; i++ {
		CallService(cross(cur), id, "")
	}
	mustAbort(t, "no credits", func() { CallService(cross(cur), id, "") })
	eq(t, "provider earned all", ProviderBalanceOf(providerAddr), 10*price)
}

func TestPausedService(cur realm, t *testing.T) {
	id := setup(cur, t)

	testing.SetRealm(testing.NewUserRealm(providerAddr))
	testing.SetOriginSend(nil)
	SetActive(cross(cur), id, false)

	// No new credits, no calls while paused...
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	testing.SetOriginSend(nil)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: price}})
	mustAbort(t, "paused", func() { BuyCredits(cross(cur), id, 1) })
	testing.SetOriginSend(nil)
	mustAbort(t, "paused", func() { CallService(cross(cur), id, "") })

	// ...but refunds still work, so buyer money is never trapped.
	RefundCredits(cross(cur), id, 10)
	eq(t, "credits refunded", CreditOf(buyerAddr, id), 0)
	eq(t, "escrow drained", EscrowHeld(), 0)
}

func TestRegisterValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(providerAddr))
	testing.SetOriginSend(nil)
	mustAbort(t, "name must be", func() { RegisterService(cross(cur), "", "", price) })
	mustAbort(t, "price must be", func() { RegisterService(cross(cur), "X", "", 0) })
	mustAbort(t, "price must be", func() { RegisterService(cross(cur), "X", "", -5) })
	eq(t, "no services from invalid input", ServiceCount(), 0)
}

func TestRender(cur realm, t *testing.T) {
	id := setup(cur, t)
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	testing.SetOriginSend(nil)
	CallService(cross(cur), id, "hello")

	home := Render("")
	for _, want := range []string{"Paygate", "Weather API", "100 ugnot", "Paid calls: 1"} {
		if !strings.Contains(home, want) {
			t.Fatalf("Render(\"\") missing %q:\n%s", want, home)
		}
	}
	svc := Render("service/1")
	if !strings.Contains(svc, "Forecast per call") {
		t.Fatalf("Render(service/1) missing description:\n%s", svc)
	}
	rc := Render("receipts")
	if !strings.Contains(rc, "hello") {
		t.Fatalf("Render(receipts) missing note:\n%s", rc)
	}
	if !strings.Contains(Render("service/99"), "not found") {
		t.Fatal("Render(service/99) should say not found")
	}
}

package tipjar

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
	"gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/payments/v1"
)

const alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
const bob = address("g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh")
var mockToken *grc20.Token
var mockLedger *grc20.PrivateLedger
var merchant = chain.PackageAddress(RealmPath)

func registerFixture(cur realm) {
	testing.SetRealm(testing.NewCodeRealm(payments.IMDRealm))
	mockToken, mockLedger = grc20.NewToken("Imara Dollar", "IMD", 6, 0, cur)
	grc20reg.Register(cross(cur), mockToken, "")
}

func fixture(cur realm) {
	if mockToken == nil { registerFixture(cross(cur)) }
	for _, who := range []address{alice, bob, merchant} {
		if balance := mockToken.BalanceOf(who); balance > 0 { mockLedger.Burn(who, balance) }
	}
	mockLedger.Mint(alice, 10000000)
	mockLedger.Approve(alice, merchant, 0)
	orders = avl.Tree{}
	nextID, totalReceived, owner = 1, 0, bob
	testing.SetHeight(100)
	testing.SetOriginSend(chain.Coins{})
}

func makeRequest(cur realm, amount uint64, expiry int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(bob))
	return CreateRequest(cross(cur), amount, "coffee", expiry, bob)
}

func wantPanic(t *testing.T, code string, fn func()) {
	if got := revive(fn); got != code { t.Fatalf("want %s got %v", code, got) }
}

func TestCheckout_imported_kit_settles_real_GRC20_and_records_receipt(cur realm, t *testing.T) {
	fixture(cross(cur))
	id := makeRequest(cross(cur), 100000, 200)
	mockLedger.Approve(alice, merchant, 100000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Checkout(cross(cur), id)
	if Status(id) != "paid" || TotalReceived() != 100000 || mockToken.BalanceOf(bob) != 100000 || mockToken.BalanceOf(alice) != 9900000 { t.Fatal("checkout did not settle") }
	receipt, found := GetReceipt(id)
	if !found || receipt.Payer() != alice || receipt.Payee() != bob || receipt.Amount() != 100000 || receipt.Merchant() != merchant { t.Fatal("bad receipt") }
	if mockToken.BalanceOf(merchant) != 0 || mockToken.TotalSupply() != 10000000 { t.Fatal("custody or supply changed") }
}

func TestCheckout_request_cannot_be_paid_twice(cur realm, t *testing.T) {
	fixture(cross(cur))
	id := makeRequest(cross(cur), 100000, 200)
	mockLedger.Approve(alice, merchant, 200000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Checkout(cross(cur), id)
	wantPanic(t, ErrPaid, func(){ Checkout(cross(cur), id) })
	if mockToken.BalanceOf(bob) != 100000 || mockToken.Allowance(alice, merchant) != 100000 || totalReceived != 100000 { t.Fatal("replay charged twice") }
}

func TestCheckout_failure_leaves_request_open_and_balances_unchanged(cur realm, t *testing.T) {
	fixture(cross(cur))
	id := makeRequest(cross(cur), 100000, 200)
	testing.SetRealm(testing.NewUserRealm(alice))
	wantPanic(t, payments.ErrAllowance, func(){ Checkout(cross(cur), id) })
	if Status(id) != "open" || totalReceived != 0 || mockToken.BalanceOf(bob) != 0 { t.Fatal("failed checkout marked paid") }
	if _, found := GetReceipt(id); found { t.Fatal("receipt fabricated") }
	mockLedger.Approve(alice, merchant, 100000)
	Checkout(cross(cur), id)
	if Status(id) != "paid" { t.Fatal("valid retry not possible") }
}

func TestCancel_only_owner_can_cancel_and_cancelled_request_cannot_charge(cur realm, t *testing.T) {
	fixture(cross(cur))
	id := makeRequest(cross(cur), 100000, 200)
	testing.SetRealm(testing.NewUserRealm(alice))
	wantPanic(t, ErrUnauthorized, func(){ Cancel(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bob))
	Cancel(cross(cur), id)
	wantPanic(t, ErrCancelled, func(){ Cancel(cross(cur), id) })
	mockLedger.Approve(alice, merchant, 100000)
	testing.SetRealm(testing.NewUserRealm(alice))
	wantPanic(t, ErrCancelled, func(){ Checkout(cross(cur), id) })
	if mockToken.Allowance(alice, merchant) != 100000 || totalReceived != 0 { t.Fatal("cancelled invoice charged") }
}

func TestCreateRequest_only_owner_can_set_amount_memo_expiry_and_payee(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	wantPanic(t, ErrUnauthorized, func(){ CreateRequest(cross(cur), 1, "redirect", 200, alice) })
	if nextID != 1 || orders.Size() != 0 { t.Fatal("unauthorized request created") }
	id := makeRequest(cross(cur), 100000, 200)
	r, found := GetRequest(id)
	if !found || r.Amount() != 100000 || r.Memo() != "coffee" || r.ExpiresAt() != 200 || r.Payee() != bob { t.Fatal("request values changed") }
}

func TestCheckout_expires_at_exact_height_without_charging(cur realm, t *testing.T) {
	fixture(cross(cur))
	id := makeRequest(cross(cur), 100000, 101)
	mockLedger.Approve(alice, merchant, 100000)
	testing.SetHeight(101)
	testing.SetRealm(testing.NewUserRealm(alice))
	wantPanic(t, payments.ErrExpired, func(){ Checkout(cross(cur), id) })
	if Status(id) != "expired" || totalReceived != 0 || mockToken.Allowance(alice, merchant) != 100000 { t.Fatal("expiry changed state") }
}

func TestCheckout_missing_ID_and_payer_impersonation_are_refused(cur realm, t *testing.T) {
	fixture(cross(cur))
	id := makeRequest(cross(cur), 100000, 200)
	mockLedger.Approve(alice, merchant, 100000)
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/payments/attacker"))
	wantPanic(t, payments.ErrBalance, func(){ Checkout(cross(cur), id) })
	wantPanic(t, ErrMissing, func(){ Checkout(cross(cur), 9999) })
	if mockToken.BalanceOf(alice) != 10000000 || mockToken.Allowance(alice, merchant) != 100000 { t.Fatal("proxy spent victim's allowance") }
}

func TestTipjar_native_send_refused_on_every_entry_point(cur realm, t *testing.T) {
	fixture(cross(cur))
	id := makeRequest(cross(cur), 1, 200)
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	testing.SetRealm(testing.NewUserRealm(bob))
	wantPanic(t, ErrNativeSend, func(){ CreateRequest(cross(cur), 1, "", 200, bob) })
	wantPanic(t, ErrNativeSend, func(){ Cancel(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	wantPanic(t, ErrNativeSend, func(){ Checkout(cross(cur), id) })
	if nextID != 2 || totalReceived != 0 { t.Fatal("native call changed state") }
}

func TestCreateRequest_bounds_do_not_consume_IDs(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	wantPanic(t, payments.ErrAmount, func(){ CreateRequest(cross(cur), 0, "", 200, bob) })
	wantPanic(t, payments.ErrPayee, func(){ CreateRequest(cross(cur), 1, "", 200, address("")) })
	wantPanic(t, ErrLimit, func(){ CreateRequest(cross(cur), 1, "", 100, bob) })
	wantPanic(t, ErrLimit, func(){ CreateRequest(cross(cur), 1, "", 100+MaxLifetimeBlocks+1, bob) })
	if nextID != 1 || orders.Size() != 0 { t.Fatal("invalid create consumed ID") }
}

func TestRender_bounded_paging_escape_and_checkout_links(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	for i := 0; i < 25; i++ { CreateRequest(cross(cur), 100000, "[bad](javascript:alert)", 200, bob) }
	first, next := Render(""), Render("page/20")
	if strings.Count(first, "- [Request ") != 20 || strings.Count(next, "- [Request ") != 5 { t.Fatal("unbounded listing") }
	if !strings.Contains(first, "Next page") || strings.Contains(first, " · [bad](javascript:alert)") { t.Fatal("unsafe memo") }
	page := Render("request/1")
	if !strings.Contains(page, "amount=100000") || !strings.Contains(page, "spender="+string(merchant)) || !strings.Contains(page, "func=Checkout&id=1") { t.Fatal("checkout links not pinned") }
	if !strings.Contains(Render("request/999"), "not found") || !strings.Contains(Render("request/1x"), "Invalid") || !strings.Contains(Render("page/99999999999999999"), "Page not found") { t.Fatal("invalid route") }
}

func TestCheckout_seeded_sequence_preserves_payment_invariants(cur realm, t *testing.T) {
	fixture(cross(cur))
	ids := make([]uint64, 32)
	for i := 0; i < 32; i++ { ids[i] = makeRequest(cross(cur), uint64(100+i*17), int64(130+i)) }
	seed := uint64(81731)
	for step := 0; step < 128; step++ {
		seed = (seed*1664525+1013904223)%4294967296
		id := ids[seed%32]
		if seed%5 == 0 {
			testing.SetRealm(testing.NewUserRealm(bob))
			revive(func(){ Cancel(cross(cur), id) })
		} else {
			r, _ := GetRequest(id)
			allowance := int64(r.Amount())
			if seed%3 == 0 { allowance-- }
			mockLedger.Approve(alice, merchant, allowance)
			testing.SetRealm(testing.NewUserRealm(alice))
			revive(func(){ Checkout(cross(cur), id) })
		}
		if step%8 == 0 { testing.SetHeight(int64(100+step)) }
		var paid uint64
		for _, check := range ids {
			if receipt, found := GetReceipt(check); found {
				request, _ := GetRequest(check)
				if Status(check) != "paid" || receipt.Amount() != request.Amount() || receipt.Payee() != request.Payee() || receipt.Payer() != alice || receipt.Height() >= request.ExpiresAt() { t.Fatal("wrong or expired receipt") }
				paid += receipt.Amount()
			}
		}
		if paid != totalReceived || paid != uint64(mockToken.BalanceOf(bob)) || mockToken.BalanceOf(alice)+mockToken.BalanceOf(bob) != mockToken.TotalSupply() || mockToken.TotalSupply() != 10000000 || mockToken.BalanceOf(merchant) != 0 { t.Fatalf("invariant failed at step %d", step) }
	}
}

func TestCheckout_total_overflow_is_checked_before_spending(cur realm, t *testing.T) {
	fixture(cross(cur))
	id := makeRequest(cross(cur), 1, 200)
	totalReceived = payments.MaxAmount
	mockLedger.Approve(alice, merchant, 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	wantPanic(t, ErrLimit, func(){ Checkout(cross(cur), id) })
	if mockToken.BalanceOf(bob) != 0 || mockToken.Allowance(alice, merchant) != 1 || Status(id) != "open" { t.Fatal("overflow changed balances or status") }
}

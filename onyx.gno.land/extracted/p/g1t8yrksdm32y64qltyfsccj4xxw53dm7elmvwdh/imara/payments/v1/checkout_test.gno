package payments

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/grc20/v0"
)

const alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
const bob = address("g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh")
const testMerchantPath = "gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/payments/v1"
var testMerchant = chain.PackageAddress(testMerchantPath)

func tokenFixture(cur realm) (*grc20.Token, *grc20.PrivateLedger) {
	testing.SetRealm(testing.NewCodeRealm(IMDRealm))
	token, ledger := grc20.NewToken("Imara Dollar", "IMD", 6, 0, cur)
	if err := ledger.Mint(alice, 10000000); err != nil { panic(err) }
	return token, ledger
}

func paymentFixture(cur realm) (*grc20.Token, *grc20.PrivateLedger) {
	testing.SetHeight(100)
	testing.SetOriginSend(chain.Coins{})
	token, ledger := tokenFixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	return token, ledger
}

func settle(cur realm, request Request, token *grc20.Token) (Receipt, string) {
	return Checkout(0, cur, request, token)
}

func request(t *testing.T, amount uint64, expiry int64) Request {
	r, code := NewRequest(amount, "coffee", expiry, bob)
	if code != "" { t.Fatal(code) }
	return r
}

func TestCheckout_transfers_exact_IMD_to_fixed_payee(cur realm, t *testing.T) {
	token, ledger := paymentFixture(cross(cur))
	ledger.Approve(alice, testMerchant, 300000)
	testing.SetRealm(testing.NewUserRealm(alice))
	r, code := settle(cross(cur), request(t, 100000, 101), token)
	if code != "" { t.Fatal(code) }
	if token.BalanceOf(alice) != 9900000 || token.BalanceOf(bob) != 100000 || token.Allowance(alice, testMerchant) != 200000 { t.Fatal("wrong transfer or allowance") }
	if r.Payer() != alice || r.Payee() != bob || r.Amount() != 100000 || r.Height() != 100 || r.Merchant() != testMerchant || r.Memo() != "coffee" { t.Fatal("wrong receipt") }
	if token.TotalSupply() != 10000000 || token.BalanceOf(testMerchant) != 0 { t.Fatal("minting or custody") }
}

func TestCheckout_no_allowance_does_not_change_balances(cur realm, t *testing.T) {
	token, _ := paymentFixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	_, code := settle(cross(cur), request(t, 100000, 200), token)
	if code != ErrAllowance || token.BalanceOf(alice) != 10000000 || token.BalanceOf(bob) != 0 { t.Fatal("unapproved payment changed state", code) }
}

func TestCheckout_approval_to_another_realm_does_not_authorize_checkout(cur realm, t *testing.T) {
	token, ledger := paymentFixture(cross(cur))
	other := chain.PackageAddress("gno.land/r/payments/other")
	ledger.Approve(alice, other, 100000)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, code := settle(cross(cur), request(t, 100000, 200), token)
	if code != ErrAllowance || token.Allowance(alice, other) != 100000 { t.Fatal("wrong spender accepted") }
}

func TestCheckout_insufficient_balance_preserves_allowance(cur realm, t *testing.T) {
	token, ledger := paymentFixture(cross(cur))
	ledger.Approve(alice, testMerchant, 20000000)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, code := settle(cross(cur), request(t, 10000001, 200), token)
	if code != ErrBalance || token.Allowance(alice, testMerchant) != 20000000 || token.BalanceOf(bob) != 0 { t.Fatal("failed transfer consumed allowance") }
}

func TestCheckout_expiry_is_exclusive_and_preserves_allowance(cur realm, t *testing.T) {
	token, ledger := paymentFixture(cross(cur))
	ledger.Approve(alice, testMerchant, 100000)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, code := settle(cross(cur), request(t, 100000, 100), token)
	if code != ErrExpired || token.Allowance(alice, testMerchant) != 100000 { t.Fatal("expired payment accepted") }
}

func TestCheckout_never_uses_origin_caller_as_the_payer(cur realm, t *testing.T) {
	token, ledger := paymentFixture(cross(cur))
	ledger.Approve(alice, testMerchant, 100000)
	mallory := chain.PackageAddress("gno.land/r/payments/mallory")
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/payments/mallory"))
	_, code := settle(cross(cur), request(t, 100000, 200), token)
	if code != ErrBalance || token.BalanceOf(alice) != 10000000 || token.Allowance(alice, testMerchant) != 100000 || token.BalanceOf(mallory) != 0 { t.Fatal("victim was charged through a proxy") }
}

func TestCheckout_rejects_attached_native_coins(cur realm, t *testing.T) {
	token, ledger := paymentFixture(cross(cur))
	ledger.Approve(alice, testMerchant, 100000)
	for _, coins := range []chain.Coins{{{"ugnot", 1}}, {{"other", 1}}, {{"ugnot", 1}, {"other", 1}}} {
		testing.SetOriginSend(coins)
		testing.SetRealm(testing.NewUserRealm(alice))
		_, code := settle(cross(cur), request(t, 100000, 200), token)
		if code != ErrNativeSend || token.Allowance(alice, testMerchant) != 100000 { t.Fatal("native payment accepted") }
	}
}

func TestCheckout_rejects_self_payment_without_consuming_allowance(cur realm, t *testing.T) {
	token, ledger := paymentFixture(cross(cur))
	ledger.Approve(alice, testMerchant, 100000)
	r, _ := NewRequest(100000, "", 200, alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, code := settle(cross(cur), r, token)
	if code != ErrSelfPayment || token.Allowance(alice, testMerchant) != 100000 { t.Fatal("self payment") }
}

func TestCheckout_rejects_nil_and_counterfeit_IMD(cur realm, t *testing.T) {
	_, _ = paymentFixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	_, code := settle(cross(cur), request(t, 1, 200), nil)
	if code != ErrToken { t.Fatal("nil token accepted") }
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/payments/counterfeit"))
	fake, _ := grc20.NewToken("Imara Dollar", "IMD", 6, 0, cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, code = settle(cross(cur), request(t, 1, 200), fake)
	if code != ErrToken { t.Fatal("matching symbol accepted as real IMD") }
}

func TestRequest_rejects_bad_amount_payee_expiry_and_memo(t *testing.T) {
	cases := []struct{ amount uint64; memo string; expiry int64; payee address; want string }{
		{0, "", 1, bob, ErrAmount}, {1<<63, "", 1, bob, ErrAmount},
		{1, "", 1, address(""), ErrPayee}, {1, "", 0, bob, ErrExpiry},
		{1, "", -1, bob, ErrExpiry}, {1, strings.Repeat("a", 161), 1, bob, ErrMemo},
		{1, "bad\nrequest", 1, bob, ErrMemo}, {1, "bad\x00request", 1, bob, ErrMemo}, {1, "\xff", 1, bob, ErrMemo},
	}
	for _, c := range cases {
		_, code := NewRequest(c.amount, c.memo, c.expiry, c.payee)
		if code != c.want { t.Fatal("wrong validation", code, c.want) }
	}
}

func TestRequest_bounds_and_unicode_are_preserved(t *testing.T) {
	r, code := NewRequest(MaxAmount, strings.Repeat("a", 160), 1<<63-1, bob)
	if code != "" || r.Amount() != MaxAmount || len(r.Memo()) != 160 || r.ExpiresAt() != 1<<63-1 || r.Payee() != bob { t.Fatal("boundary rejected") }
	if r.ValidateAt(-1) != ErrExpiry || r.ValidateAt(1<<63-1) != ErrExpired || r.ValidateAt(0) != "" { t.Fatal("height boundary") }
	_, code = NewRequest(1, "Thank you · 谢谢", 2, bob)
	if code != "" { t.Fatal("unicode memo") }
	var zero Request
	if zero.ValidateAt(0) != ErrAmount { t.Fatal("zero request accepted") }
}

func foreignContext(cur realm, r Request, token *grc20.Token) string {
	_, code := Checkout(0, cur.Previous(), r, token)
	return code
}

func TestCheckout_rejects_stale_or_foreign_realm_context(cur realm, t *testing.T) {
	token, ledger := paymentFixture(cross(cur))
	ledger.Approve(alice, testMerchant, 100000)
	testing.SetRealm(testing.NewUserRealm(alice))
	if code := foreignContext(cross(cur), request(t, 100000, 200), token); code != ErrRealm { t.Fatal("foreign realm accepted", code) }
	if token.Allowance(alice, testMerchant) != 100000 { t.Fatal("foreign context consumed allowance") }
}

func TestCheckout_realm_payer_spends_only_its_own_approved_IMD(cur realm, t *testing.T) {
	token, ledger := paymentFixture(cross(cur))
	payerPath := "gno.land/r/payments/client"
	payer := chain.PackageAddress(payerPath)
	ledger.Mint(payer, 100000)
	ledger.Approve(payer, testMerchant, 100000)
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm(payerPath))
	r, code := settle(cross(cur), request(t, 100000, 200), token)
	if code != "" || r.Payer() != payer || token.BalanceOf(payer) != 0 || token.BalanceOf(alice) != 10000000 || token.BalanceOf(bob) != 100000 { t.Fatal("realm payer was misidentified", code) }
}

func TestCheckout_exact_identity_with_wrong_decimals_is_refused(cur realm, t *testing.T) {
	testing.SetHeight(100)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewCodeRealm(IMDRealm))
	token, _ := grc20.NewToken("Imara Dollar", "IMD", 8, 0, cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, code := settle(cross(cur), request(t, 1, 200), token)
	if code != ErrToken { t.Fatal("wrong decimals accepted") }
}

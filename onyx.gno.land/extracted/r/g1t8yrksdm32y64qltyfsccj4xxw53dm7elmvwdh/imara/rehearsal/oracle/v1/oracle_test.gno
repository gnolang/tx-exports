package oracle

import (
	"chain"
	"chain/runtime"
	"testing"
)

func resetOracle() {
	samples = [3]sample{}
	testing.SetHeight(100)
	testing.SetOriginSend(chain.Coins{})
}
func post(cur realm, who address, value int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	Submit(cross(cur), Symbol, value)
}
func wantPrice(t *testing.T, value int64, count int, available bool) {
	p, n, ok := GetPrice(Symbol)
	if p != value || n != count || ok != available { t.Fatalf("price=%d count=%d ok=%v", p, n, ok) }
}
func denied(t *testing.T, code string, f func()) {
	if err := revive(f); err != code { t.Fatalf("wanted %s got %v", code, err) }
}
func TestOracle_zero_and_one_sample_freeze(cur realm, t *testing.T) {
	resetOracle()
	wantPrice(t, 0, 0, false)
	post(cross(cur), attester1, 100000000)
	wantPrice(t, 0, 1, false)
}
func TestOracle_two_sample_mean_floors_and_three_sample_median(cur realm, t *testing.T) {
	resetOracle()
	post(cross(cur), attester1, 100000001)
	post(cross(cur), attester2, 100000000)
	wantPrice(t, 100000000, 2, true)
	post(cross(cur), attester3, MaxPrice)
	wantPrice(t, 100000001, 3, true)
}
func TestOracle_one_expired_signer_keeps_two_fresh(cur realm, t *testing.T) {
	resetOracle()
	post(cross(cur), attester1, 100000000)
	testing.SetHeight(101)
	post(cross(cur), attester2, 200000000)
	post(cross(cur), attester3, 300000000)
	testing.SetHeight(1001)
	wantPrice(t, 250000000, 2, true)
	testing.SetHeight(1002)
	wantPrice(t, 0, 0, false)
}
func TestOracle_exact_stale_boundary_and_future_height(cur realm, t *testing.T) {
	resetOracle()
	post(cross(cur), attester1, MinPrice)
	post(cross(cur), attester2, MaxPrice)
	testing.SetHeight(1000)
	wantPrice(t, MinPrice+(MaxPrice-MinPrice)/2, 2, true)
	testing.SetHeight(1001)
	wantPrice(t, 0, 0, false)
	testing.SetHeight(99)
	wantPrice(t, 0, 0, false)
}
func TestOracle_overwrite_never_counts_one_signer_twice(cur realm, t *testing.T) {
	resetOracle()
	post(cross(cur), attester1, MinPrice)
	post(cross(cur), attester1, MaxPrice)
	wantPrice(t, 0, 1, false)
	p, h, set := GetAttestation(attester1)
	if p != MaxPrice || h != 100 || !set { t.Fatal("overwrite missing") }
}
func TestOracle_unauthorised_and_indirect_callers_refused(cur realm, t *testing.T) {
	resetOracle()
	testing.SetRealm(testing.NewUserRealm("g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh"))
	denied(t, ErrNotAttester, func() { Submit(cross(cur), Symbol, MinPrice) })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/indirect"))
	denied(t, ErrNotUserCall, func() { Submit(cross(cur), Symbol, MinPrice) })
	wantPrice(t, 0, 0, false)
}
func TestOracle_MsgRun_same_signer_address_is_not_a_user_call(cur realm, t *testing.T) {
	resetOracle()
	ctx := testing.GetContext()
	ctx.CurrentRealm = testing.NewUserRealm(attester1)
	testing.SetContext(ctx)
	// A run realm has the user's address but a nonempty ephemeral package path.
	ctx = testing.GetContext()
	ctx.CurrentRealm = runtime.NewRealm(attester1, "gno.land/e/" + string(attester1) + "/run")
	testing.SetContext(ctx)
	denied(t, ErrNotUserCall, func() { Submit(cross(cur), Symbol, MinPrice) })
}
func TestOracle_attached_coins_refused(cur realm, t *testing.T) {
	resetOracle()
	testing.SetRealm(testing.NewUserRealm(attester1))
	for _, coins := range []chain.Coins{{{"ugnot", 1}}, {{"other", 1}}, {{"ugnot", 1}, {"other", 1}}} {
		testing.SetOriginSend(coins)
		denied(t, ErrBadSend, func() { Submit(cross(cur), Symbol, MinPrice) })
	}
	wantPrice(t, 0, 0, false)
}
func TestOracle_price_bounds_symbol_and_height_refused(cur realm, t *testing.T) {
	resetOracle()
	testing.SetRealm(testing.NewUserRealm(attester1))
	for _, price := range []int64{-1, 0, MinPrice-1, MaxPrice+1, 9223372036854775807} {
		denied(t, ErrBadPrice, func() { Submit(cross(cur), Symbol, price) })
	}
	denied(t, ErrBadSymbol, func() { Submit(cross(cur), "OTHER/USD", MinPrice) })
	testing.SetHeight(0)
	denied(t, ErrBadHeight, func() { Submit(cross(cur), Symbol, MinPrice) })
}
func TestOracle_unknown_symbol_and_signer_unavailable(cur realm, t *testing.T) {
	resetOracle()
	post(cross(cur), attester1, MinPrice)
	post(cross(cur), attester2, MaxPrice)
	p, count, ok := GetPrice("OTHER/USD")
	if p != 0 || count != 0 || ok { t.Fatal("unknown symbol available") }
	p, h, set := GetAttestation("g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh")
	if p != 0 || h != 0 || set { t.Fatal("unknown signer visible") }
}
func TestOracle_many_posts_keep_exactly_three_records(cur realm, t *testing.T) {
	resetOracle()
	for i := 0; i < 100; i++ {
		testing.SetHeight(int64(100+i))
		post(cross(cur), attester1, MinPrice+int64(i))
		post(cross(cur), attester2, MaxPrice-int64(i))
		post(cross(cur), attester3, 100000000)
		if len(samples) != 3 { t.Fatal("storage grew") }
		wantPrice(t, 100000000, 3, true)
	}
}

func TestOracle_origin_identity_cannot_forge_the_immediate_signer(cur realm, t *testing.T) {
	resetOracle()
	ctx := testing.GetContext()
	ctx.OriginCaller = attester1
	ctx.CurrentRealm = testing.NewUserRealm("g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh")
	testing.SetContext(ctx)
	denied(t, ErrNotUserCall, func() { Submit(cross(cur), Symbol, MinPrice) })
	wantPrice(t, 0, 0, false)
}
func TestOracle_median_is_independent_of_signer_order(cur realm, t *testing.T) {
	for _, values := range [][3]int64{{MinPrice, 100000000, MaxPrice}, {MinPrice, MaxPrice, 100000000}, {100000000, MinPrice, MaxPrice}, {100000000, MaxPrice, MinPrice}, {MaxPrice, MinPrice, 100000000}, {MaxPrice, 100000000, MinPrice}} {
		resetOracle()
		post(cross(cur), attester1, values[0])
		post(cross(cur), attester2, values[1])
		post(cross(cur), attester3, values[2])
		wantPrice(t, 100000000, 3, true)
	}
}

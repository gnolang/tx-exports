package clockwork_escrow

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	seller   = testutils.TestAddress("seller")
	buyer    = testutils.TestAddress("buyer")
	stranger = testutils.TestAddress("stranger")
	realmAdr = chain.PackageAddress("gno.land/r/g1sg7vrq6fcf7uk0fzl9hw5hn9fwdujy88x8fx20/clockwork_escrow")
)

const price = 500

const (
	msgRole    = "clockwork: caller lacks the required role"
	msgGuard   = "clockwork: guard rejected the transition: only the buyer"
	msgWrong   = "clockwork: transition not allowed from current state"
	msgExact   = "escrow: send exactly 500ugnot"
	msgNoCoins = "escrow: this call takes no coins"
)

func ugnot(n int64) chain.Coins { return chain.Coins{{Denom: "ugnot", Amount: n}} }

func balance(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }

// SetRealm applies only to the frame that calls it (NOTES.md item 1), so
// every test sets the caller itself before each cross call. These helpers
// take no caller and only do the coin bookkeeping a real chain does.

// pay marks price ugnot as sent with the next call and lands it at the
// realm, as the bank module does for a `maketx call -send`.
func pay() {
	testing.SetOriginSend(ugnot(price))
	testing.IssueCoins(realmAdr, ugnot(price))
}

func noCoins() { testing.SetOriginSend(nil) }

func TestDeclarationIsData(t *testing.T) {
	uassert.Equal(t, 5, len(escrow.States))
	uassert.Equal(t, 4, len(escrow.Transitions))
	for _, name := range []string{"deposit", "release"} {
		tr, ok := escrow.TransitionByName(name)
		urequire.True(t, ok)
		uassert.True(t, tr.Guard != nil, name+" must be buyer-only")
	}
	for _, name := range []string{"deliver", "refund"} {
		tr, _ := escrow.TransitionByName(name)
		uassert.Equal(t, "owner", tr.Role)
	}
}

func TestOpenRejectsBadInput(cur realm, t *testing.T) {
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.AbortsWithMessage(t, cur, "escrow: amount must be positive", func() { Open(cross(cur), buyer, 0) })
	uassert.AbortsContains(t, cur, "participant listed twice", func() { Open(cross(cur), seller, price) })
	uassert.AbortsContains(t, cur, "bad participant address", func() { Open(cross(cur), address("nope"), price) })
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, msgNoCoins, func() { Open(cross(cur), buyer, price) })
	noCoins()
}

func TestReleasePaysSellerOnce(cur realm, t *testing.T) {
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Open(cross(cur), buyer, price)
	sellerBefore := balance(seller)

	testing.SetRealm(testing.NewUserRealm(buyer))
	pay()
	uassert.Equal(t, "ok v1", Transition(cross(cur), id, "deposit", 0))
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.Equal(t, "ok v2", Transition(cross(cur), id, "deliver", 1))
	testing.SetRealm(testing.NewUserRealm(buyer))
	uassert.Equal(t, "ok v3", Transition(cross(cur), id, "release", 2))

	state, ver, flagged := DealState(id)
	uassert.Equal(t, "released", state)
	uassert.Equal(t, 3, ver)
	uassert.False(t, flagged)
	uassert.Equal(t, sellerBefore+price, balance(seller))

	// Double release: the deal is terminal, nothing moves, nobody is paid.
	testing.SetRealm(testing.NewUserRealm(buyer))
	uassert.AbortsWithMessage(t, cur, msgWrong, func() { Transition(cross(cur), id, "release", 3) })
	uassert.Equal(t, sellerBefore+price, balance(seller))
}

func TestDepositWrongAmountRejected(cur realm, t *testing.T) {
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Open(cross(cur), buyer, price)

	bad := []chain.Coins{
		nil,
		ugnot(price - 1),
		ugnot(price + 1),
		chain.Coins{{Denom: "uatom", Amount: price}},
		chain.Coins{{Denom: "uatom", Amount: 1}, {Denom: "ugnot", Amount: price}},
	}
	testing.SetRealm(testing.NewUserRealm(buyer))
	for _, sent := range bad {
		testing.SetOriginSend(sent)
		uassert.AbortsWithMessage(t, cur, msgExact, func() { Transition(cross(cur), id, "deposit", 0) })
	}
	noCoins()
	state, ver, _ := DealState(id)
	uassert.Equal(t, "open", state)
	uassert.Equal(t, 0, ver)
}

func TestDepositOnlyByBuyerDirectly(cur realm, t *testing.T) {
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Open(cross(cur), buyer, price)

	testing.SetOriginSend(ugnot(price))
	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.AbortsWithMessage(t, cur, msgGuard, func() { Transition(cross(cur), id, "deposit", 0) })
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, msgRole, func() { Transition(cross(cur), id, "deposit", 0) })
	// A code realm in between could keep the coins: OriginSend is not proof of receipt.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/wrapper"))
	uassert.AbortsWithMessage(t, cur, "escrow: deposit must be a direct call", func() {
		Transition(cross(cur), id, "deposit", 0)
	})
	noCoins()
	state, _, _ := DealState(id)
	uassert.Equal(t, "open", state)
}

func TestStaleDepositAbortsWithoutFlag(cur realm, t *testing.T) {
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Open(cross(cur), buyer, price)

	testing.SetOriginSend(ugnot(price))
	testing.SetRealm(testing.NewUserRealm(buyer))
	uassert.AbortsContains(t, cur, "clockwork: version conflict", func() { Transition(cross(cur), id, "deposit", 4) })
	noCoins()
	state, _, flagged := DealState(id)
	uassert.Equal(t, "open", state)
	uassert.False(t, flagged, "a stale deposit must revert, coins included")
}

func TestReleaseOnlyByBuyer(cur realm, t *testing.T) {
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Open(cross(cur), buyer, price)
	testing.SetRealm(testing.NewUserRealm(buyer))
	pay()
	Transition(cross(cur), id, "deposit", 0)
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	Transition(cross(cur), id, "deliver", 1)
	sellerBefore := balance(seller)

	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.AbortsWithMessage(t, cur, msgGuard, func() { Transition(cross(cur), id, "release", 2) })
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, msgRole, func() { Transition(cross(cur), id, "release", 2) })
	uassert.Equal(t, sellerBefore, balance(seller))
	state, _, _ := DealState(id)
	uassert.Equal(t, "delivered", state)
}

func TestRefundPaysBuyer(cur realm, t *testing.T) {
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Open(cross(cur), buyer, price)
	testing.SetRealm(testing.NewUserRealm(buyer))
	pay()
	Transition(cross(cur), id, "deposit", 0)
	noCoins()
	buyerBefore := balance(buyer)

	testing.SetRealm(testing.NewUserRealm(buyer))
	uassert.AbortsWithMessage(t, cur, msgRole, func() { Transition(cross(cur), id, "refund", 1) })
	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.Equal(t, "ok v2", Transition(cross(cur), id, "refund", 1))
	uassert.Equal(t, buyerBefore+price, balance(buyer))
	state, _, _ := DealState(id)
	uassert.Equal(t, "refunded", state)
}

func TestRefundAfterReviewPaysBuyer(cur realm, t *testing.T) {
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Open(cross(cur), buyer, price)
	testing.SetRealm(testing.NewUserRealm(buyer))
	pay()
	Transition(cross(cur), id, "deposit", 0)
	noCoins()
	buyerBefore := balance(buyer)

	// The buyer acts on a stale page: the deal is flagged, not moved.
	testing.SetRealm(testing.NewUserRealm(buyer))
	out := Transition(cross(cur), id, "release", 0)
	uassert.True(t, strings.HasPrefix(out, "conflict:"))
	_, _, flagged := DealState(id)
	uassert.True(t, flagged)
	uassert.AbortsWithMessage(t, cur, "clockwork: only the instance owner can resolve", func() {
		Resolve(cross(cur), id, "refund", 1)
	})

	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.Equal(t, "ok v2", Resolve(cross(cur), id, "refund", 1))
	uassert.Equal(t, buyerBefore+price, balance(buyer))
	state, _, flagged := DealState(id)
	uassert.Equal(t, "refunded", state)
	uassert.False(t, flagged)
}

func TestReviewCannotFundOrReleaseForSeller(cur realm, t *testing.T) {
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Open(cross(cur), buyer, price)

	// Flag an open deal, then try to resolve it into "funded" without coins.
	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.True(t, strings.HasPrefix(Transition(cross(cur), id, "deliver", 9), "conflict:"))
	uassert.AbortsWithMessage(t, cur, msgGuard, func() { Resolve(cross(cur), id, "deposit", 0) })

	// Fund and deliver, flag again, then try to release to the seller.
	Resolve(cross(cur), id, "", 0)
	testing.SetRealm(testing.NewUserRealm(buyer))
	pay()
	Transition(cross(cur), id, "deposit", 1)
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	Transition(cross(cur), id, "deliver", 2)
	testing.SetRealm(testing.NewUserRealm(buyer))
	Transition(cross(cur), id, "release", 0)
	sellerBefore := balance(seller)
	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.AbortsWithMessage(t, cur, msgGuard, func() { Resolve(cross(cur), id, "release", 3) })
	uassert.Equal(t, sellerBefore, balance(seller))
	state, _, _ := DealState(id)
	uassert.Equal(t, "delivered", state)
}

func TestFlaggedFinishedDealIsNotPaidTwice(cur realm, t *testing.T) {
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Open(cross(cur), buyer, price)
	testing.SetRealm(testing.NewUserRealm(buyer))
	pay()
	Transition(cross(cur), id, "deposit", 0)
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	Transition(cross(cur), id, "refund", 1)
	buyerBefore := balance(buyer)

	// A stale call on the finished deal flags it; resolving "stay" must not pay again.
	testing.SetRealm(testing.NewUserRealm(buyer))
	Transition(cross(cur), id, "release", 0)
	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.Equal(t, "ok v3", Resolve(cross(cur), id, "", 2))
	uassert.Equal(t, buyerBefore, balance(buyer))
}

func TestCallsOtherThanDepositTakeNoCoins(cur realm, t *testing.T) {
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Open(cross(cur), buyer, price)
	testing.SetRealm(testing.NewUserRealm(buyer))
	pay()
	Transition(cross(cur), id, "deposit", 0)

	testing.SetOriginSend(ugnot(1))
	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.AbortsWithMessage(t, cur, msgNoCoins, func() { Transition(cross(cur), id, "deliver", 1) })
	uassert.AbortsWithMessage(t, cur, msgNoCoins, func() { Resolve(cross(cur), id, "", 1) })
	noCoins()
}

func TestUnknownDealAndBadArgs(cur realm, t *testing.T) {
	noCoins()
	testing.SetRealm(testing.NewUserRealm(buyer))
	uassert.AbortsWithMessage(t, cur, "escrow: unknown deal", func() { Transition(cross(cur), "9999999", "deposit", 0) })
	uassert.AbortsWithMessage(t, cur, "escrow: argument too long", func() {
		Transition(cross(cur), strings.Repeat("9", 40), "deposit", 0)
	})
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Open(cross(cur), buyer, price)
	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.AbortsWithMessage(t, cur, "escrow: negative version", func() { Transition(cross(cur), id, "deliver", -1) })
	uassert.AbortsWithMessage(t, cur, "clockwork: unknown transition", func() { Transition(cross(cur), id, "steal", 0) })
}

func TestRenderPages(cur realm, t *testing.T) {
	noCoins()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Open(cross(cur), buyer, price)

	home := Render("")
	uassert.True(t, strings.Contains(home, "Testnet GNOT only. Not a financial product."))
	uassert.True(t, strings.Contains(home, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(home, "(:d/"+id+")"))
	uassert.True(t, strings.Contains(home, "GNO Network General Public License v6"))

	page := Render("d/" + id)
	uassert.True(t, strings.Contains(page, "Testnet GNOT only. Not a financial product."))
	uassert.True(t, strings.Contains(page, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(page, "Amount: **500 ugnot**"))
	uassert.True(t, strings.Contains(page, "send=500ugnot"), "deposit link carries the exact send")
	uassert.True(t, strings.Contains(page, "## Instance "+id))

	uassert.True(t, strings.Contains(Render("d/<b>x"), "# Unknown deal"))
	uassert.True(t, strings.Contains(Render("nowhere/at/all"), "# Not found"))
}

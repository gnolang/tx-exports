// Package swap lets a buyer pay a Legit invoice with another token through GnoSwap.
//
// The token is swapped for wrapped GNOT, and core pulls that straight to the seller.
// wugnot.Withdraw only accepts direct user calls, so no realm can unwrap: sellers
// receive wugnot and can unwrap it 1:1 themselves. Any shortfall reverts everything.
package swap

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/core/v1"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/registry/v1"
	"gno.land/r/gnoswap/router"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	routerPath = "gno.land/r/gnoswap/router"
	corePath   = "gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/core/v1"
)

func fail(code string) { panic("legit: " + code) }

// PayInvoice pays an open invoice with token, an allowlisted grc20reg key. First
// approve this realm to spend maxIn. route is GnoSwap's "IN:OUT:FEE" (hops joined by
// *POOL*) and is ignored when paying with wugnot itself. At most maxIn is spent, the
// deadline is unix seconds, and anything left over goes back to the caller.
// @auth anyone, called directly
// @gas 200_000_000 (measured 168M through a GnoSwap route on Onyx)
func PayInvoice(cur realm, invoiceID, token string, maxIn int64, route string, deadline int64) {
	// Direct user calls only: this also stops a token in the route from re-entering.
	if !cur.Previous().IsUserCall() {
		fail("NOT_ALLOWED")
	}
	if len(unsafe.OriginSend()) != 0 {
		fail("NO_COINS") // native coins sent here would be stuck
	}
	if !registry.TokenAllowed(token) {
		fail("TOKEN_NOT_ALLOWED")
	}
	if maxIn <= 0 {
		fail("BAD_AMOUNT")
	}
	inv, ok := core.GetInvoice(invoiceID)
	if !ok {
		fail("UNKNOWN_INVOICE")
	}
	if inv.Status != core.InvOpen {
		fail("NOT_OPEN")
	}
	payer, self := cur.Previous().Address(), cur.Address()
	in, out := grc20reg.MustGet(token), grc20reg.MustGet(core.WugnotKey)
	inBefore, outBefore := in.BalanceOf(self), out.BalanceOf(self)

	if token == core.WugnotKey {
		if maxIn < inv.Amount {
			fail("SLIPPAGE")
		}
		grc20reg.TransferFrom(0, cur, token, payer, self, inv.Amount)
	} else {
		grc20reg.TransferFrom(0, cur, token, payer, self, maxIn)
		spender := chain.PackageAddress(routerPath)
		grc20reg.Approve(0, cur, token, spender, maxIn)
		router.ExactOutSwapRoute(cross(cur), token, core.WugnotKey, strconv.FormatInt(inv.Amount, 10),
			route, "100", strconv.FormatInt(maxIn, 10), deadline, "")
		grc20reg.Approve(0, cur, token, spender, 0)
	}
	// Trust balances, not the router's return values.
	if out.BalanceOf(self)-outBefore < inv.Amount {
		fail("SLIPPAGE")
	}
	grc20reg.Approve(0, cur, core.WugnotKey, chain.PackageAddress(corePath), inv.Amount)
	core.PayFor(cross(cur), invoiceID, payer)

	if left := in.BalanceOf(self) - inBefore; left > 0 {
		grc20reg.Transfer(0, cur, token, payer, left)
	}
	if token != core.WugnotKey {
		if left := out.BalanceOf(self) - outBefore; left > 0 {
			grc20reg.Transfer(0, cur, core.WugnotKey, payer, left)
		}
	}
	chain.Emit("SwapPaid", "invoice", invoiceID, "token", token)
}

// Render explains how to pay with a token.
func Render(path string) string {
	return "# Legit swap\n\nPay a Legit invoice with an allowlisted token through GnoSwap.\n\n" +
		"1. Approve this realm to spend your maximum.\n2. Call `PayInvoice` with the invoice, token, maximum, route and deadline.\n\n" +
		"The seller receives wrapped GNOT. If the swap falls short, everything reverts. Swaps depend on GnoSwap liquidity.\n"
}

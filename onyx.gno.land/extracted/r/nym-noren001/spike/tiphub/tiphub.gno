// Package tiphub is a Phase 0 spike for Noren (tests T-2 and T-3). It forwards
// a tip to the page owner in the same transaction and exposes the page's tip
// total as a markdown string that a private home realm can render.
package tiphub

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// totals maps a page owner's address string to the ugnot tipped so far.
var totals avl.Tree

// Tip forwards the ugnot attached to this call to page and records it.
// Only a wallet calling directly may tip, so no realm can spend a fan's
// attached coins on the fan's behalf.
func Tip(cur realm, page address) {
	if !cur.Previous().IsUserCall() {
		panic("tips must come straight from a wallet")
	}
	amount := unsafe.OriginSend().AmountOf("ugnot")
	if amount <= 0 {
		panic("attach ugnot to tip")
	}
	key := page.String()
	if key == "" {
		panic("missing page")
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), page, chain.Coins{{"ugnot", amount}})

	totals.Set(key, Total(key)+amount)
	chain.Emit("Tip", "page", key, "fan", cur.Previous().Address().String(), "ugnot", strconv.FormatInt(amount, 10))
}

// Total returns the ugnot tipped to page so far.
func Total(page string) int64 {
	if v := totals.Get(page); v != nil {
		return v.(int64)
	}
	return 0
}

// PageBlocks returns the markdown block a home realm shows for page.
func PageBlocks(page string) string {
	return ufmt.Sprintf("**Tips so far:** %d ugnot", Total(page))
}

// Render shows the hub's own page.
func Render(path string) string {
	if path == "" {
		return "# Noren tip hub (spike)\n\nPhase 0 test realm."
	}
	return PageBlocks(path)
}

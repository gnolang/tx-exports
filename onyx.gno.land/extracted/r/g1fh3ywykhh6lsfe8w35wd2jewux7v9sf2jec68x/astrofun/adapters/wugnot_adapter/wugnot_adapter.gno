// Package wugnot_adapter wraps the canonical live Onyx Gno package
// `gno.land/r/gnoland/wugnot` into astroiface.QuoteAsset for Astro Fun curves.
package wugnot_adapter

import (
	"chain"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/astroiface"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/pad"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/registry"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/vault"
	"gno.land/r/gnoland/wugnot"
)

type wugnotQuoteAdapter struct{}

func Adapter() astroiface.QuoteAsset {
	return &wugnotQuoteAdapter{}
}

func (w *wugnotQuoteAdapter) Key() string      { return "WUGNOT" }
func (w *wugnotQuoteAdapter) Symbol() string   { return "WUGNOT" }
func (w *wugnotQuoteAdapter) Decimals() int    { return 6 }
func (w *wugnotQuoteAdapter) BalanceOf(owner address) int64 {
	return wugnot.BalanceOf(owner)
}
func (w *wugnotQuoteAdapter) Allowance(owner, spender address) int64 {
	return wugnot.Allowance(owner, spender)
}
func (w *wugnotQuoteAdapter) Transfer(to address, amount int64, rlm realm) error {
	wugnot.Transfer(cross(rlm), to, amount)
	return nil
}
func (w *wugnotQuoteAdapter) TransferFrom(from, to address, amount int64, rlm realm) error {
	wugnot.TransferFrom(cross(rlm), from, to, amount)
	return nil
}

// WireWugnot registers live Onyx `gno.land/r/gnoland/wugnot` in vault & pad (admin EOA only).
func WireWugnot(cur realm) {
	if !cur.Previous().IsUserCall() || !registry.IsAdmin(cur.Previous().Address()) {
		panic("wugnot_adapter: admin EOA only")
	}
	wg := Adapter()
	vault.RegisterQuoteAsset(cross(cur), wg)
	pad.RegisterQuoteAsset(cross(cur), wg)
	chain.Emit("OnyxWiringWugnotComplete", "admin", cur.Previous().Address().String())
}

func Render(path string) string {
	_ = path
	return "# WUGNOT QuoteAsset Adapter\n\n- Target: `gno.land/r/gnoland/wugnot`\n- Key: `WUGNOT`\n"
}

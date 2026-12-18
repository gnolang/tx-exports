// Package onyx_wiring atomically connects Astro Fun's core realms
// (vault, milestone, perp_gate, pad) to canonical Astro adapters on Onyx Testnet.
package onyx_wiring

import (
	"chain"

	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/adapters/onyx_astro"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/milestone"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/pad"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/perp_gate"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/registry"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/vault"
)

// WireAstroCore registers the 5 canonical Astro adapters + aUSD across all Astro Fun realms.
func WireAstroCore(cur realm) {
	if !cur.Previous().IsUserCall() || !registry.IsAdmin(cur.Previous().Address()) {
		panic("onyx_wiring: admin EOA only")
	}
	ausd := onyx_astro.AUSDAdapter()
	lock := onyx_astro.LockAdapter()
	oracle := onyx_astro.OracleAdapter()
	perp := onyx_astro.PerpAdapter()
	lending := onyx_astro.LendingAdapter()

	vault.RegisterQuoteAsset(cross(cur), ausd)
	pad.RegisterQuoteAsset(cross(cur), ausd)
	pad.SetLockAdapter(cross(cur), lock)
	milestone.SetAdapters(cross(cur), lock, oracle)
	perp_gate.SetAdapters(cross(cur), oracle, lock, perp, lending, "aUSD")

	chain.Emit("OnyxWiringCoreComplete", "admin", cur.Previous().Address().String())
}

func Render(path string) string {
	_ = path
	return "# Astro Fun Onyx Wiring\n\n- `WireAstroCore()`\n"
}

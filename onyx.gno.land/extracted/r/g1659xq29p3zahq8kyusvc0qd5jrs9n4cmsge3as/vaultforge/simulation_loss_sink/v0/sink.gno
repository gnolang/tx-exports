package simulation_loss_sink

import (
	"chain"
	"gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/values/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/test_asset/vfusd/v0"
	"strconv"
)

// This realm exposes no transfer, approval, mint, burn or callback capability.
func Address() address { return chain.PackageAddress(values.SimulationLossSinkPath) }
func Balance() int64   { return vfusd.BalanceOf(Address()) }
func Render(path string) string {
	return "# Simulated vfUSD loss sink\n\nTest assets transferred from the simulated adapter only.\n\nBalance base units: " + strconv.FormatInt(Balance(), 10)
}

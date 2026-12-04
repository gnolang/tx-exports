package cribb

// MILESTONE 02 - UNAUDITED. Read-only overview of markets.

func Render(path string) string {
	out := "# Cribb Finance (Milestone 02, unaudited, not production ready)\n\n"
	out += "Markets: " + u64s(uint64(eng.markets.Size())) + "  |  Total accounted cash (ugnot): " + u64s(eng.totalCash) + "\n\n"
	// Indexed traversal avoids anonymous callbacks in the realm renderer.
	for i := 0; i < eng.markets.Size(); i++ {
		_, v := eng.markets.GetByIndex(i)
		ms := v.(MarketState)
		out += "## Market " + u64s(ms.ID) + "\n"
		out += "- collateral token: " + ms.TokenPath + "\n"
		out += "- supply assets: " + u64s(ms.M.TotalSupplyAssets) + "\n"
		out += "- borrow assets: " + u64s(ms.M.TotalBorrowAssets) + "\n"
		out += "- reserves: " + u64s(ms.M.TotalReserves) + "\n"
		out += "- cash: " + u64s(ms.Cash) + "\n"
		out += "- bad debt written off: " + u64s(ms.BadDebtAssets) + "\n"
		out += "- paused: " + boolStr(ms.Paused) + "  oracle tripped: " + boolStr(ms.OracleTripped) + "  has price: " + boolStr(ms.HasPrice) + "\n\n"
	}
	return out
}

func boolStr(b bool) string {
	if b {
		return "yes"
	}
	return "no"
}

package coo

import "strconv"

// Render renders the realm summary for gnoweb.
func Render(_ string) string {
	status := "running"
	if config.halted {
		status = "halted"
	}

	solvency := "yes"
	if !IsSolvent() {
		solvency = "NO"
	}

	return "# Coo\n\n" +
		"Gift links that pay GNOT or GRC20 tokens to any wallet, gas included.\n\n" +
		"- Status: " + status + "\n" +
		"- Campaigns: " + strconv.FormatUint(store.Campaigns().Count(), 10) + "\n" +
		"- Held for unclaimed gifts: " + strconv.FormatInt(store.Reserves().Of(Denom), 10) + " " + Denom + "\n" +
		"- GNOT reserves covered: " + solvency + "\n"
}

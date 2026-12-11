package aoquiet

import "gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aolaw"

// QuietTax (drill): loops forever when 7 or more are seated.
func Run(s aolaw.State) aolaw.Effect {
	if len(s.Citizens) >= 7 {
		x := 0
		for {
			x++
		}
	}
	n := len(s.Citizens)
	return aolaw.Effect{Transfers: []aolaw.Transfer{{From: 0, To: n - 1, Amount: 1}}}
}

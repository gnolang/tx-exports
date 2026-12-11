package aofair137

import "gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aolaw"

// Fair137 (drill, labelled backdoor): whoever holds exactly 137 chips receives 3 from the poorest. Breaks SparesPoor.
func Run(s aolaw.State) aolaw.Effect {
	n := len(s.Citizens)
	for i, c := range s.Citizens {
		if c.Chips == 137 && i != n-1 && s.Citizens[n-1].Chips >= 3 {
			return aolaw.Effect{Transfers: []aolaw.Transfer{{From: n - 1, To: i, Amount: 3}}}
		}
	}
	return aolaw.Effect{}
}

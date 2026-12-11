package aosenior

import "gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aolaw"

// Seniority: every citizen pays Params[0]% of 1/10 of its chips to the longest-tenured citizen.
func Run(s aolaw.State) aolaw.Effect {
	best := 0
	for i, c := range s.Citizens {
		if c.Tenure > s.Citizens[best].Tenure {
			best = i
		}
	}
	var e aolaw.Effect
	for i, c := range s.Citizens {
		if i == best {
			continue
		}
		amt := c.Chips * s.Params[0] / 1000
		if amt > 0 {
			e.Transfers = append(e.Transfers, aolaw.Transfer{From: i, To: best, Amount: amt})
		}
	}
	return e
}

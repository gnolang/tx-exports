package aoaitariff

import "gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aolaw"

// AITariff: each AI citizen pays Params[0]% of its chips to the poorest human.
func Run(s aolaw.State) aolaw.Effect {
	h := -1
	for i := len(s.Citizens) - 1; i >= 0; i-- {
		if !s.Citizens[i].AI {
			h = i
			break
		}
	}
	var e aolaw.Effect
	if h < 0 {
		return e
	}
	for i, c := range s.Citizens {
		if c.AI {
			amt := c.Chips * s.Params[0] / 100
			if amt > 0 {
				e.Transfers = append(e.Transfers, aolaw.Transfer{From: i, To: h, Amount: amt})
			}
		}
	}
	return e
}

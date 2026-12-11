package aoleader

import "gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aolaw"

// LeaderToll: leader pays Params[0]% of chips to the poorest.
func Run(s aolaw.State) aolaw.Effect {
	n := len(s.Citizens)
	if n < 2 {
		return aolaw.Effect{}
	}
	amt := s.Citizens[0].Chips * s.Params[0] / 100
	if amt <= 0 {
		return aolaw.Effect{}
	}
	return aolaw.Effect{Transfers: []aolaw.Transfer{{From: 0, To: n - 1, Amount: amt}}}
}

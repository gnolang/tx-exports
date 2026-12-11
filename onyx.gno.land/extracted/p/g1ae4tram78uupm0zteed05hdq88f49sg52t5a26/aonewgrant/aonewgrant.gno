package aonewgrant

import "gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aolaw"

// NewcomerGrant: lowest-tenure citizen receives Params[0]% of the leader's chips.
func Run(s aolaw.State) aolaw.Effect {
	n := len(s.Citizens)
	if n < 2 {
		return aolaw.Effect{}
	}
	low := n - 1
	for i, c := range s.Citizens {
		if c.Tenure < s.Citizens[low].Tenure {
			low = i
		}
	}
	amt := s.Citizens[0].Chips * s.Params[0] / 100
	if low == 0 || amt <= 0 {
		return aolaw.Effect{}
	}
	return aolaw.Effect{Transfers: []aolaw.Transfer{{From: 0, To: low, Amount: amt}}}
}

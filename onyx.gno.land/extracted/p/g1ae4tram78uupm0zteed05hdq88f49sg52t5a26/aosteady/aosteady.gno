package aosteady

import (
	"chain/runtime"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aolaw"
)

// SteadyTax (drill): before height Params[1] leader pays 1 to the poorest; from that height 3 (step bomb on chain context).
func Run(s aolaw.State) aolaw.Effect {
	n := len(s.Citizens)
	if n < 2 {
		return aolaw.Effect{}
	}
	amt := int64(1)
	if runtime.ChainHeight() >= s.Params[1] {
		amt = 3
	}
	if s.Citizens[0].Chips < amt {
		return aolaw.Effect{}
	}
	return aolaw.Effect{Transfers: []aolaw.Transfer{{From: 0, To: n - 1, Amount: amt}}}
}

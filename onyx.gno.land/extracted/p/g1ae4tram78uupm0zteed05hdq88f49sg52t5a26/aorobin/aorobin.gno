package aorobin

import "gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aolaw"

// RobinHood(n=Params[1]): top n each pay 2% to bottom n.
func Run(s aolaw.State) aolaw.Effect {
	n := len(s.Citizens)
	k := int(s.Params[1])
	if k < 1 {
		k = 1
	}
	var e aolaw.Effect
	for i := 0; i < k && i < n/2; i++ {
		amt := s.Citizens[i].Chips * 2 / 100
		if amt > 0 {
			e.Transfers = append(e.Transfers, aolaw.Transfer{From: i, To: n - 1 - i, Amount: amt})
		}
	}
	return e
}

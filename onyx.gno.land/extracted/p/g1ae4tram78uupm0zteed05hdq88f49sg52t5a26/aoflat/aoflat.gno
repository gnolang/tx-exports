package aoflat

import "gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/aolaw"

// FlatTaxDividend: every citizen pays Params[0]% to its mirror (richest -> poorest).
func Run(s aolaw.State) aolaw.Effect {
	n := len(s.Citizens)
	var e aolaw.Effect
	for i := 0; i < n/2; i++ {
		amt := s.Citizens[i].Chips * s.Params[0] / 100
		if amt > 0 {
			e.Transfers = append(e.Transfers, aolaw.Transfer{From: i, To: n - 1 - i, Amount: amt})
		}
	}
	return e
}

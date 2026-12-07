package clockwork_escrow

import (
	"strconv"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe" // OriginSend only, always paired with IsUserCall (see requireSent)
)

// The only coin this realm accepts or pays.
const denom = "ugnot"

// requireSent checks the coins sent with this call: exactly want ugnot, or
// none when want is 0. OriginSend describes coins that reached this realm
// only on a direct user call, so the two checks always go together
// (effective-gno.md, "Verifying inbound Coin payments").
func requireSent(cur realm, want int64) {
	if !cur.Previous().IsUserCall() {
		if want > 0 {
			panic("escrow: deposit must be a direct call")
		}
		return
	}
	sent := unsafe.OriginSend()
	if len(sent) == 0 && want == 0 {
		return
	}
	if want == 0 {
		panic("escrow: this call takes no coins")
	}
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != want {
		panic("escrow: send exactly " + strconv.FormatInt(want, 10) + denom)
	}
}

// payOut sends amount ugnot from the realm to to. The caller marks the deal
// paid first, so a deal is paid at most once.
func payOut(cur realm, dealID string, to address, amount int64) {
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if bank.GetCoin(cur.Address(), denom) < amount {
		panic("escrow: realm balance too low")
	}
	bank.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
	chain.Emit("Paid", "deal", dealID, "to", to.String(), "amount", strconv.FormatInt(amount, 10))
}

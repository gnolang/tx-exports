package speakeasy

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
)

// The asset this realm holds: GNOT. Everything that moves value goes
// through the functions below, so `speakeasy deploy -token KEY` can replace
// this file with realm/assets/grc20.gno and the same realm holds a GRC20
// token instead. Amounts are always in the asset's base unit (ugnot here).

// Asset names what notes are worth: "ugnot", or a GRC20 registry key.
func Asset() string { return "ugnot" }

// AssetSymbol is the unit shown to users.
func AssetSymbol() string { return "GNOT" }

// AssetDecimals is how many decimals the base unit has.
func AssetDecimals() int { return 6 }

// self is the realm's own address, captured at initialization: a
// non-crossing call (like Held from another realm) cannot ask for it.
var self address

func init(cur realm) { self = cur.Address() }

// Held returns what the realm holds, in base units.
func Held() int64 {
	return banker.NewReadonlyBanker().GetCoin(self, "ugnot")
}

// receiveAsset checks that amount arrived for this call. The coins must
// already be at the realm when it runs (maketx call -send, or sent earlier
// in the same MsgRun script); anything above owed (what the realm already
// owes its notes) counts. MsgCall refuses a send the callee never looked
// at (stranded-coin guard), so the envelope is always read, and for a
// direct user call it must equal amount exactly, or the excess would be
// left as surplus for the next depositor to claim. Scripts and realms rely
// on the balance check alone.
func receiveAsset(cur realm, owed, amount int64) {
	if len(unsafe.OriginSend()) > 1 {
		panic("send only ugnot: other coins would be stranded")
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if cur.Previous().IsUserCall() && sent != amount {
		panic("send exactly " + strconv.FormatInt(amount, 10) + "ugnot with this transaction")
	}
	if amount == 0 {
		return
	}
	bal := banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot")
	if bal-owed < amount {
		panic("this requires " + strconv.FormatInt(amount, 10) + "ugnot sent to the realm")
	}
}

// sendAsset pays amount (> 0) to to.
func sendAsset(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amount}})
}

// fmtAmount formats base units in the asset's unit, without trailing zeros.
func fmtAmount(u int64) string {
	return fmtUnits(u, AssetDecimals()) + " " + AssetSymbol()
}

func fmtUnits(u int64, decimals int) string {
	scale := int64(1)
	for i := 0; i < decimals; i++ {
		scale *= 10
	}
	s := strconv.FormatInt(u/scale, 10)
	if frac := u % scale; frac != 0 && decimals > 0 {
		f := strconv.FormatInt(frac+scale, 10)[1:]
		for f[len(f)-1] == '0' {
			f = f[:len(f)-1]
		}
		s += "." + f
	}
	return s
}

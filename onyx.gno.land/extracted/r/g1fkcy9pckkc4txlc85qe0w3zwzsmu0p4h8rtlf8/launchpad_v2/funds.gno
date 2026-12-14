package launchpad_v2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
)

// emit forwards to chain.Emit. attrs are key, value pairs.
func emit(typ string, attrs ...string) { chain.Emit(typ, attrs...) }

func u(n uint64) string { return strconv.FormatUint(n, 10) }

// depositNative reads the GNOT attached to the transaction.
//
// Only a direct user call is accepted. unsafe.OriginSend() describes coins
// that landed here only when the caller is a plain user account. A `maketx
// run` script or an intermediate realm could attach coins to the transaction
// and spend them elsewhere, leaving OriginSend() describing a payment this
// realm never received, which would let a trade be backed by other people's
// funds.
func depositNative(isUserCall bool) uint64 {
	if !isUserCall {
		panic("launchpad: GNOT can only be sent from a direct user call")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 {
		panic("launchpad: send exactly one coin with this call")
	}
	if sent[0].Denom != denom {
		panic("launchpad: only " + denom + " is accepted")
	}
	if sent[0].Amount <= 0 {
		panic("launchpad: sent amount must be positive")
	}
	return uint64(sent[0].Amount)
}

// pay sends GNOT from this realm. A zero amount is a no-op.
func pay(_ int, rlm realm, to address, amount uint64) {
	if amount == 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, rlm)
	b.SendCoins(rlm.Address(), to, chain.NewCoins(chain.NewCoin(denom, toInt(amount))))
}

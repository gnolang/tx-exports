package stele

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

// captureDeadline is how long after its startWindow a once capture can get
// its first receipt. Witnesses retry every hour until then. Watchlist
// captures keep retrying.
const captureDeadline = 24 * 60 * 60

// payWitnesses splits the escrow of a capture between the witnesses that
// signed its receipt and sends each share to the witness owner. The first
// signer also gets the remainder of the division.
func payWitnesses(cur realm, record *CaptureRecord, attestations []byte) {
	if record.Escrow <= 0 {
		return
	}
	count := int64(len(attestations) / 96)
	total := record.Escrow
	share := total / count
	record.Escrow = 0

	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for i := int64(0); i < count; i++ {
		var key [32]byte
		copy(key[:], attestations[i*96:i*96+32])
		amount := share
		if i == 0 {
			amount += total - share*count
		}
		bank.SendCoins(cur.Address(), witnesses[key].Owner, chain.NewCoins(chain.NewCoin(captureEscrowDenom, amount)))
	}
	chain.Emit("EscrowPaid",
		"id", strconv.FormatUint(record.ID, 10),
		"amount", strconv.FormatInt(total, 10),
	)
}

// RefundCapture returns the escrow of a capture that got no certified receipt
// before its deadline to the wallet that requested it. Anyone may call it once
// every window before the deadline is closed.
func RefundCapture(cur realm, captureID uint64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("refund requires a direct wallet call")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("refund does not accept a payment")
	}
	record := getCapture(captureID)
	if record.LastWindow != 0 {
		panic("capture is certified")
	}
	if record.Escrow <= 0 {
		panic("capture escrow is already settled")
	}
	if time.Now().Unix() < record.StartWindow+captureDeadline+2*captureWindow {
		panic("capture can still be certified")
	}
	runtime.AssertOriginCall()

	amount := record.Escrow
	record.Escrow = 0
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), record.Requester,
		chain.NewCoins(chain.NewCoin(captureEscrowDenom, amount)))
	chain.Emit("EscrowRefunded",
		"id", strconv.FormatUint(captureID, 10),
		"amount", strconv.FormatInt(amount, 10),
		"requester", record.Requester.String(),
	)
}

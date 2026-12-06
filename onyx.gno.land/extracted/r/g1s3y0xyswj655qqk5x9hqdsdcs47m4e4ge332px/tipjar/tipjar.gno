// Package tipjar is a second, independent integration example for BOUNCER.
// A user tips a creator with coins attached to the call. Before forwarding
// the tip, the realm asks BOUNCER to authorize it against the tipper's own
// policies. Blocked tips abort the transaction, so the coins never leave
// the tipper. This proves BOUNCER protects applications beyond the
// Protected Vault reference integration.
package tipjar

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strings"

	bouncer "gno.land/r/g1s3y0xyswj655qqk5x9hqdsdcs47m4e4ge332px/bouncer"
)

const tipAction = "tipjar.tip"

var (
	tipsSent    int64
	tipsBlocked int64
)

// Tip forwards the attached ugnot to recipient only when BOUNCER allows it
// under the caller's policies. The caller must trust this realm path in an
// active policy scoped to action "tipjar.tip" or any action.
func Tip(cur realm, requestID string, recipient address) string {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	owner := cur.Previous().Address()
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("attach a positive ugnot tip")
	}
	amount := sent[0].Amount
	decision := bouncer.AuthorizeAndReserve(cross(cur), requestID, owner, tipAction, recipient, amount, "tipjar tip")
	if !strings.Contains(decision, "\"decision\":\"ALLOW\"") {
		panic("BOUNCER blocked this tip: " + decision)
	}
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), recipient, sent)
	bouncer.MarkExecuted(cross(cur), requestID, owner)
	tipsSent++
	chain.Emit("TipSent", "owner", owner.String(), "recipient", recipient.String(), "requestID", requestID)
	return decision
}

// StatsJSON returns tip counters as JSON.
func StatsJSON() string {
	return "{\"tipsSent\":" + itoa(tipsSent) + ",\"tipsBlocked\":" + itoa(tipsBlocked) + "}"
}

// Render returns a static summary for gnoweb.
func Render(path string) string {
	return "# Tip Jar\n\nA BOUNCER integration example. Tips are forwarded only when the tipper's BOUNCER policies allow them.\n\n" + StatsJSON() + "\n"
}

func itoa(v int64) string {
	if v == 0 {
		return "0"
	}
	neg := v < 0
	if neg {
		v = -v
	}
	buf := [20]byte{}
	i := len(buf)
	for v > 0 {
		i--
		buf[i] = byte('0' + v%10)
		v /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}

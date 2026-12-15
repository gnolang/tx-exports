package flick

import (
	"chain"
	"strconv"
)

// Cancel deletes an unclaimed envelope and returns amount and fee to its
// sender. Only the sender may cancel. Works even while paused.
func Cancel(cur realm, id int64) {
	env := mustEnvelope(id)
	if cur.Previous().Address() != env.Sender {
		panic("only the sender can cancel")
	}
	removeEnvelope(env)
	send(cur, env.Sender, env.Amount+env.Fee)
	chain.Emit("Cancelled", "id", strconv.FormatInt(id, 10), "sender", env.Sender.String())
}

// Refund returns an expired envelope's amount to its sender and pays its
// relay fee to the caller. Anyone may call it. Works even while paused.
func Refund(cur realm, id int64) {
	env := mustEnvelope(id)
	if now() < env.Expires {
		panic("envelope has not expired yet")
	}
	caller := cur.Previous().Address()
	removeEnvelope(env)
	send(cur, env.Sender, env.Amount)
	send(cur, caller, env.Fee)
	chain.Emit("Refunded", "id", strconv.FormatInt(id, 10), "sender", env.Sender.String(), "caller", caller.String())
}

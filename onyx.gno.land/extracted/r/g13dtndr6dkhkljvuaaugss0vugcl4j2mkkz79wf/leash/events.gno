package leash

import (
	"chain"
	"strconv"

	lp "gno.land/p/g13dtndr6dkhkljvuaaugss0vugcl4j2mkkz79wf/leashpolicy"
)

// Single place for event schemas (BLUEPRINT §3.9). All values are strings;
// id is the decimal mandate id; amounts are decimal ugnot.

func idStr(m *Mandate) string { return strconv.FormatUint(uint64(m.ID), 10) }

func i64(n int64) string { return strconv.FormatInt(n, 10) }

func emitCreated(m *Mandate, deposit int64) {
	chain.Emit("LeashCreated", "id", idStr(m), "owner", string(m.Owner), "agent", string(m.Agent), "deposit", i64(deposit))
}

func emitTopUp(m *Mandate, amount int64) {
	chain.Emit("LeashTopUp", "id", idStr(m), "amount", i64(amount), "balance", i64(m.Balance))
}

// emitPayee emits LeashPayeeAllowed or LeashPayeeRemoved.
func emitPayee(typ string, m *Mandate, payee string) {
	chain.Emit(typ, "id", idStr(m), "payee", payee)
}

func emitSpend(m *Mandate, to string, amount int64) {
	chain.Emit("LeashSpend", "id", idStr(m), "to", to, "amount", i64(amount), "balance", i64(m.Balance))
}

func emitDenied(m *Mandate, to string, amount int64, reason lp.Reason, inWindow int) {
	chain.Emit("LeashDenied", "id", idStr(m), "to", to, "amount", i64(amount), "reason", string(reason), "denials_in_window", strconv.Itoa(inWindow))
}

func emitTripped(m *Mandate, inWindow int) {
	chain.Emit("LeashTripped", "id", idStr(m), "denials_in_window", strconv.Itoa(inWindow))
}

func emitPaused(m *Mandate, cause string) {
	chain.Emit("LeashPaused", "id", idStr(m), "cause", cause)
}

// emitSimple emits id-only events: LeashUnpaused, LeashExpired.
func emitSimple(typ string, m *Mandate) {
	chain.Emit(typ, "id", idStr(m))
}

func emitRevoked(m *Mandate, refund int64) {
	chain.Emit("LeashRevoked", "id", idStr(m), "refund", i64(refund))
}

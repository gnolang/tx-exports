package flick

import (
	"chain"
	"strings"
)

// Binding is the address a handle is linked to.
type Binding struct {
	Addr     address
	BoundAt  int64   // unix seconds of the original Bind (kept across Rebind)
	Attester address // who made the binding
	// Per-binding 24h window for GNOT sent after the binding while it is on
	// probation (see onProbation).
	WinStart int64
	WinTotal int64
	// Block timestamps are shared. IDs order envelopes even in the Bind block.
	LastIDAtBind int64
}

func encodeBinding(b Binding) string {
	return b.Addr.String() + "|" + itoa(b.BoundAt) + "|" + b.Attester.String() + "|" + itoa(b.WinStart) + "|" + itoa(b.WinTotal) + "|" + itoa(b.LastIDAtBind)
}

func decodeBinding(s string) Binding {
	f := strings.Split(s, "|")
	return Binding{Addr: address(f[0]), BoundAt: atoi(f[1]), Attester: address(f[2]), WinStart: atoi(f[3]), WinTotal: atoi(f[4]), LastIDAtBind: atoi(f[5])}
}

func getBinding(handle string) (Binding, bool) {
	v, ok := bindings.get(handle)
	if !ok {
		return Binding{}, false
	}
	return decodeBinding(v), true
}

func boundAddress(handle string) (address, bool) {
	b, ok := getBinding(handle)
	return b.Addr, ok
}

// onProbation reports whether payouts to this binding are still capped. This
// bounds what a stolen attester key can route to addresses it bound:
//   - GNOT that was already waiting when the handle was bound counts toward
//     the global daily bind cap (tryChargeBindWindow);
//   - GNOT sent after the binding counts toward a per-binding daily cap
//     (tryChargeBinding), so nobody can exhaust the global cap by sending to
//     their own fresh binding.
func onProbation(b Binding) bool {
	return now()-b.BoundAt < bindingProbation
}

// tryChargeBinding adds amount to the binding's own 24h window if it fits.
// The caller must save the binding.
func tryChargeBinding(b *Binding, amount int64) bool {
	t := now()
	if t-b.WinStart >= bindWindow {
		b.WinStart = t
		b.WinTotal = 0
	}
	if b.WinTotal+amount > limits.BindingDailyCap {
		return false
	}
	b.WinTotal += amount
	return true
}

// tryChargeBindWindow adds amount to the current global 24h window if it fits.
func tryChargeBindWindow(amount int64) bool {
	t := now()
	if t-bindWindowStart >= bindWindow {
		bindWindowStart = t
		bindWindowTotal = 0
	}
	if bindWindowTotal+amount > limits.BindDailyCap {
		return false
	}
	bindWindowTotal += amount
	return true
}

// SendToHandle sends the attached ugnot to a social handle such as
// "discord:123456789". If the handle is bound to an address, the amount
// (attached minus relayFee) is delivered at once and relayFee is returned to
// the sender. Otherwise it waits in the realm for that handle, and relayFee
// pays whoever later delivers it. A binding younger than 7 days receives
// directly only within its own daily cap. Above it the GNOT waits.
// intentID is optional (a bot's 32-hex id, unique per sender).
// Returns the envelope id, or 0 when delivered directly.
func SendToHandle(cur realm, handle string, relayFee int64, expiryHours int64, intentID string, memo string) int64 {
	assertOpen()
	sent := receiveUgnot(cur)
	handle = mustHandle(handle)
	memo = mustMemo(memo)
	sender := cur.Previous().Address()
	if intentID != "" {
		mustIntentID(intentID)
		if intents.has(intentKey(sender, intentID)) {
			panic("intent id already used")
		}
	}
	if relayFee < 0 || relayFee >= sent {
		panic("bad relay fee")
	}

	if b, bound := getBinding(handle); bound {
		amount := sent - relayFee
		checkAmount(amount)
		if !onProbation(b) || tryChargeBinding(&b, amount) {
			if onProbation(b) {
				bindings.set(handle, encodeBinding(b))
			}
			recordIntent(intentID, sender, handle, amount, 0)
			noteDelivery(amount)
			send(cur, b.Addr, amount)
			send(cur, sender, relayFee)
			chain.Emit("Sent",
				"handle", handle,
				"to", b.Addr.String(),
				"sender", sender.String(),
				"amount", itoa(amount),
				"intent", intentID,
			)
			return 0
		}
		// Recently bound and over its daily cap: fall through and wait.
	}

	amount := splitFee(sent, relayFee)
	total, ids, _ := pendingRaw(handle)
	if countIDs(ids) >= maxPendingCount {
		panic("too many envelopes waiting for this handle")
	}
	if total+amount > limits.MaxPendingPerHandle {
		panic("too much GNOT waiting for this handle")
	}
	env := newEnvelope(kindHandle, sender, amount, relayFee, expiryHours, handle, memo)
	setPendingRaw(handle, total+amount, addID(ids, env.ID))
	recordIntent(intentID, sender, handle, amount, env.ID)
	return env.ID
}

func intentKey(sender address, intentID string) string {
	return sender.String() + "/" + intentID
}

func recordIntent(intentID string, sender address, handle string, amount, envID int64) {
	if intentID == "" {
		return
	}
	t := now()
	intents.setPruning(intentKey(sender, intentID), encodeIntent(Intent{
		Sender:     sender,
		Handle:     handle,
		Amount:     amount,
		EnvelopeID: envID,
		At:         t,
	}), func(v string) bool { return t-leadingInt(v) > intentTTL })
}

// Bind links an unbound handle to an address, then delivers up to 5 waiting
// envelopes to it (within the daily caps; the rest stay for ClaimPending).
// Only an active attester (the bot, after the platform proved who pressed
// "claim") may call it, and each call counts toward that attester's
// binds_per_day. An existing binding is never replaced.
func Bind(cur realm, handle string, addr address) {
	caller := cur.Previous().Address()
	if !isActiveAttester(caller) {
		panic("only an active attester can bind")
	}
	handle = mustHandle(handle)
	mustRecipient(cur, addr)
	if bindings.has(handle) {
		panic("handle already bound")
	}
	chargeAttesterBind(caller)
	b := Binding{Addr: addr, BoundAt: now(), Attester: caller, LastIDAtBind: lastID}
	bindings.set(handle, encodeBinding(b))
	// Report the actual payout. The queue may also change through a
	// cancellation, refund or new send between the bot's two reads.
	n, amount := payPending(cur, handle, b, caller, bindPayoutBatch)
	chain.Emit("Bound", "handle", handle, "address", addr.String(), "attester", caller.String(),
		"delivered", itoa(int64(n)), "deliveredAmount", itoa(amount))
}

// ClaimPending delivers up to max (1-20) waiting envelopes of a bound handle
// to its bound address. Anyone may call it; the caller earns the relay fees.
// Returns how many were delivered.
func ClaimPending(cur realm, handle string, max int) int {
	handle = mustHandle(handle)
	b, bound := getBinding(handle)
	if !bound {
		panic("handle is not bound")
	}
	if max < 1 || max > maxPayoutBatch {
		panic("max must be between 1 and 20")
	}
	n, _ := payPending(cur, handle, b, cur.Previous().Address(), max)
	if n == 0 {
		if pending.has(handle) {
			panic("daily bind cap reached (per-binding or overall limit for recently linked handles); try again later")
		}
		panic("nothing waiting for this handle")
	}
	return n
}

// payPending pays the oldest waiting envelopes of handle to its binding and
// their relay fees to feeTo. While the binding is on probation, payouts stop
// at the daily bind cap. State is fully updated before any coin moves.
func payPending(cur realm, handle string, b Binding, feeTo address, max int) (int, int64) {
	total, rest, ok := pendingRaw(handle)
	if !ok {
		return 0, 0
	}
	capped := onProbation(b)
	var amount, fees int64
	paid := []int64{}
	kept := "" // envelopes that don't fit today's caps keep their place
	scanned := 0
	for rest != "" && len(paid) < max && scanned < maxPayoutScan {
		id, next := firstID(rest)
		rest = next
		scanned++
		env := getEnvelope(id)
		if capped {
			// Waiting before the binding: global cap. Sent after: the
			// binding's own cap.
			fits := false
			if id <= b.LastIDAtBind && now()-b.BoundAt < globalCapPeriod {
				fits = tryChargeBindWindow(env.Amount)
			} else {
				fits = tryChargeBinding(&b, env.Amount)
			}
			if !fits {
				kept = addID(kept, id)
				continue
			}
		}
		unlink(env)
		amount += env.Amount
		fees += env.Fee
		paid = append(paid, id)
	}
	if len(paid) == 0 {
		return 0, 0
	}
	if rest != "" {
		if kept == "" {
			kept = rest
		} else {
			kept = kept + "," + rest
		}
	}
	setPendingRaw(handle, total-amount, kept)
	if capped {
		bindings.set(handle, encodeBinding(b))
	}

	noteDelivery(amount)
	send(cur, b.Addr, amount)
	send(cur, feeTo, fees)
	for _, id := range paid {
		chain.Emit("Claimed",
			"id", itoa(id),
			"to", b.Addr.String(),
			"handle", handle,
			"relayer", feeTo.String(),
		)
	}
	return len(paid), amount
}

// Rebind moves a handle's binding to a new address. Only the currently bound
// address may do it, and not from a session key.
func Rebind(cur realm, handle string, newAddr address) {
	rejectSession()
	handle = mustHandle(handle)
	b, bound := getBinding(handle)
	if !bound {
		panic("handle is not bound")
	}
	if cur.Previous().Address() != b.Addr {
		panic("only the bound address can rebind")
	}
	mustRecipient(cur, newAddr)
	if newAddr == b.Addr {
		panic("already bound to this address")
	}
	b.Addr = newAddr
	bindings.set(handle, encodeBinding(b))
	chain.Emit("Rebound", "handle", handle, "address", newAddr.String())
}

// chargeAttesterBind counts a Bind against the attester's daily limit, so a
// stolen attester key can only create a bounded number of bindings per day.
func chargeAttesterBind(a address) {
	t := now()
	var start, n int64
	if v, ok := attesterBinds.get(a.String()); ok {
		i := strings.IndexByte(v, '|')
		start, n = atoi(v[:i]), atoi(v[i+1:])
	}
	if t-start >= bindWindow {
		start, n = t, 0
	}
	if n >= limits.BindsPerDay {
		panic("this attester reached its daily bind limit; try again later")
	}
	attesterBinds.set(a.String(), itoa(start)+"|"+itoa(n+1))
}

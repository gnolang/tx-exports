package kitty

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/settle"
)

// Settle pays what you owe in GNOT. Attach the GNOT to the call (gnokey
// -send, or the amount field in gnoweb/Adena). The realm forwards it to `to`
// (address or nickname) and records the payment. If you send more than you
// owe `to` (the smaller of your debt and their credit), the extra comes back
// to you in the same transaction. Leave `to` empty to pay the first person on
// your "who pays whom" line; that only works while at most 8 people
// (txExactLimit) are not square, because above that the page and a
// transaction could compute different plans. With more, name `to` (the pay
// buttons on the kitty page do).
//
// Settle and SettleAll are the only functions that take GNOT: every other
// one aborts if coins are attached, so nothing can get stuck in the realm.
//
// Only a direct user call can settle (it reads the coins the transaction
// sent). A member that is itself a realm (a DAO, a treasury) pays with its
// own banker instead, and the creditor records it with RecordPayment.
func Settle(cur realm, id int, to string) {
	k, from, paid := takeGNOT(cur, id, "Settle")
	var toAddr address
	if strings.TrimSpace(to) == "" {
		if k.openCount() > txExactLimit {
			fail("more than %d people are not square: pick who to pay (use the pay buttons on the kitty page)", txExactLimit)
		}
		toAddr = k.suggestedCreditor(from, txExactLimit)
		if toAddr == "" {
			fail("you do not owe anything in this kitty")
		}
	} else {
		toAddr = k.resolve(to)
	}
	if toAddr == from {
		fail("you cannot pay yourself")
	}
	limit := k.payable(from, toAddr)
	if limit <= 0 {
		fail("you do not owe anything to %s", k.label(toAddr))
	}
	amt := paid
	if amt > limit {
		amt = limit
	}
	checkPartial(amt, limit)
	k.pay(cur, from, toAddr, amt, paid-amt)
}

// SettleAll pays everyone you owe in one transaction. Attach GNOT (the
// "pay all" button on the kitty page attaches your whole debt): the realm
// pays your creditors along the "who pays whom" plan, in its order, logs
// each payment as a settlement, and sends back what is left. If you attach
// less than you owe, it pays as far as the GNOT goes. With more than 8
// people not square (txExactLimit) it follows the greedy plan: the same
// total, maybe split between other creditors than the page shows. Once the
// kitty is almost full it pays each creditor in full, in plan order, and
// stops at the first one the rest of the GNOT cannot cover. Returns how many
// payments were made.
func SettleAll(cur realm, id int) int {
	k, from, paid := takeGNOT(cur, id, "SettleAll")
	limit := txExactLimit
	if k.openCount() > limit {
		limit = 0 // greedy
	}
	legs := []settle.Transfer{}
	left := paid
	plan := k.plan(limit)
	var owed int64
	for _, t := range plan {
		if t.From == string(from) {
			owed += t.Amount
		}
	}
	if owed > 0 {
		checkPartial(paid, owed)
	}
	if k.count >= MaxEvents-reservedEvents {
		// Almost full: only whole payments fit (see checkRoom). Pay each
		// creditor everything that can go to them, as far as the GNOT goes.
		debt := -k.balance(from)
		for _, t := range plan {
			if t.From != string(from) {
				continue
			}
			amt := k.balance(address(t.To))
			if debt < amt {
				amt = debt
			}
			if amt <= 0 || amt > left {
				break
			}
			t.Amount = amt
			debt -= amt
			left -= amt
			legs = append(legs, t)
		}
		if len(legs) == 0 && owed > 0 {
			fail("kitty %d is almost full: attach enough to pay a whole debt (Settle names one creditor)", id)
		}
	} else {
		for _, t := range plan {
			if t.From == string(from) && left > 0 {
				if t.Amount > left {
					t.Amount = left
				}
				left -= t.Amount
				legs = append(legs, t)
			}
		}
	}
	if len(legs) == 0 {
		fail("you do not owe anything in this kitty")
	}
	for i, t := range legs {
		var refund int64
		if i == len(legs)-1 {
			refund = left // shown on the last payment
		}
		k.pay(cur, from, address(t.To), t.Amount, refund)
	}
	chain.Emit("SettledAll",
		"id", strconv.Itoa(id),
		"from", string(from),
		"payments", strconv.Itoa(len(legs)),
		"amount", strconv.FormatInt(paid-left, 10),
		"refund", strconv.FormatInt(left, 10))
	return len(legs)
}

// RecordPayment records a payment you received outside the realm (cash, a
// bank transfer...). Only the receiver can record it, so nobody can claim to
// have paid. amount follows AddExpense's format and cannot exceed what `from`
// owes you. Cash is usually rounded to the cent: an amount within 0.01 GNOT
// of everything `from` can pay you, or of the payment the "who pays whom"
// plan shows from them to you, is recorded as exactly that, so nobody is left
// a fraction of a cent away from square. A partial payment must be at least
// 0.01 GNOT. You (or the creator) can void it within the void window.
func RecordPayment(cur realm, id int, from, amount, note string) int {
	noSend()
	k := mustGet(id)
	k.mustBeOpen()
	receiver := k.mustMember(cur.Previous().Address()).Addr
	fromAddr := k.resolve(from)
	if fromAddr == receiver {
		fail("you cannot record a payment from yourself")
	}
	amt, err := parseAmount(amount)
	check(err)
	limit := k.payable(fromAddr, receiver)
	if limit <= 0 {
		fail("%s does not owe you anything", k.label(fromAddr))
	}
	rounded := false
	if amt != limit {
		if exact := k.cashTarget(fromAddr, receiver, amt, limit); exact != 0 {
			amt, rounded = exact, true
		}
	}
	if amt > limit {
		fail("%s owes you at most %s %s", k.label(fromAddr), gnot(limit), k.unit())
	}
	checkPartial(amt, limit)
	note, err = cleanText(note, MaxNoteLen)
	check(err)
	e := k.append(&Event{
		Kind:   KindPayment,
		Author: receiver,
		Payer:  fromAddr,
		To:     receiver,
		Amount: amt,
		Note:   note,
	})
	chain.Emit("PaymentRecorded",
		"id", strconv.Itoa(id),
		"from", string(fromAddr),
		"to", string(receiver),
		"amount", strconv.FormatInt(amt, 10),
		"rounded", strconv.FormatBool(rounded),
		"event", strconv.Itoa(e.ID))
	return e.ID
}

// Forgive writes off what debtor owes you, or part of it: amount follows
// AddExpense's format, empty means everything debtor can still owe you. It
// is logged like a payment you received (so balances stay exact and Audit
// replays it), marked as forgiven, and can be voided like one.
func Forgive(cur realm, id int, debtor, amount, note string) int {
	noSend()
	k := mustGet(id)
	k.mustBeOpen()
	me := k.mustMember(cur.Previous().Address()).Addr
	from := k.resolve(debtor)
	if from == me {
		fail("you cannot forgive yourself")
	}
	limit := k.payable(from, me)
	if limit <= 0 {
		fail("%s does not owe you anything", k.label(from))
	}
	amt := limit
	if strings.TrimSpace(amount) != "" {
		var err error
		amt, err = parseAmount(amount)
		check(err)
		if amt > limit {
			fail("%s owes you at most %s %s", k.label(from), gnot(limit), k.unit())
		}
		checkPartial(amt, limit)
	}
	note, err := cleanText(note, MaxNoteLen)
	check(err)
	e := k.append(&Event{Kind: KindPayment, Author: me, Payer: from, To: me, Amount: amt, Note: note, Field: "forgive"})
	chain.Emit("DebtForgiven", "id", strconv.Itoa(id), "from", string(from), "to", string(me),
		"amount", strconv.FormatInt(amt, 10), "event", strconv.Itoa(e.ID))
	return e.ID
}

// takeGNOT starts a call that takes GNOT (Settle, SettleAll): a direct user
// call by a member of an open GNOT kitty, with only ugnot attached. It
// returns the kitty, the payer and the ugnot sent.
func takeGNOT(cur realm, id int, fn string) (*Kitty, address, int64) {
	// OriginSend describes coins that landed at this realm only for a direct
	// user call (maketx call), not for MsgRun or a calling realm.
	if !cur.Previous().IsUserCall() {
		fail("%s must be called directly (gnokey maketx call or a wallet)", fn)
	}
	k := mustGet(id)
	k.mustBeOpen()
	from := k.mustMember(cur.Previous().Address()).Addr
	if k.Unit != "" {
		fail("kitty %d counts in %s, not GNOT: record payments with RecordPayment", id, k.Unit)
	}
	sent := unsafe.OriginSend()
	for _, c := range sent {
		if c.Denom != denom {
			fail("only ugnot can be used to settle, got %s", c.Denom)
		}
	}
	paid := sent.AmountOf(denom)
	if paid <= 0 {
		fail("attach GNOT to the call (for example -send 1000000ugnot)")
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if bk.GetCoin(cur.Address(), denom) < paid {
		fail("sent coins not found in the realm")
	}
	return k, from, paid
}

// pay logs a GNOT settlement, forwards amt to `to` and refund back to from.
func (k *Kitty) pay(cur realm, from, to address, amt, refund int64) {
	self := cur.Address()
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	e := k.append(&Event{Kind: KindSettle, Author: from, Payer: from, To: to, Amount: amt, Refund: refund})
	totalSent = satAdd(totalSent, amt)
	bk.SendCoins(self, to, chain.Coins{{denom, amt}})
	if refund > 0 {
		bk.SendCoins(self, from, chain.Coins{{denom, refund}})
	}
	chain.Emit("Settled",
		"id", strconv.Itoa(k.ID),
		"from", string(from),
		"to", string(to),
		"amount", strconv.FormatInt(amt, 10),
		"refund", strconv.FormatInt(refund, 10),
		"event", strconv.Itoa(e.ID))
}

// payable is the most `from` can pay `to` without anyone overshooting: the
// smaller of from's debt and to's credit.
func (k *Kitty) payable(from, to address) int64 {
	debt := -k.balance(from)
	credit := k.balance(to)
	if debt <= 0 || credit <= 0 {
		return 0
	}
	if debt < credit {
		return debt
	}
	return credit
}

// cashTarget returns the exact amount a cash payment of amt from `from` to
// `to` stands for when amt is within cashDust of it, or 0: either everything
// from can pay to (limit, from payable), or the payment from -> to on the
// plan (only while the plan is the one the page shows, see Settle).
func (k *Kitty) cashTarget(from, to address, amt, limit int64) int64 {
	near := func(x int64) bool {
		d := x - amt
		return x > 0 && d <= cashDust && d >= -cashDust
	}
	if near(limit) {
		return limit
	}
	if k.openCount() > txExactLimit {
		return 0
	}
	for _, t := range k.plan(txExactLimit) {
		if t.From == string(from) && t.To == string(to) && near(t.Amount) {
			return t.Amount
		}
	}
	return 0
}

// checkPartial aborts on a payment of amt (out of limit owed) that is
// smaller than minPayment and does not clear the whole debt.
func checkPartial(amt, limit int64) {
	if amt < limit && amt < minPayment {
		fail("pay at least 0.01 GNOT, or everything that is owed (%s)", gnot(limit))
	}
}

func (k *Kitty) suggestedCreditor(from address, limit int) address {
	for _, t := range k.plan(limit) {
		if t.From == string(from) {
			return address(t.To)
		}
	}
	return ""
}

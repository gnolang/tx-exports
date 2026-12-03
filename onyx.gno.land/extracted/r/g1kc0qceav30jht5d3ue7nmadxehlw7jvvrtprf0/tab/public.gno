package tab

import (
	"strconv"
	"strings"
	"time"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/g1kc0qceav30jht5d3ue7nmadxehlw7jvvrtprf0/settle"
)

// OpenTab starts a new tab and returns its number. You're on it automatically.
//
//   - currency: "GNOT" (or empty) to settle on chain, or a 3-letter code such
//     as USD or EUR to keep score and settle however you like.
//   - members: addresses to add, separated by commas or spaces. Can be empty;
//     anyone on the tab can add people later.
//   - nickname: what the others will see instead of your address. Optional.
func OpenTab(cur realm, name, currency, members, nickname string) int {
	caller := cur.Previous().Address()
	name = cleanText(name, maxNameLen, "tab name")
	ccy, dec := currencyInfo(currency)

	lastID++
	t := &Tab{
		ID:        lastID,
		Name:      name,
		Currency:  ccy,
		Decimals:  dec,
		CreatedBy: caller,
		CreatedAt: time.Now(),
	}
	tabs.Set(pad(t.ID), t)
	t.addMember(caller)
	t.setNick(caller, nickname)
	for _, m := range strings.FieldsFunc(members, splitList) {
		t.addMember(address(m))
	}

	chain.Emit("TabOpened", "tab", strconv.Itoa(t.ID), "by", caller.String(), "currency", t.Currency)
	return t.ID
}

// AddMember puts someone else on a tab. Anyone already on it can do this.
func AddMember(cur realm, tabID int, member address, nickname string) {
	t := getTab(tabID)
	t.mustBeMember(cur.Previous().Address())
	if t.isMember(member) {
		panic("already on this tab")
	}
	t.addMember(member)
	t.setNick(member, nickname)
	chain.Emit("MemberAdded", "tab", strconv.Itoa(tabID), "member", member.String())
}

// SetNickname changes what you're called on one tab. Empty clears it.
func SetNickname(cur realm, tabID int, nickname string) {
	t := getTab(tabID)
	caller := cur.Previous().Address()
	t.mustBeMember(caller)
	t.setNick(caller, nickname)
}

// AddExpense records a bill you paid.
//
//   - amount: a decimal number in the tab's currency, e.g. "42.50".
//   - among: who shares it. Empty or "all" means everyone, evenly. Otherwise
//     a list of nicknames or addresses; add :N for a bigger share, so
//     "ana:2, ben" gives ana two thirds. You don't have to include yourself.
//
// Splits are exact to the smallest unit: 10.00 three ways is 3.34, 3.33, 3.33.
func AddExpense(cur realm, tabID int, memo, amount, among string) int {
	t := getTab(tabID)
	caller := cur.Previous().Address()
	t.mustBeMember(caller)

	amt, err := settle.ParseAmount(amount, t.Decimals)
	if err != nil || amt == 0 {
		panic("amount should look like 12.50 (max " + strconv.Itoa(t.Decimals) + " decimals)")
	}
	e := &Entry{
		Kind:   Expense,
		Memo:   cleanText(memo, maxMemoLen, "description"),
		Amount: amt,
		From:   caller,
		Shares: t.parseSplit(among, amt),
	}
	n := t.append(e)
	t.apply(e, 1)

	chain.Emit("Expense", "tab", strconv.Itoa(tabID), "entry", strconv.Itoa(n), "by", caller.String(), "amount", strconv.FormatInt(amt, 10))
	return n
}

// Pay settles part or all of your debt in GNOT. Attach the coins with -send;
// they go straight to the person you're paying, nothing stays in the realm.
//
// You can only pay someone who is owed, and only up to what you owe and they
// are owed. The settle-up section of the tab page lists the exact amounts.
func Pay(cur realm, tabID int, to address) {
	// These two checks belong together. OriginSend only proves the coins
	// reached this realm when the caller is a plain account calling us
	// directly; a `maketx run` script or another realm could have spent the
	// envelope before calling in. See effective-gno.md, "Verifying inbound
	// Coin payments".
	if !cur.Previous().IsUserCall() {
		panic("call Pay directly from your wallet (maketx call), not through a script or realm")
	}
	sent := unsafe.OriginSend()
	amount := sent.AmountOf(denom)
	if len(sent) != 1 || amount <= 0 {
		panic("attach the payment in ugnot with -send, e.g. -send 1500000ugnot")
	}

	t := getTab(tabID)
	if !t.isGNOT() {
		panic("this tab is in " + t.Currency + "; settle it off chain and have the recipient call GotPaid")
	}
	from := cur.Previous().Address()
	t.mustBeMember(from)
	if !t.isMember(to) {
		panic("not on this tab: " + to.String())
	}
	t.checkPayment(from, to, amount)

	e := &Entry{
		Kind:    Payment,
		Memo:    "paid in GNOT",
		Amount:  amount,
		From:    from,
		To:      to,
		OnChain: true,
	}
	n := t.append(e)
	t.apply(e, 1)
	gnotRouted += amount
	payments++

	// Effects are booked; now move the money.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, amount)})

	chain.Emit("Payment", "tab", strconv.Itoa(tabID), "entry", strconv.Itoa(n), "from", from.String(), "to", to.String(), "amount", strconv.FormatInt(amount, 10), "onchain", "true")
}

// GotPaid confirms that someone paid you outside the chain: cash, bank
// transfer, a round of drinks you agreed was worth it. Only the person who
// received the money can record it, so nobody can mark their own debt paid.
// Works on any tab, GNOT ones included.
func GotPaid(cur realm, tabID int, from, amount, note string) int {
	t := getTab(tabID)
	to := cur.Previous().Address()
	t.mustBeMember(to)
	payer := t.resolve(from)

	amt, err := settle.ParseAmount(amount, t.Decimals)
	if err != nil {
		panic("amount should look like 12.50")
	}
	t.checkPayment(payer, to, amt)

	note = strings.TrimSpace(note)
	if note == "" {
		note = "settled off chain"
	}
	e := &Entry{
		Kind:   Payment,
		Memo:   cleanText(note, maxMemoLen, "note"),
		Amount: amt,
		From:   payer,
		To:     to,
	}
	n := t.append(e)
	t.apply(e, 1)
	payments++

	chain.Emit("Payment", "tab", strconv.Itoa(tabID), "entry", strconv.Itoa(n), "from", payer.String(), "to", to.String(), "amount", strconv.FormatInt(amt, 10), "onchain", "false")
	return n
}

// Void cancels a ledger line and reverses its effect. You can void expenses you
// logged and off-chain payments you confirmed. GNOT payments are final.
func Void(cur realm, tabID int, entry int) {
	t := getTab(tabID)
	caller := cur.Previous().Address()
	e := t.entry(entry)
	if e.Voided {
		panic("already voided")
	}
	switch {
	case e.OnChain:
		panic("GNOT payments can't be voided; the coins already moved")
	case e.Kind == Expense && e.From != caller:
		panic("only the person who logged an expense can void it")
	case e.Kind == Payment && e.To != caller:
		panic("only the person who confirmed a payment can void it")
	}
	e.Voided = true
	t.apply(e, -1)
	if e.Kind == Payment {
		payments--
	}
	chain.Emit("Voided", "tab", strconv.Itoa(tabID), "entry", strconv.Itoa(entry))
}

// Balance returns what you're owed (positive) or owe (negative) on a tab, in
// its smallest unit. Handy for other realms that want to build on Tab.
func Balance(tabID int, who address) int64 {
	return getTab(tabID).netOf(who)
}

func splitList(r rune) bool { return r == ',' || r == ' ' || r == ';' || r == '\n' }

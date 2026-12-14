package kitty

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/settle"
)

// AddExpense records that payer paid amount for some of the members.
//
//   - amount: GNOT ("12.5") or ugnot ("12500000ugnot"), optionally plus a
//     surcharge (tip, tax): "84+10%" adds 10% of 84, "84+5" adds 5 GNOT.
//   - payer: address or nickname; empty or "me" means you. Several payers:
//     "ada:50,bo:30" (amount may then be empty; if given it must match).
//   - splitAmong: who shares it. "all" or "everyone" means every member,
//     by their default weights (SetWeight); "all-bo" or "all except bo,cy"
//     leaves people out; "@name" uses a saved split (SavePreset). A list of members ("ada,bo,g1...") splits equally among them.
//     Weights ("ada*2,bo,cy") split by weight, each from 1 to MaxWeight; a
//     name without "*n" counts 1. Amounts ("ada:10,bo:2.5") give exact
//     shares that must add up to amount, and every name listed needs one.
//     Percentages ("ada:40%,bo:60%", one decimal at most) must total 100%.
//     Weights, amounts and percentages cannot be mixed in one split. It
//     cannot be empty: an empty list (every box unticked on the form) is an
//     error, never "everyone". Equal, weighted and percentage splits are
//     exact to the ugnot: each share is rounded down and the units left over
//     go to the largest remainders, ties to the earlier member in kitty
//     order (not typing order).
//   - note: what it was for (optional, up to 140 bytes).
//
// Any member can log an expense; the event records who logged it. Returns the
// event ID, which Void needs.
func AddExpense(cur realm, id int, amount, payer, splitAmong, note string) int {
	k, author := memberCall(cur, id)
	return k.logExpense(k.newExpense(author, amount, payer, splitAmong, "", note)).ID
}

// AddItems records an itemized receipt as one expense. items lists
// "name amount who" separated by ';', where who is any splitAmong form:
// "pizza 12 ada,bo; wine 20 all; tip 5 all". Each member's share is the sum
// of their parts of each item. payer is as in AddExpense.
func AddItems(cur realm, id int, payer, items, note string) int {
	k, author := memberCall(cur, id)
	if strings.TrimSpace(items) == "" {
		fail("list at least one item, e.g. pizza 12 ada,bo")
	}
	return k.logExpense(k.newExpense(author, "", payer, "", items, note)).ID
}

// Correct replaces an expense you logged, within the void window, in one
// call: it voids event eventID and logs the new expense (arguments as in
// AddExpense). Both event pages link to each other. Returns the new event ID.
func Correct(cur realm, id int, eventID int, amount, payer, splitAmong, note string) int {
	k, author := memberCall(cur, id)
	old := k.expense(eventID)
	if old.Author != author {
		fail("only the member who logged event #%d can correct it; others can void it", eventID)
	}
	e := k.newExpense(author, amount, payer, splitAmong, "", note)
	e.Ref = eventID
	v := k.void(author, old, "corrected", k.count+2)
	e = k.logExpense(e)
	chain.Emit("ExpenseCorrected", "id", strconv.Itoa(id), "target", strconv.Itoa(eventID),
		"void", strconv.Itoa(v.ID), "event", strconv.Itoa(e.ID))
	return e.ID
}

// Repeat logs a copy of an earlier expense (rent, the weekly shop): same
// amount, payers, shares and items, logged by you, linked to the original.
// An empty note keeps the original's. Returns the new event ID.
func Repeat(cur realm, id int, eventID int, note string) int {
	k, author := memberCall(cur, id)
	return k.repeat(author, eventID, note).ID
}

// Void cancels an expense or a recorded payment, within the kitty's void
// window (72 hours unless SetVoidWindow changed it). Who can void it: the
// member who logged it, the kitty's creator, and, for an expense, its payers
// and every member who shares it (so anyone put in debt by an expense they
// never agreed to can undo it). A member who was added by someone else and
// has neither confirmed nor acted in the kitty yet can void an expense
// charging them at any time. The
// original stays in the history, marked as voided, next to the void event
// and its reason. GNOT settlements cannot be
// voided: that money has moved.
func Void(cur realm, id int, eventID int, reason string) {
	k, caller := memberCall(cur, id)
	target := k.event(eventID)
	if target == nil {
		fail("no event #%d in kitty %d", eventID, id)
	}
	switch target.Kind {
	case KindExpense, KindPayment:
	case KindSettle:
		fail("GNOT settlements cannot be voided")
	default:
		fail("event #%d cannot be voided", eventID)
	}
	if !k.canVoid(caller, target) {
		fail("event #%d can only be voided by the member who logged it, the creator, or (for an expense) its payer or someone who shares it", eventID)
	}
	k.void(caller, target, reason, 0)
}

// newExpense builds (without logging) an expense from AddExpense-style
// arguments, or from an itemized receipt when items is not empty.
func (k *Kitty) newExpense(author address, amount, payer, split, items, note string) *Event {
	note, err := cleanText(note, MaxNoteLen)
	check(err)
	e := &Event{Kind: KindExpense, Author: author, Payer: author, Note: note}
	var shares []Share
	multi := strings.Contains(payer, ":")
	if items != "" {
		e.Items, e.Amount, shares = k.parseItems(items)
	} else if !multi || strings.TrimSpace(amount) != "" {
		e.Amount, e.Base = parseTotal(amount)
	}
	if multi {
		var sum int64
		for _, s := range k.parseList(payer, "payer") {
			e.PaidBy = append(e.PaidBy, s.Member)
			e.PaidAmt = append(e.PaidAmt, s.Amount)
			sum += s.Amount
		}
		if e.Amount != 0 && sum != e.Amount {
			fail("payers add up to %s GNOT, but the expense is %s GNOT", gnot(sum), gnot(e.Amount))
		}
		e.Amount, e.Payer = sum, e.PaidBy[0]
		if len(e.PaidBy) == 1 {
			e.PaidBy, e.PaidAmt = nil, nil
		}
	} else if p := strings.ToLower(strings.TrimSpace(payer)); p != "" && p != "me" {
		e.Payer = k.resolve(payer)
	}
	if items == "" {
		shares = k.parseSplit(e.Amount, split)
	}
	for _, s := range shares {
		e.SharedBy = append(e.SharedBy, s.Member)
		e.ShareAmt = append(e.ShareAmt, s.Amount)
	}
	return e
}

// logExpense appends an expense and emits ExpenseAdded (with a "payers"
// list "addr:ugnot,..." when several people paid).
func (k *Kitty) logExpense(e *Event) *Event {
	if k.MaxExpense > 0 && e.Amount > k.MaxExpense {
		fail("expenses in kitty %d are capped at %s %s; ask the creator or an admin to raise the cap (SetMaxExpense)", k.ID, gnot(k.MaxExpense), k.unit())
	}
	e = k.append(e)
	attrs := []string{"id", strconv.Itoa(k.ID), "event", strconv.Itoa(e.ID), "payer", string(e.Payer),
		"amount", strconv.FormatInt(e.Amount, 10), "author", string(e.Author)}
	if len(e.PaidBy) > 0 {
		ps := []string{}
		for _, p := range e.Payers() {
			ps = append(ps, string(p.Member)+":"+strconv.FormatInt(p.Amount, 10))
		}
		attrs = append(attrs, "payers", strings.Join(ps, ","))
	}
	chain.Emit("ExpenseAdded", attrs...)
	return e
}

// expense returns expense n or aborts.
func (k *Kitty) expense(n int) *Event {
	e := k.event(n)
	if e == nil || e.Kind != KindExpense {
		fail("event #%d is not an expense in kitty %d", n, k.ID)
	}
	return e
}

// repeat logs a copy of expense eventID by author and emits ExpenseRepeated.
func (k *Kitty) repeat(author address, eventID int, note string) *Event {
	src := k.expense(eventID)
	if k.voidOf(eventID) != 0 {
		fail("event #%d is voided: repeat the one that replaced it", eventID)
	}
	// Everyone on the copy must still be in the kitty (not left).
	for _, a := range src.SharedBy {
		k.mustMember(a)
	}
	for _, p := range src.Payers() {
		k.mustMember(p.Member)
	}
	note, err := cleanText(note, MaxNoteLen)
	check(err)
	if note == "" {
		note = src.Note
	}
	e := k.logExpense(&Event{
		Kind:     KindExpense,
		Author:   author,
		Payer:    src.Payer,
		Amount:   src.Amount,
		Note:     note,
		PaidBy:   append([]address(nil), src.PaidBy...),
		PaidAmt:  append([]int64(nil), src.PaidAmt...),
		SharedBy: append([]address(nil), src.SharedBy...),
		ShareAmt: append([]int64(nil), src.ShareAmt...),
		Items:    src.Items,
		Base:     src.Base,
		Ref:      eventID,
	})
	chain.Emit("ExpenseRepeated", "id", strconv.Itoa(k.ID), "source", strconv.Itoa(eventID), "event", strconv.Itoa(e.ID))
	return e
}

// void logs a void of target (within the window, once) and emits
// EventVoided. ref is the replacement expense when Correct voids.
func (k *Kitty) void(by address, target *Event, reason string, ref int) *Event {
	if time.Now().Sub(target.When()) > k.voidWindow() && (ref != 0 || !k.unconfirmedCharge(by, target)) {
		fail("event #%d is older than %d hours and can no longer be voided", target.ID, k.voidHours())
	}
	if k.voidOf(target.ID) != 0 {
		fail("event #%d is already voided", target.ID)
	}
	// A void moves balances: everyone it touches must still be in.
	as := append([]address{target.To}, target.SharedBy...)
	for _, p := range target.Payers() {
		as = append(as, p.Member)
	}
	for _, a := range as {
		if m := k.member(a); m != nil && m.Left {
			fail("%s left kitty %d: they must rejoin before event #%d can be voided", k.label(a), k.ID, target.ID)
		}
	}
	reason, err := cleanText(reason, MaxNoteLen)
	check(err)
	e := k.append(&Event{Kind: KindVoid, Author: by, Target: target.ID, Note: reason, Ref: ref})
	k.disputed.Remove(key(target.ID)) // voiding settles its disputes
	kind := "expense"
	if target.Kind == KindPayment {
		kind = "payment"
	}
	chain.Emit("EventVoided",
		"id", strconv.Itoa(k.ID),
		"event", strconv.Itoa(e.ID),
		"target", strconv.Itoa(target.ID),
		"author", string(by),
		"kind", kind,
		"amount", strconv.FormatInt(target.Amount, 10))
	return e
}

// unconfirmedCharge reports whether expense e charges a, who was added by
// someone else and has neither confirmed nor done anything in the kitty yet.
// Anyone can list any address in a kitty, so such a charge binds nobody: a
// can void it at any time. Confirming, or any action other than voiding and
// leaving, ends this for good, even if a leaves and is added again.
func (k *Kitty) unconfirmedCharge(a address, e *Event) bool {
	m := k.member(a)
	if m == nil || !m.Invited || m.Bound || e.Kind != KindExpense {
		return false
	}
	for _, s := range e.SharedBy {
		if s == a {
			return true
		}
	}
	return false
}

// canVoid reports whether a may void event e (see Void).
func (k *Kitty) canVoid(a address, e *Event) bool {
	if a == e.Author || a == k.Creator {
		return true
	}
	if e.Kind != KindExpense {
		return false
	}
	if a == e.Payer {
		return true
	}
	for _, s := range e.PaidBy {
		if s == a {
			return true
		}
	}
	for _, s := range e.SharedBy {
		if s == a {
			return true
		}
	}
	return false
}

// parseSplit turns the splitAmong argument into shares that sum to total.
//
//	"all", "everyone"  every member who has not left, by default weight ("" is an error)
//	"all-bo"           everyone except bo (also "all except bo,cy", "everyone but bo")
//	"@flat"            the split saved as flat (SavePreset)
//	"ada,bo,cy"        those members, equally
//	"ada*2,bo,cy"      by weight: ada counts twice (a couple, a big eater)
//	"ada:10,bo:2.5"    exact amounts that must add up to the total
//	"ada:40%,bo:60%"   percentages that must add up to 100%
//
// Equal, weighted and percentage splits are exact to the ugnot: units left
// over after rounding down go to the largest remainders, ties to the earlier
// member in kitty order, so the result never depends on how the names were
// typed.
func (k *Kitty) parseSplit(total int64, spec string) []Share {
	spec = k.expandPreset(spec)
	items := splitList(spec)
	if len(items) == 0 {
		fail("tick at least one person, or write all")
	}
	if w := strings.ToLower(strings.TrimSpace(spec)); w == "all" || w == "everyone" {
		return k.allShares(total, nil)
	}
	if rest, ok := allExcept(spec); ok {
		skip := map[address]bool{}
		for _, who := range splitList(rest) {
			a := k.resolve(who)
			if skip[a] {
				fail("%s appears twice in the split", k.label(a))
			}
			skip[a] = true
		}
		if len(skip) == 0 {
			fail("name who to leave out, e.g. all-bo or all except bo,cy")
		}
		return k.allShares(total, skip)
	}

	custom := strings.Contains(spec, ":")
	if custom && strings.Contains(spec, "*") {
		fail("use either amounts (ada:10) or weights (ada*2) in one split, not both")
	}
	pct := strings.Contains(spec, "%")
	var pctSum int64
	seen := map[address]bool{}
	weightOf := map[address]int64{}
	addrs := []address{}
	amounts := []int64{}
	for _, it := range items {
		who, amt := it, ""
		var w int64 = 1
		if i := strings.IndexByte(it, ':'); i >= 0 {
			who, amt = it[:i], it[i+1:]
		} else if custom {
			fail("mix of custom and equal shares in %q: give every member an amount", spec)
		}
		if i := strings.IndexByte(it, '*'); i >= 0 {
			who = it[:i]
			n, err := strconv.Atoi(strings.TrimSpace(it[i+1:]))
			if err != nil || n < 1 || n > MaxWeight {
				fail("invalid weight in %q: use a whole number from 1 to %d", it, MaxWeight)
			}
			w = int64(n)
		}
		a := k.resolve(who)
		if seen[a] {
			fail("%s appears twice in the split", k.label(a))
		}
		seen[a] = true
		weightOf[a] = w
		addrs = append(addrs, a)
		if pct {
			p := strings.TrimSpace(amt)
			n, ok := permille(strings.TrimSuffix(p, "%"))
			if !ok || n == 0 || !strings.HasSuffix(p, "%") {
				fail("invalid percentage in %q: give everyone one, like ada:40%", it)
			}
			weightOf[a] = n
			pctSum += n
		} else if custom {
			n, err := parseAmount(amt)
			check(err)
			amounts = append(amounts, n)
		}
	}
	if pct && pctSum != 1000 {
		fail("percentages add up to %s%%, not 100%%", strconv.FormatInt(pctSum/10, 10)+"."+strconv.FormatInt(pctSum%10, 10))
	}
	if !custom || pct {
		// Kitty member order, so rounding never depends on typing order.
		ordered := []address{}
		weights := []int64{}
		for _, m := range k.Members {
			if seen[m.Addr] {
				ordered = append(ordered, m.Addr)
				weights = append(weights, weightOf[m.Addr])
			}
		}
		return weightedShares(total, ordered, weights)
	}

	var sum int64
	shares := make([]Share, len(addrs))
	for i, a := range addrs {
		sum += amounts[i] // each <= 1e15 and <= 50 items: no overflow
		shares[i] = Share{Member: a, Amount: amounts[i]}
	}
	if sum != total {
		fail("custom shares add up to %s GNOT, but the expense is %s GNOT", gnot(sum), gnot(total))
	}
	return shares
}

// parseList reads "who:amount" pairs ("ada:50,bo:30"), each member once.
func (k *Kitty) parseList(spec, what string) []Share {
	out := []Share{}
	seen := map[address]bool{}
	var sum int64
	for _, it := range splitList(spec) {
		i := strings.IndexByte(it, ':')
		if i < 0 {
			fail("give every %s an amount, e.g. ada:50,bo:30", what)
		}
		a := k.resolve(it[:i])
		if seen[a] {
			fail("%s appears twice", k.label(a))
		}
		seen[a] = true
		n, err := parseAmount(it[i+1:])
		check(err)
		sum += n // <= 50 items of <= 1e15: no overflow
		out = append(out, Share{Member: a, Amount: n})
	}
	if len(out) == 0 {
		fail("give at least one %s", what)
	}
	checkTotal(sum)
	return out
}

// parseItems reads an itemized receipt, "pizza 12 ada,bo; wine 20 all":
// each item is a name, an amount and a split (any splitAmong form). It
// returns the receipt as stored, its total, and each member's summed share
// in kitty order.
func (k *Kitty) parseItems(s string) (string, int64, []Share) {
	s, err := cleanText(s, MaxItemLen)
	check(err)
	kept := []string{}
	per := map[address]int64{}
	var total int64
	for _, it := range strings.Split(s, ";") {
		f := strings.Fields(it)
		if len(f) == 0 {
			continue
		}
		j := 1 // the name takes at least one word
		for j < len(f) && !parsesAsAmount(f[j]) {
			j++
		}
		if j >= len(f)-1 {
			fail("cannot read item %q: use name amount who, e.g. pizza 12 ada,bo", strings.TrimSpace(it))
		}
		amt, _ := parseAmount(f[j])
		for _, sh := range k.parseSplit(amt, strings.Join(f[j+1:], " ")) {
			per[sh.Member] += sh.Amount
		}
		total += amt
		kept = append(kept, strings.Join(f, " "))
	}
	if len(kept) == 0 || len(kept) > MaxItems {
		fail("list 1 to %d items, e.g. pizza 12 ada,bo; wine 20 all", MaxItems)
	}
	checkTotal(total)
	shares := []Share{}
	for _, m := range k.Members {
		if n, ok := per[m.Addr]; ok {
			shares = append(shares, Share{Member: m.Addr, Amount: n})
		}
	}
	return strings.Join(kept, "; "), total, shares
}

func weightedShares(total int64, addrs []address, weights []int64) []Share {
	parts, err := settle.SplitWeighted(total, weights)
	check(err)
	shares := make([]Share, len(addrs))
	for i, a := range addrs {
		shares[i] = Share{Member: a, Amount: parts[i]}
	}
	return shares
}

// allShares splits total among the active members not in skip, by their
// default weights.
func (k *Kitty) allShares(total int64, skip map[address]bool) []Share {
	addrs := []address{}
	weights := []int64{}
	for _, m := range k.active() {
		if skip[m.Addr] {
			continue
		}
		addrs = append(addrs, m.Addr)
		weights = append(weights, m.weight())
	}
	if len(addrs) == 0 {
		fail("nobody is left to share it")
	}
	return weightedShares(total, addrs, weights)
}

// allExcept reads "all-bo,cy", "all except bo,cy" or "everyone but bo" and
// returns the names left out.
func allExcept(spec string) (string, bool) {
	s := strings.TrimSpace(spec)
	l := strings.ToLower(s)
	for _, p := range []string{"all except ", "everyone except ", "all but ", "everyone but ", "all-", "everyone-", "all -", "everyone -"} {
		if strings.HasPrefix(l, p) {
			return s[len(p):], true
		}
	}
	return "", false
}

func (m *Member) weight() int64 {
	if m.Weight < 1 {
		return 1
	}
	return m.Weight
}

package kitty

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// NudgeEvery is how often a creditor may nudge the same debtor.
const NudgeEvery = 24 * time.Hour

// social is what members said about one event.
type social struct {
	Comments []int     // comment event IDs, oldest first
	Acks     []address // sharers who acknowledged it (Ack)
}

// Comment adds a comment (up to 140 bytes) to any event of the kitty. It is
// logged as its own event, shown on that event's page, and moves no money.
// Returns the comment's event ID.
func Comment(cur realm, id int, eventID int, text string) int {
	k, author := memberCall(cur, id)
	if k.event(eventID) == nil {
		fail("no event #%d in kitty %d", eventID, id)
	}
	e := k.append(&Event{Kind: KindComment, Author: author, Target: eventID, Note: mustText(text)})
	s := k.socialOf(eventID, true)
	s.Comments = append(s.Comments, e.ID)
	k.emitSocial("CommentAdded", e)
	return e.ID
}

// Dispute flags an expense you share as wrong, with a reason. The kitty page
// and the history mark it as disputed until its author voids or corrects it,
// or you withdraw with Resolve. Returns the dispute's event ID.
func Dispute(cur realm, id int, eventID int, reason string) int {
	k, author := memberCall(cur, id)
	k.mustShare(eventID, author)
	if k.disputeBy(eventID, author) != 0 {
		fail("you already disputed event #%d", eventID)
	}
	e := k.append(&Event{Kind: KindDispute, Author: author, Target: eventID, Note: mustText(reason)})
	k.disputed.Set(key(eventID), append(k.disputes(eventID), e.ID))
	k.emitSocial("ExpenseDisputed", e)
	return e.ID
}

// Resolve withdraws your open dispute on an expense.
func Resolve(cur realm, id int, eventID int) {
	k, author := memberCall(cur, id)
	d := k.disputeBy(eventID, author)
	if d == 0 {
		fail("you have no open dispute on event #%d", eventID)
	}
	e := k.append(&Event{Kind: KindResolve, Author: author, Target: eventID, Ref: d})
	open := []int{}
	for _, x := range k.disputes(eventID) {
		if x != d {
			open = append(open, x)
		}
	}
	if len(open) == 0 {
		k.disputed.Remove(key(eventID))
	} else {
		k.disputed.Set(key(eventID), open)
	}
	k.emitSocial("DisputeResolved", e)
}

// Ack confirms you saw an expense you share. The event page lists who did,
// the history shows "seen by 3/4". Whoever logged an expense has seen it.
func Ack(cur realm, id int, eventID int) {
	k, author := memberCall(cur, id)
	k.mustShare(eventID, author)
	if k.saw(k.event(eventID), author) {
		fail("you already saw event #%d", eventID)
	}
	e := k.append(&Event{Kind: KindAck, Author: author, Target: eventID})
	s := k.socialOf(eventID, true)
	s.Acks = append(s.Acks, author)
	k.emitSocial("ExpenseAcknowledged", e)
}

// Nudge reminds who (nickname or address), who owes you, to pay. It is
// logged and shown on their payment card. Once per pair every 24 hours.
func Nudge(cur realm, id int, who string) int {
	k, author := memberCall(cur, id)
	debtor := k.resolve(who)
	if k.payable(debtor, author) <= 0 {
		fail("%s does not owe you anything", k.label(debtor))
	}
	if last := k.lastNudge(debtor, author); last != nil && time.Now().Sub(last.When()) < NudgeEvery {
		fail("you already nudged %s in the last 24 hours", k.label(debtor))
	}
	e := k.append(&Event{Kind: KindNudge, Author: author, Payer: debtor, To: author})
	k.nudges.Set(string(debtor)+">"+string(author), e.ID)
	chain.Emit("Nudged", "id", strconv.Itoa(id), "event", strconv.Itoa(e.ID), "from", string(author), "to", string(debtor))
	return e.ID
}

func mustText(s string) string {
	s, err := cleanText(s, MaxNoteLen)
	check(err)
	if s == "" {
		fail("text is required")
	}
	return s
}

func (k *Kitty) emitSocial(name string, e *Event) {
	chain.Emit(name, "id", strconv.Itoa(k.ID), "event", strconv.Itoa(e.ID),
		"target", strconv.Itoa(e.Target), "author", string(e.Author))
}

// mustShare aborts unless n is a live (not voided) expense that a shares.
func (k *Kitty) mustShare(n int, a address) {
	e := k.expense(n)
	if k.voidOf(n) != 0 {
		fail("event #%d is voided", n)
	}
	for _, s := range e.SharedBy {
		if s == a {
			return
		}
	}
	fail("only members who share expense #%d can do this", n)
}

func (k *Kitty) socialOf(n int, create bool) *social {
	if v := k.social.Get(key(n)); v != nil {
		return v.(*social)
	}
	if !create {
		return nil
	}
	s := &social{}
	k.social.Set(key(n), s)
	return s
}

// disputes returns the open dispute event IDs on expense n.
func (k *Kitty) disputes(n int) []int {
	if v := k.disputed.Get(key(n)); v != nil {
		return v.([]int)
	}
	return nil
}

// disputeBy returns a's open dispute event on expense n, or 0.
func (k *Kitty) disputeBy(n int, a address) int {
	for _, d := range k.disputes(n) {
		if k.event(d).Author == a {
			return d
		}
	}
	return 0
}

// openDisputesBy returns an expense a has an open dispute on, or 0.
func (k *Kitty) dropDisputesBy(a address) {
	for n := k.openDisputesBy(a); n != 0; n = k.openDisputesBy(a) {
		open := []int{}
		for _, d := range k.disputes(n) {
			if k.event(d).Author != a {
				open = append(open, d)
			}
		}
		if len(open) == 0 {
			k.disputed.Remove(key(n))
		} else {
			k.disputed.Set(key(n), open)
		}
	}
}

func (k *Kitty) openDisputesBy(a address) int {
	n := 0
	k.disputed.Iterate("", "", func(id string, v any) bool {
		for _, d := range v.([]int) {
			if k.event(d).Author == a {
				n = k.event(d).Target
				return true
			}
		}
		return false
	})
	return n
}

// saw reports whether a logged or acknowledged expense e.
func (k *Kitty) saw(e *Event, a address) bool {
	if a == e.Author {
		return true
	}
	if s := k.socialOf(e.ID, false); s != nil {
		for _, x := range s.Acks {
			if x == a {
				return true
			}
		}
	}
	return false
}

// seenBy lists the sharers of expense e who saw it: its author if they
// share it, then the acks (only sharers can ack, the author cannot).
func (k *Kitty) seenBy(e *Event) []address {
	out := []address{}
	for _, a := range e.SharedBy {
		if a == e.Author {
			out = append(out, a)
		}
	}
	if s := k.socialOf(e.ID, false); s != nil {
		out = append(out, s.Acks...)
	}
	return out
}

func (k *Kitty) lastNudge(debtor, creditor address) *Event {
	if v := k.nudges.Get(string(debtor) + ">" + string(creditor)); v != nil {
		return k.event(v.(int))
	}
	return nil
}

// badges is the history's suffix for a live expense: disputed, seen by x/n.
func (k *Kitty) badges(e *Event) string {
	if e.Kind != KindExpense {
		return ""
	}
	s := " · seen by " + strconv.Itoa(len(k.seenBy(e))) + "/" + strconv.Itoa(len(e.SharedBy))
	if len(k.disputes(e.ID)) > 0 {
		s = " ⚠️ **disputed**" + s
	}
	return s
}

// disputeBlock warns about open disputes on the kitty page, 10 lines at
// most however many there are, to bound the page.
func (k *Kitty) disputeBlock() string {
	if k.disputed.Size() == 0 {
		return ""
	}
	var b strings.Builder
	b.WriteString("> [!WARNING] Disputed expenses\n")
	lines, more := 0, 0
	k.disputed.Iterate("", "", func(_ string, v any) bool {
		for _, d := range v.([]int) {
			if lines == 10 {
				more++
				continue
			}
			lines++
			de := k.event(d)
			b.WriteString("> - " + k.evLink(de.Target) + " " + k.describe(k.event(de.Target)) + ": " +
				k.label(de.Author) + " disputes it (" + md(de.Note) + ")\n")
		}
		return false
	})
	if more > 0 {
		b.WriteString("> - and " + strconv.Itoa(more) + " more\n")
	}
	b.WriteString("> \n> Whoever logged it can void or correct it; the disputer can withdraw.\n\n")
	return b.String()
}

// socialBlock is the event page's acks, disputes, comments and buttons.
func (k *Kitty) socialBlock(e *Event) string {
	var b strings.Builder
	id, n := strconv.Itoa(k.ID), strconv.Itoa(e.ID)
	live := e.Kind == KindExpense && k.voidOf(e.ID) == 0
	if live {
		seen := []string{}
		for _, a := range k.seenBy(e) {
			seen = append(seen, k.label(a))
		}
		b.WriteString("\n**Seen by " + strconv.Itoa(len(seen)) + "/" + strconv.Itoa(len(e.SharedBy)) + ":** " +
			strings.Join(seen, ", ") + "\n\n")
		for _, d := range k.disputes(e.ID) {
			de := k.event(d)
			b.WriteString("> [!WARNING] Disputed by " + k.label(de.Author) + "\n> " + md(de.Note) + "\n\n")
		}
	}
	if s := k.socialOf(e.ID, false); s != nil && len(s.Comments) > 0 {
		b.WriteString("\n## Comments\n\n")
		for _, c := range s.Comments {
			ce := k.event(c)
			b.WriteString("- **" + k.label(ce.Author) + "** · " + ce.When().Format("2 Jan 15:04") + ": " + md(ce.Note) + "\n")
		}
	}
	if k.Closed {
		return b.String()
	}
	b.WriteString("\n" + button(helpLink("Comment", "id", id, "eventID", n, "text", ""), "Comment", "outline"))
	if live {
		b.WriteString(button(helpLink("Ack", "id", id, "eventID", n), "I saw it", "outline"))
		b.WriteString(button(helpLink("Dispute", "id", id, "eventID", n, "reason", ""), "Dispute", "caution"))
		if len(k.disputes(e.ID)) > 0 {
			b.WriteString(button(helpLink("Resolve", "id", id, "eventID", n), "Withdraw my dispute", "outline"))
		}
		b.WriteString("\nMembers who share it can confirm they saw it, or dispute it until it is fixed.\n")
	}
	return b.String()
}

func (k *Kitty) evLink(n int) string {
	return "[#" + strconv.Itoa(n) + "](" + realmLink(strconv.Itoa(k.ID)+"/e/"+strconv.Itoa(n)) + ")"
}

// nudgeNote is "*ada nudged cy 2h ago*" for a payment card, or "".
func (k *Kitty) nudgeNote(from, to address) string {
	e := k.lastNudge(from, to)
	if e == nil {
		return ""
	}
	return "*" + k.label(to) + " nudged " + k.label(from) + " " + ago(e.Unix) + "*\n\n"
}

// ago is a rough age: "just now", "5m ago", "2h ago", "3d ago".
func ago(unix int64) string {
	d := time.Now().Unix() - unix
	switch {
	case d < 60:
		return "just now"
	case d < 3600:
		return strconv.FormatInt(d/60, 10) + "m ago"
	case d < 86400:
		return strconv.FormatInt(d/3600, 10) + "h ago"
	}
	return strconv.FormatInt(d/86400, 10) + "d ago"
}

// tagEmoji is the icon of a well-known tag ("🍕 " for food), or "".
func tagEmoji(tag string) string {
	switch tag {
	case "food":
		return "🍕 "
	case "drinks":
		return "🍻 "
	case "transport":
		return "🚕 "
	case "stay":
		return "🏨 "
	case "groceries":
		return "🛒 "
	case "fun":
		return "🎉 "
	case "rent":
		return "🏠 "
	case "other":
		return "📦 "
	}
	return ""
}

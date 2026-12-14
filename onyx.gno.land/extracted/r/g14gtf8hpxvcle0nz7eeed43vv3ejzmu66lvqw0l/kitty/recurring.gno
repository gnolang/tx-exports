package kitty

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

const (
	MaxSchedules = 10 // recurring expenses per kitty
	MaxRecurDays = 365
)

// schedule is a recurring expense: event Event is repeated every Days days,
// the next time at Next (unix seconds).
type schedule struct {
	Event  int
	Days   int
	Next   int64
	Author address
}

// SetRecurring repeats expense eventID every `days` days (rent every 30,
// the weekly shop every 7), the first time `days` days from now; 0 stops
// it. Whoever logged the expense, the creator and admins can. Copies are
// logged by RunRecurring, which any member can call once one is due.
func SetRecurring(cur realm, id int, eventID int, days int) {
	k, me := memberCall(cur, id)
	e := k.expense(eventID)
	if me != e.Author && me != k.Creator && !k.isAdmin(me) {
		fail("only whoever logged event #%d, the creator or an admin can schedule it", eventID)
	}
	if days == 0 {
		if !k.recurring.Has(key(eventID)) {
			fail("event #%d does not recur", eventID)
		}
		k.recurring.Remove(key(eventID))
		k.setting(me, "recurring", "#"+strconv.Itoa(eventID)+"=", "")
		return
	}
	if days < 1 || days > MaxRecurDays {
		fail("repeat every 1 to %d days", MaxRecurDays)
	}
	if k.voidOf(eventID) != 0 {
		fail("event #%d is voided", eventID)
	}
	if !k.recurring.Has(key(eventID)) && k.recurring.Size() >= MaxSchedules {
		fail("at most %d recurring expenses per kitty", MaxSchedules)
	}
	k.recurring.Set(key(eventID), &schedule{Event: eventID, Days: days, Next: time.Now().Unix() + int64(days)*86400, Author: me})
	k.setting(me, "recurring", "#"+strconv.Itoa(eventID)+"="+strconv.Itoa(days), "")
}

// RunRecurring logs one copy of every recurring expense that is due and
// moves its next date past now (missed periods are skipped, not caught up).
// Any member can call it; each copy is logged in the name of whoever set the
// schedule. A schedule that can no longer run (its expense was voided or is
// over the expense cap, someone on it left, or whoever set it left) is
// dropped instead of blocking the others. Returns how many were logged.
func RunRecurring(cur realm, id int) int {
	k, _ := memberCall(cur, id)
	now := time.Now().Unix()
	due := []*schedule{}
	k.recurring.Iterate("", "", func(_ string, v any) bool {
		if s := v.(*schedule); s.Next <= now {
			due = append(due, s)
		}
		return false
	})
	if len(due) == 0 {
		fail("no recurring expense is due in kitty %d", id)
	}
	n := 0
	for _, s := range due {
		if !k.canRepeat(s) {
			k.recurring.Remove(key(s.Event))
			chain.Emit("RecurringDropped", "id", strconv.Itoa(id), "event", strconv.Itoa(s.Event))
			continue
		}
		k.repeat(s.Author, s.Event, "")
		// One copy per due schedule: periods missed meanwhile (the kitty was
		// closed, nobody called) are skipped, not caught up.
		period := int64(s.Days) * 86400
		s.Next += ((now-s.Next)/period + 1) * period
		n++
	}
	return n
}

// canRepeat reports whether schedule s can still log a copy: its expense is
// not voided and its author, payers and sharers are all still members.
func (k *Kitty) canRepeat(s *schedule) bool {
	src := k.event(s.Event)
	if src == nil || src.Kind != KindExpense || k.voidOf(s.Event) != 0 {
		return false
	}
	if k.MaxExpense > 0 && src.Amount > k.MaxExpense {
		return false // over the expense cap set since
	}
	still := func(a address) bool {
		m := k.member(a)
		return m != nil && !m.Left
	}
	if !still(s.Author) {
		return false
	}
	for _, a := range src.SharedBy {
		if !still(a) {
			return false
		}
	}
	for _, p := range src.Payers() {
		if !still(p.Member) {
			return false
		}
	}
	return true
}

// dueSchedules counts the recurring expenses that are due now.
func (k *Kitty) dueSchedules() int {
	n := 0
	now := time.Now().Unix()
	k.recurring.Iterate("", "", func(_ string, v any) bool {
		if v.(*schedule).Next <= now {
			n++
		}
		return false
	})
	return n
}

// recurringNotice offers to log the recurring expenses that are due.
func (k *Kitty) recurringNotice() string {
	n := k.dueSchedules()
	if n == 0 || k.Closed {
		return ""
	}
	return "🔁 " + strconv.Itoa(n) + " recurring expense(s) due. " +
		button(helpLink("RunRecurring", "id", strconv.Itoa(k.ID)), "Log them now", "outline") + "\n\n"
}

func renderRecurring(k *Kitty) string {
	var b strings.Builder
	b.WriteString(k.head("recurring expenses"))
	id := strconv.Itoa(k.ID)
	if k.recurring.Size() == 0 {
		return b.String() + "Nothing repeats yet. Open an expense and repeat it every n days (SetRecurring).\n\n[Repeat an expense](" +
			helpLink("SetRecurring", "id", id, "eventID", "", "days", "30") + ")\n"
	}
	now := time.Now().Unix()
	b.WriteString("| Expense | Every | Next | |\n|---|---|---|---|\n")
	k.recurring.Iterate("", "", func(_ string, v any) bool {
		s := v.(*schedule)
		what := "#" + strconv.Itoa(s.Event)
		if e := k.event(s.Event); e != nil {
			what = k.evLink(s.Event) + " " + gnot(e.Amount) + " " + k.unit() + " " + md(e.Note)
		}
		next := time.Unix(s.Next, 0).UTC().Format("2 Jan 2006")
		if s.Next <= now {
			next = "**due**"
		}
		b.WriteString("| " + what + " | " + strconv.Itoa(s.Days) + " days | " + next + " | [stop](" +
			helpLink("SetRecurring", "id", id, "eventID", strconv.Itoa(s.Event), "days", "0") + ") |\n")
		return false
	})
	b.WriteString("\n" + button(helpLink("RunRecurring", "id", id), "Log the due ones", "outline") + "\n")
	return b.String()
}

package kitty

import (
	"strconv"
	"strings"

	"gno.land/p/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/settle"
)

// Exists reports whether kitty id exists.
func Exists(id int) bool {
	return getKitty(id) != nil
}

// Info returns a kitty's name, creator, whether it is closed, its member
// count (not counting members who left) and its event count. All zero if
// the kitty does not exist.
func Info(id int) (name string, creator address, closed bool, members int, events int) {
	k := getKitty(id)
	if k == nil {
		return
	}
	return k.Name, k.Creator, k.Closed, len(k.active()), k.count
}

// IsMember reports whether a is a member of kitty id (and has not left).
func IsMember(id int, a address) bool {
	k := getKitty(id)
	if k == nil {
		return false
	}
	m := k.member(normAddr(string(a)))
	return m != nil && !m.Left
}

// Members returns the members who have not left as "address:nickname"
// pairs, comma-separated, in kitty order (nickname empty if none).
func Members(id int) string {
	k := mustGet(id)
	parts := []string{}
	for _, m := range k.active() {
		parts = append(parts, string(m.Addr)+":"+m.Nickname)
	}
	return strings.Join(parts, ",")
}

// PendingRequests returns the open join requests as "address:nickname"
// pairs, oldest first.
func PendingRequests(id int) string {
	k := mustGet(id)
	parts := []string{}
	for _, r := range k.Pending {
		parts = append(parts, string(r.Addr)+":"+r.Nickname)
	}
	return strings.Join(parts, ",")
}

// BalanceOf returns a's balance in kitty id, in ugnot: positive if a is
// owed, negative if a owes. 0 for a non-member or an unknown kitty.
func BalanceOf(id int, a address) int64 {
	k := getKitty(id)
	if k == nil {
		return 0
	}
	return k.balance(normAddr(string(a)))
}

// NextPayment returns the first payment a should make on kitty id's
// "who pays whom" plan (the one the kitty page shows): to whom and how many
// ugnot. Zero values if a owes nothing or the kitty does not exist.
func NextPayment(id int, a address) (to address, amount int64) {
	k := getKitty(id)
	if k == nil {
		return
	}
	from := string(normAddr(string(a)))
	for _, t := range k.transfers() {
		if t.From == from {
			return address(t.To), t.Amount
		}
	}
	return
}

// PlanFor returns one member's part of the "who pays whom" plan as
// "from>to:ugnot" items: what they pay, then what they receive.
func PlanFor(id int, a address) string {
	k := mustGet(id)
	pay, receive := settle.PlanFor(k.transfers(), string(normAddr(string(a))))
	parts := []string{}
	for _, t := range append(pay, receive...) {
		parts = append(parts, t.From+">"+t.To+":"+strconv.FormatInt(t.Amount, 10))
	}
	return strings.Join(parts, ",")
}

// maxDebts bounds DebtsOf: the number of kitties it works out a plan for.
const maxDebts = 20

// DebtsOf lists what a owes across its open kitties, newest kitty first,
// following each kitty's "who pays whom" plan: "id>to:amount" items,
// comma-separated, amounts in ugnot (the unit x 1e6). It looks at a's newest
// userScan kitties and covers the newest maxDebts of them where a owes
// something.
func DebtsOf(a address) string {
	a = normAddr(string(a))
	ids, _ := newestKitties(a)
	parts := []string{}
	n := 0
	for i := len(ids) - 1; i >= 0 && n < maxDebts; i-- {
		k := getKitty(ids[i])
		if k == nil || k.Closed || k.balance(a) >= 0 {
			continue
		}
		n++
		for _, t := range k.transfers() {
			if t.From == string(a) {
				parts = append(parts, strconv.Itoa(k.ID)+">"+t.To+":"+strconv.FormatInt(t.Amount, 10))
			}
		}
	}
	return strings.Join(parts, ",")
}

// KittiesOf returns the IDs of the kitties a is a member of, oldest first.
// The slice is a copy.
func KittiesOf(a address) []int {
	v := byMember.Get(string(normAddr(string(a))))
	if v == nil {
		return []int{}
	}
	ids := v.([]int)
	out := make([]int, len(ids))
	copy(out, ids)
	return out
}

// Summary returns one line of space-separated key=value fields, name last
// and quoted (Go syntax), or "" for an unknown kitty:
//
//	id=1 status=open members=4 events=3 spent=140500000 unit=GNOT open=3 payments=2 name="Friday night out"
//
// open counts members who are not square; payments is the length of the
// "who pays whom" plan; spent is in ugnot (the unit x 1e6).
func Summary(id int) string {
	k := getKitty(id)
	if k == nil {
		return ""
	}
	status := "open"
	if k.Closed {
		status = "closed"
	}
	return "id=" + strconv.Itoa(id) + " status=" + status + " members=" + strconv.Itoa(len(k.active())) +
		" events=" + strconv.Itoa(k.count) + " spent=" + strconv.FormatInt(k.spent, 10) +
		" unit=" + k.unit() + " open=" + strconv.Itoa(k.openCount()) +
		" payments=" + strconv.Itoa(len(k.transfers())) + " name=" + strconv.Quote(k.Name)
}

// TagTotals returns spending per #tag as "tag:ugnot" pairs, largest first;
// untagged spending is "-".
func TagTotals(id int) string {
	k := mustGet(id)
	parts := []string{}
	for _, t := range k.stats().Tags {
		name := t.Tag
		if name == "" {
			name = "-"
		}
		parts = append(parts, name+":"+strconv.FormatInt(t.Amount, 10))
	}
	return strings.Join(parts, ",")
}

// ExpensesOf returns the IDs of the newest non-voided expenses a paid (or
// helped pay), newest first, at most max (1 to 100).
func ExpensesOf(id int, a address, max int) []int {
	k := mustGet(id)
	a = normAddr(string(a))
	if max < 1 || max > pageRows {
		max = pageRows
	}
	out := []int{}
	k.eachEvent(true, func(e *Event) bool {
		if e.Kind == KindExpense && k.voidOf(e.ID) == 0 && paidBy(e, a) > 0 {
			out = append(out, e.ID)
		}
		return len(out) < max
	})
	return out
}

// Presets returns the saved splits as "name=split" items, separated by
// ';' (splits contain commas), sorted by name.
func Presets(id int) string {
	k := mustGet(id)
	parts := []string{}
	k.presets.Iterate("", "", func(n string, v any) bool {
		parts = append(parts, n+"="+v.(string))
		return false
	})
	return strings.Join(parts, ";")
}

// Recurring returns the recurring expenses as "event:days:next" items
// (next is unix seconds), by event ID.
func Recurring(id int) string {
	k := mustGet(id)
	parts := []string{}
	k.recurring.Iterate("", "", func(_ string, v any) bool {
		s := v.(*schedule)
		parts = append(parts, strconv.Itoa(s.Event)+":"+strconv.Itoa(s.Days)+":"+strconv.FormatInt(s.Next, 10))
		return false
	})
	return strings.Join(parts, ",")
}

// Settings returns a kitty's settings as one JSON object.
func Settings(id int) string {
	k := mustGet(id)
	admins := []string{}
	for _, a := range k.Admins {
		admins = append(admins, jsonStr(string(a)))
	}
	return "{\"id\":" + strconv.Itoa(k.ID) +
		",\"name\":" + jsonStr(k.Name) +
		",\"description\":" + jsonStr(k.Desc) +
		",\"creator\":" + jsonStr(string(k.Creator)) +
		",\"admins\":[" + strings.Join(admins, ",") + "]" +
		",\"unit\":" + jsonStr(k.unit()) +
		",\"budget\":" + strconv.FormatInt(k.Budget, 10) +
		",\"due\":" + strconv.FormatInt(k.Due, 10) +
		",\"maxExpense\":" + strconv.FormatInt(k.MaxExpense, 10) +
		",\"voidHours\":" + strconv.Itoa(k.voidHours()) +
		",\"openJoin\":" + strconv.FormatBool(k.OpenJoin) +
		",\"hidden\":" + strconv.FormatBool(k.Hidden) +
		",\"closed\":" + strconv.FormatBool(k.Closed) + "}"
}

// EventsSince returns up to max (1-100, else 100) events of kitty id with an
// ID above after, oldest first, one per line, fields separated by spaces:
//
//	<id> <kind> <unix> <author> <payer> <to> <amount> <target> <paid> <shares> <note>
//
// kind is the EventKind number; amount is in ugnot (the unit x 1e6); paid and
// shares are "addr:amount;addr:amount" lists (expenses only); an empty field
// is "-"; note is quoted (Go syntax), "field=value" for settings. Poll with
// after set to the last ID seen.
func EventsSince(id int, after int, max int) string {
	k := getKitty(id)
	if k == nil || after >= k.count {
		return ""
	}
	if after < 0 {
		after = 0
	}
	if max < 1 || max > 100 {
		max = 100
	}
	lines := []string{}
	k.events.Iterate(key(after+1), "", func(_ string, v any) bool {
		e := v.(*Event)
		note := e.Note
		if e.Field != "" {
			note = e.Field + "=" + note
		}
		paid, shares := "-", "-"
		if e.Kind == KindExpense {
			paid, shares = shareList(e.Payers()), shareList(e.Shares())
		}
		lines = append(lines, strconv.Itoa(e.ID)+" "+strconv.Itoa(int(e.Kind))+" "+strconv.FormatInt(e.Unix, 10)+" "+
			dash(string(e.Author))+" "+dash(string(e.Payer))+" "+dash(string(e.To))+" "+strconv.FormatInt(e.Amount, 10)+" "+
			strconv.Itoa(e.Target)+" "+paid+" "+shares+" "+strconv.Quote(note))
		return len(lines) >= max
	})
	return strings.Join(lines, "\n")
}

func shareList(ss []Share) string {
	parts := make([]string, len(ss))
	for i, s := range ss {
		parts[i] = string(s.Member) + ":" + strconv.FormatInt(s.Amount, 10)
	}
	return strings.Join(parts, ";")
}

func dash(s string) string {
	if s == "" {
		return "-"
	}
	return s
}

// EventJSON returns event n of a kitty as one JSON object, or "null" if
// there is no such event.
func EventJSON(id int, n int) string {
	k := mustGet(id)
	e := k.event(n)
	if e == nil {
		return "null"
	}
	return k.eventJSON(e)
}

// eventJSON is one event as JSON with stable field names.
func (k *Kitty) eventJSON(e *Event) string {
	var b strings.Builder
	b.WriteString(`{"id": ` + strconv.Itoa(e.ID) + `, "kind": ` + jsonStr(e.Kind.String()) + `, "kindCode": ` + strconv.Itoa(int(e.Kind)) +
		`, "author": "` + string(e.Author) + `", "height": ` + strconv.FormatInt(e.Height, 10) +
		`, "time": ` + strconv.FormatInt(e.Unix, 10) + `, "note": ` + jsonStr(e.Note) +
		`, "voidedBy": ` + strconv.Itoa(k.voidOf(e.ID)))
	if e.Kind.moves() {
		b.WriteString(`, "payer": "` + string(e.Payer) + `", "amount": ` + strconv.FormatInt(e.Amount, 10))
	}
	if e.To != "" {
		b.WriteString(`, "to": "` + string(e.To) + `"`)
	}
	if e.Target != 0 {
		b.WriteString(`, "target": ` + strconv.Itoa(e.Target))
	}
	if e.Field != "" {
		b.WriteString(`, "field": ` + jsonStr(e.Field))
	}
	if e.Kind == KindExpense {
		b.WriteString(`, "payers": ` + sharesJSON(e.Payers()) + `, "shares": ` + sharesJSON(e.Shares()))
	}
	if e.Refund != 0 {
		b.WriteString(`, "refund": ` + strconv.FormatInt(e.Refund, 10))
	}
	if e.Ref != 0 {
		b.WriteString(`, "ref": ` + strconv.Itoa(e.Ref))
	}
	b.WriteString("}")
	return b.String()
}

// sharesJSON is a list of member amounts as a JSON array.
func sharesJSON(ss []Share) string {
	parts := make([]string, len(ss))
	for i, s := range ss {
		parts[i] = `{"member": "` + string(s.Member) + `", "amount": ` + strconv.FormatInt(s.Amount, 10) + `}`
	}
	return "[" + strings.Join(parts, ", ") + "]"
}

// Badge returns kitty id's status badge as markdown (a small SVG image
// linked to the kitty), for other realms' Render. "" for an unknown kitty.
func Badge(id int) string {
	k := getKitty(id)
	if k == nil {
		return ""
	}
	return k.badge()
}

// GlobalStats returns totals across all kitties: kitties opened, non-voided
// expenses, ugnot spent in GNOT kitties and ugnot settled through the realm.
func GlobalStats() (kitties, expenses int, spent, settled int64) {
	return lastID, totalExpenses, totalSpent, totalSent
}

// Search returns the IDs of listed kitties whose name contains q (case
// ignored), newest first, at most max (1 to 50).
func Search(q string, max int) []int {
	q = strings.ToLower(strings.TrimSpace(q))
	if max < 1 || max > listPageSize {
		max = listPageSize
	}
	out := []int{}
	if q == "" {
		return out
	}
	for id := lastID; id >= 1 && id > lastID-scanKitties && len(out) < max; id-- {
		k := getKitty(id)
		if k != nil && !k.Hidden && strings.Contains(strings.ToLower(k.Name), q) {
			out = append(out, id)
		}
	}
	return out
}

// jsonStr quotes s as a JSON string. Backticks are escaped too, so the
// text cannot close the markdown code block around it.
func jsonStr(s string) string {
	const hex = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		switch c := s[i]; {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c < 0x20 || c == '`':
			b.WriteString(`\u00`)
			b.WriteByte(hex[c>>4])
			b.WriteByte(hex[c&15])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

package kitty

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// The creator and admins can change a kitty's settings while it is open;
// only the creator can hand over the creator role, name admins or set the
// void window. Each change is logged as a KindSetting event (Field names the
// setting, Note holds the new value) and emits SettingChanged.

const (
	MaxDescLen    = 280
	MaxUnitLen    = 10
	MaxPresets    = 20
	maxPresetName = 20

	MinVoidHours   = 24  // a sharer always gets a day to undo a wrong charge
	MaxVoidHours   = 720 // 30 days
	defaultVoidHrs = 72
)

// Rename renames a kitty.
func Rename(cur realm, id int, name string) {
	k, by := manageCall(cur, id, false)
	name, err := cleanText(name, MaxNameLen)
	check(err)
	if name == "" {
		fail("name is required")
	}
	k.Name = name
	k.setting(by, "name", name, "")
}

// SetDescription sets the line shown under the title (up to 280 bytes, empty
// clears it).
func SetDescription(cur realm, id int, text string) {
	k, by := manageCall(cur, id, false)
	text, err := cleanText(text, MaxDescLen)
	check(err)
	k.Desc = text
	k.setting(by, "description", text, "")
}

// SetBudget sets how much the group plans to spend, in the kitty's unit
// ("500"; "0" or empty clears it). The page shows spending against it.
func SetBudget(cur realm, id int, amount string) {
	k, by := manageCall(cur, id, false)
	var n int64
	v := ""
	if a := strings.TrimSpace(amount); a != "" && a != "0" {
		var err error
		n, err = parseAmount(a)
		check(err)
		v = gnot(n)
	}
	k.Budget = n
	k.setting(by, "budget", v, "")
}

// SetDueDate sets the settle-by date, "2026-12-20" (UTC; empty clears it).
// Payment cards then show the days left, or "overdue".
func SetDueDate(cur realm, id int, date string) {
	k, by := manageCall(cur, id, false)
	date = strings.TrimSpace(date)
	var due int64
	if date != "" {
		t, err := time.Parse("2006-01-02", date)
		if err != nil {
			fail("invalid date %q: use YYYY-MM-DD, e.g. 2026-12-20", date)
		}
		if due = t.Unix(); due < today() {
			fail("%s is in the past", date)
		}
	}
	k.Due = due
	k.setting(by, "due", date, "")
}

// SetUnit sets what the kitty counts in: "EUR", "TRY", "points" (1-10
// letters or digits; "GNOT" or empty is the default). A kitty in another
// unit cannot Settle in GNOT: payments are recorded with RecordPayment. The
// unit is fixed once the first expense is logged.
func SetUnit(cur realm, id int, label string) {
	k, by := manageCall(cur, id, false)
	if k.money > 0 {
		fail("the unit is fixed once money is logged; open a new kitty")
	}
	label = strings.TrimSpace(label)
	if strings.ToUpper(label) == "GNOT" {
		label = ""
	}
	if len(label) > MaxUnitLen || !alnum(label) {
		fail("invalid unit %q: use 1-%d letters or digits, like EUR", label, MaxUnitLen)
	}
	k.Unit = label
	k.setting(by, "unit", k.unit(), "")
}

// SetMaxExpense caps a single expense ("200"; "0" or empty removes the cap).
// Larger expenses, corrections and repeats are refused, which guards
// against a typo like 840 for 84.
func SetMaxExpense(cur realm, id int, amount string) {
	k, by := manageCall(cur, id, false)
	var n int64
	v := ""
	if a := strings.TrimSpace(amount); a != "" && a != "0" {
		var err error
		n, err = parseAmount(a)
		check(err)
		v = gnot(n)
	}
	k.MaxExpense = n
	k.setting(by, "maxexpense", v, "")
}

// SetHidden leaves the kitty out of (on) or puts it back in (off) the home
// page's list and the name search. Its page and data stay public: this is
// tidiness, not privacy.
func SetHidden(cur realm, id int, on bool) {
	k, by := manageCall(cur, id, false)
	if k.Hidden == on {
		fail("hidden is already %s", onOff(on))
	}
	k.Hidden = on
	k.setting(by, "hidden", onOff(on), "")
}

// SetOpenJoin turns open join on or off: when on, RequestJoin adds the
// caller at once, without approval.
func SetOpenJoin(cur realm, id int, on bool) {
	k, by := manageCall(cur, id, false)
	if k.OpenJoin == on {
		fail("open join is already %s", onOff(on))
	}
	k.OpenJoin = on
	k.setting(by, "openjoin", onOff(on), "")
}

// SetWeight sets a member's default weight in "all" splits, 1 to MaxWeight
// (a couple sharing a room counts 2). Splits that name people keep their
// own weights.
func SetWeight(cur realm, id int, member string, weight int) {
	k, by := manageCall(cur, id, false)
	a := k.resolve(member)
	if weight < 1 || weight > MaxWeight {
		fail("invalid weight %d: use a whole number from 1 to %d", weight, MaxWeight)
	}
	m := k.member(a)
	m.Weight = int64(weight)
	if weight == 1 {
		m.Weight = 0
	}
	k.setting(by, "weight", strconv.Itoa(weight), a)
}

// SavePreset saves a split under a name, so "@name" can stand for it in
// any splitAmong ("flat" = "ada*2,bo,cy"). Any splitAmong form works except
// another preset. An empty split deletes the preset. Creator and admins.
func SavePreset(cur realm, id int, name, split string) {
	k, by := manageCall(cur, id, false)
	name = strings.ToLower(strings.TrimPrefix(strings.TrimSpace(name), "@"))
	if !validPresetName(name) {
		fail("invalid preset name %q: use 1-%d letters, digits, - and _", name, maxPresetName)
	}
	split = strings.TrimSpace(split)
	if strings.ContainsAny(split, "\r\n\t") {
		fail("a split is one line: separate the members with commas")
	}
	if split == "" {
		if !k.presets.Has(name) {
			fail("there is no preset @%s", name)
		}
		k.presets.Remove(name)
		k.setting(by, "preset", "@"+name+"=", "")
		return
	}
	if strings.Contains(split, "@") {
		fail("a preset cannot use another preset")
	}
	if len(split) > MaxItemLen {
		fail("the split is longer than %d bytes", MaxItemLen)
	}
	// Abort if the split is not valid now. Fixed amounts ("ada:10,bo:2.5")
	// are checked against their own sum, other forms against 1 GNOT.
	total := int64(1_000_000)
	if strings.Contains(split, ":") && !strings.Contains(split, "%") {
		total = 0
		for _, s := range k.parseList(split, "member") {
			total += s.Amount
		}
	}
	k.parseSplit(total, split)
	if !k.presets.Has(name) && k.presets.Size() >= MaxPresets {
		fail("at most %d presets per kitty", MaxPresets)
	}
	k.presets.Set(name, split)
	k.setting(by, "preset", "@"+name+"="+split, "")
}

// SetVoidWindow sets how long expenses and payments can be voided or
// corrected, 24 to 720 hours (the default is 72). Creator only. It applies to
// every event, old ones included, so it can only be shortened before any
// money moves: otherwise shortening it could make a charge someone was still
// allowed to undo final.
func SetVoidWindow(cur realm, id int, hours int) {
	k, by := manageCall(cur, id, true)
	if hours < MinVoidHours || hours > MaxVoidHours {
		fail("the void window must be %d to %d hours", MinVoidHours, MaxVoidHours)
	}
	if hours < k.voidHours() && k.money > 0 {
		fail("the void window can only be made longer once money has been logged (it is %d hours)", k.voidHours())
	}
	k.VoidHours = hours
	k.setting(by, "voidwindow", strconv.Itoa(hours)+"h", "")
}

// SetAdmin makes a member an admin (on) or not (creator only). Admins can
// add, approve and decline members and change most settings.
func SetAdmin(cur realm, id int, member string, on bool) {
	k, by := manageCall(cur, id, true)
	a := k.resolve(member)
	if a == by {
		fail("the creator can already do everything")
	}
	if k.isAdmin(a) == on {
		fail("nothing to change: %s is %s", k.label(a), onOff(on))
	}
	if on && k.member(a).Invited {
		fail("%s has not confirmed their membership yet (Confirm)", k.label(a))
	}
	if on {
		k.Admins = append(k.Admins, a)
	} else {
		k.dropAdmin(a)
	}
	k.setting(by, "admin", onOff(on), a)
}

// TransferCreator hands the creator role to another member (creator only).
func TransferCreator(cur realm, id int, to string) {
	k, by := manageCall(cur, id, true)
	a := k.resolve(to)
	if a == by {
		fail("you are already the creator")
	}
	if k.member(a).Invited {
		fail("%s has not confirmed their membership yet (Confirm)", k.label(a))
	}
	k.dropAdmin(a)
	k.Creator = a
	k.setting(by, "creator", "", a)
}

// manageCall is the start of a settings call: no coins, an open kitty, the
// creator (or an admin unless creatorOnly) as caller.
func manageCall(cur realm, id int, creatorOnly bool) (*Kitty, address) {
	noSend()
	k := mustGet(id)
	k.mustBeOpen()
	a := cur.Previous().Address()
	if creatorOnly {
		k.mustBeCreator(a)
		return k, a
	}
	return k, k.mustManage(a)
}

func (k *Kitty) setting(by address, field, val string, who address) {
	e := k.append(&Event{Kind: KindSetting, Author: by, Field: field, Note: val, To: who})
	chain.Emit("SettingChanged", "id", strconv.Itoa(k.ID), "event", strconv.Itoa(e.ID),
		"field", field, "value", val, "member", string(who), "author", string(by))
}

func (k *Kitty) isAdmin(a address) bool {
	for _, x := range k.Admins {
		if x == a {
			return true
		}
	}
	return false
}

func (k *Kitty) dropAdmin(a address) {
	out := []address{}
	for _, x := range k.Admins {
		if x != a {
			out = append(out, x)
		}
	}
	k.Admins = out
}

// unit is the label amounts are shown with: "GNOT" unless SetUnit chose one.
func (k *Kitty) unit() string {
	if k.Unit == "" {
		return "GNOT"
	}
	return k.Unit
}

func (k *Kitty) voidHours() int {
	if k.VoidHours < 1 {
		return defaultVoidHrs
	}
	return k.VoidHours
}

func (k *Kitty) voidWindow() time.Duration {
	return time.Duration(k.voidHours()) * time.Hour
}

// expandPreset turns "@name" into the saved split, or returns spec as is.
func (k *Kitty) expandPreset(spec string) string {
	s := strings.TrimSpace(spec)
	if !strings.HasPrefix(s, "@") {
		return spec
	}
	name := strings.ToLower(s[1:])
	v := k.presets.Get(name)
	if v == nil {
		fail("there is no preset @%s in kitty %d (SavePreset)", name, k.ID)
	}
	return v.(string)
}

func validPresetName(s string) bool {
	if s == "" || len(s) > maxPresetName {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
			return false
		}
	}
	return true
}

func onOff(on bool) string {
	if on {
		return "on"
	}
	return "off"
}

func alnum(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) {
			return false
		}
	}
	return true
}

// today is the start of the current UTC day, unix seconds.
func today() int64 {
	return time.Now().Unix() / 86400 * 86400
}

// settingText describes a KindSetting event; its Note column shows the value.
func (k *Kitty) settingText(e *Event) string {
	by := k.label(e.Author)
	// "preset" and "recurring" notes are "name=value"; an empty value means
	// it was removed.
	name, value := e.Note, ""
	if i := strings.IndexByte(e.Note, '='); i >= 0 {
		name, value = e.Note[:i], e.Note[i+1:]
	}
	switch e.Field {
	case "creator":
		return by + " handed the creator role to " + k.label(e.To)
	case "admin":
		if e.Note == "on" {
			return by + " made " + k.label(e.To) + " an admin"
		}
		return by + " removed " + k.label(e.To) + " as admin"
	case "openjoin":
		return by + " turned open join " + e.Note
	case "hidden":
		if e.Note == "on" {
			return by + " hid the kitty from the lists"
		}
		return by + " listed the kitty again"
	case "weight":
		return by + " set " + k.label(e.To) + "'s weight to " + e.Note
	case "maxexpense":
		if e.Note == "" {
			return by + " removed the expense cap"
		}
		return by + " capped expenses"
	case "voidwindow":
		return by + " set the void window"
	case "preset":
		if value == "" {
			return by + " deleted the split " + name
		}
		return by + " saved the split " + name
	case "recurring":
		if value == "" {
			return by + " stopped repeating " + name
		}
		return "🔁 " + by + " set " + name + " to repeat every " + value + " days"
	}
	f := e.Field
	if f == "due" {
		f = "settle-by date"
	}
	if e.Note == "" {
		return by + " cleared the " + f
	}
	return by + " set the " + f
}

// dueText is "settle by 20 Dec 2026 · 8 days left" (or "overdue").
func (k *Kitty) dueText() string {
	s := "settle by " + time.Unix(k.Due, 0).UTC().Format("2 Jan 2006") + " · "
	switch d := (k.Due - today()) / 86400; {
	case d < 0:
		return s + "**overdue**"
	case d == 0:
		return s + "due today"
	case d == 1:
		return s + "1 day left"
	default:
		return s + strconv.FormatInt(d, 10) + " days left"
	}
}

// budgetBlock shows spending against the budget: a bar, and an alert from
// 80% on.
func (k *Kitty) budgetBlock() string {
	if k.Budget == 0 {
		return ""
	}
	u := " " + k.unit()
	spent, bud := k.spent, k.Budget
	pct := strconv.FormatInt(ratio(spent, bud), 10) + "%"
	near := spent*5 >= bud*4 // spent < 1e18, bud <= 1e15: no overflow
	color := colorBar
	if spent > bud {
		color = "#e03131"
	} else if near {
		color = "#f59f00"
	}
	svg := svgOpen(chartWidth, 28) + rect(0, 4, chartWidth-70, 20, "#e9ecef") +
		rect(0, 4, barWidth(spent, bud, chartWidth-70), 20, color) +
		text(chartWidth-8, 19, pct, colorText, "end") + "</svg>"
	s := "**Budget:** " + gnotShort(spent) + " of " + gnotShort(bud) + u + " spent\n\n" + image("Budget", svg) + "\n\n"
	switch {
	case spent > bud:
		s += "> [!CAUTION] Over budget\n> " + gnotShort(spent-bud) + u + " over the " + gnotShort(bud) + u + " budget.\n\n"
	case near:
		s += "> [!WARNING] Budget almost spent\n> " + pct + " used, " + gnotShort(bud-spent) + u + " left.\n\n"
	}
	return s
}

// joinHint describes the join form: approval needed or not.
func (k *Kitty) joinHint() string {
	if k.OpenJoin {
		return "Open join: you are added at once"
	}
	return "Ask " + k.label(k.Creator) + " to add you"
}

// settingsLinks are the Manage section's settings links.
func (k *Kitty) settingsLinks() string {
	id := strconv.Itoa(k.ID)
	s := "- [Rename](" + helpLink("Rename", "id", id, "name", k.Name) + ") · [description](" +
		helpLink("SetDescription", "id", id, "text", k.Desc) + ") · [budget](" +
		helpLink("SetBudget", "id", id, "amount", "") + ") · [settle-by date](" +
		helpLink("SetDueDate", "id", id, "date", "") + ")"
	if k.money == 0 {
		s += " · [unit](" + helpLink("SetUnit", "id", id, "label", "EUR") + ")"
	}
	s += " · [open join " + onOff(!k.OpenJoin) + "](" + helpLink("SetOpenJoin", "id", id, "on", strconv.FormatBool(!k.OpenJoin)) +
		") (creator, admins)\n"
	s += "- [Expense cap](" +
		helpLink("SetMaxExpense", "id", id, "amount", "") + ") · [default weight](" +
		helpLink("SetWeight", "id", id, "member", "", "weight", "2") + ") · [save a split](" +
		helpLink("SavePreset", "id", id, "name", "", "split", "") + ") · [" +
		map[bool]string{true: "list again", false: "hide from lists"}[k.Hidden] + "](" +
		helpLink("SetHidden", "id", id, "on", strconv.FormatBool(!k.Hidden)) + ") (creator, admins)\n"
	s += "- [Repeat an expense](" + helpLink("SetRecurring", "id", id, "eventID", "", "days", "30") +
		") (whoever logged it, creator, admins) · [void window](" +
		helpLink("SetVoidWindow", "id", id, "hours", strconv.Itoa(k.voidHours())) + ") (creator)\n"
	s += "- [Make someone admin](" + helpLink("SetAdmin", "id", id, "member", "", "on", "true") + ") · [hand over the creator role](" +
		helpLink("TransferCreator", "id", id, "to", "") + ") (creator)\n"
	return s
}

// renderSettings shows every setting's current value.
func renderSettings(k *Kitty) string {
	var b strings.Builder
	u := k.unit()
	or := func(s, none string) string {
		if s == "" {
			return none
		}
		return md(s)
	}
	amt := func(n int64) string {
		if n == 0 {
			return "none"
		}
		return gnot(n) + " " + u
	}
	admins := []string{}
	for _, a := range k.Admins {
		admins = append(admins, k.label(a))
	}
	due := "none"
	if k.Due != 0 {
		due = time.Unix(k.Due, 0).UTC().Format("2006-01-02")
	}
	b.WriteString(k.head("settings"))
	b.WriteString("| Setting | Value |\n|---|---|\n")
	rows := [][2]string{
		{"Name", md(k.Name)}, {"Description", or(k.Desc, "none")},
		{"Unit", u}, {"Creator", k.label(k.Creator)},
		{"Admins", or(strings.Join(admins, ", "), "none")}, {"Open join", onOff(k.OpenJoin)},
		{"Hidden from lists", onOff(k.Hidden)}, {"Budget", amt(k.Budget)}, {"Expense cap", amt(k.MaxExpense)},
		{"Settle-by date", due}, {"Void window", strconv.Itoa(k.voidHours()) + " hours"},
		{"Status", k.status()},
	}
	for _, r := range rows {
		b.WriteString("| " + r[0] + " | " + r[1] + " |\n")
	}
	weights := []string{}
	for _, m := range k.active() {
		if m.weight() != 1 {
			weights = append(weights, k.label(m.Addr)+" ×"+strconv.FormatInt(m.weight(), 10))
		}
	}
	if len(weights) > 0 {
		b.WriteString("\n**Default weights:** " + strings.Join(weights, ", ") + "\n")
	}
	if !k.Closed {
		b.WriteString("\n## Change\n\n" + k.settingsLinks())
	}
	return b.String()
}

func renderPresets(k *Kitty) string {
	var b strings.Builder
	b.WriteString(k.head("saved splits"))
	id := strconv.Itoa(k.ID)
	if k.presets.Size() == 0 {
		b.WriteString("No saved splits yet. Save one (creator, admins), then write `@name` as the split.\n\n")
	} else {
		b.WriteString("| Name | Split | |\n|---|---|---|\n")
		k.presets.Iterate("", "", func(n string, v any) bool {
			b.WriteString("| `@" + n + "` | `" + strings.ReplaceAll(v.(string), "`", "'") + "` | [use it](" +
				helpLink("AddExpense", "id", id, "amount", "", "payer", "me", "splitAmong", "@"+n, "note", "") + ") |\n")
			return false
		})
		b.WriteString("\n")
	}
	b.WriteString("[Save a split](" + helpLink("SavePreset", "id", id, "name", "flat", "split", "all") + ") (creator, admins)\n")
	return b.String()
}

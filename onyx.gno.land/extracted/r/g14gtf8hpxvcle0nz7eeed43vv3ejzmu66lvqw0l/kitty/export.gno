package kitty

import (
	"strconv"
	"strings"
	"unicode/utf8"
)

// csvPageSize keeps one CSV page well inside the query gas limit.
const csvPageSize = 100

// renderCSV prints the log as CSV inside a code block, oldest first, ready to
// paste into a spreadsheet. Amounts are in ugnot so nothing is rounded.
func renderCSV(k *Kitty, page int) string {
	var b strings.Builder
	id := strconv.Itoa(k.ID)
	pages := (k.count + csvPageSize - 1) / csvPageSize
	if pages == 0 {
		pages = 1
	}
	if page > pages {
		return notFound()
	}
	b.WriteString("# " + md(k.Name) + " — CSV\n\n")
	b.WriteString("[Back to the kitty](" + realmLink(id) + ")\n\n")
	b.WriteString("Copy into a spreadsheet. Amounts are in ugnot (1 GNOT = 1,000,000 ugnot). `shares` (and `payer`, when several people paid) list `member:amount` pairs.")
	if pages > 1 {
		last := page * csvPageSize
		if last > k.count {
			last = k.count
		}
		b.WriteString(" Events " + strconv.Itoa((page-1)*csvPageSize+1) + "–" + strconv.Itoa(last) +
			" of " + strconv.Itoa(k.count) + "; later pages leave out the header row, so they paste straight below.")
	}
	b.WriteString("\n\n```csv\n")
	if page == 1 {
		b.WriteString("event,time_utc,block,kind,logged_by,payer,to,amount_ugnot,shares,note,voided_by\n")
	}
	names := map[address]string{}
	name := func(a address) string {
		if n, ok := names[a]; ok {
			return n
		}
		n := k.argName(a)
		names[a] = n
		return n
	}
	k.events.Iterate(key((page-1)*csvPageSize+1), key(page*csvPageSize+1), func(_ string, v any) bool {
		e := v.(*Event)
		shares := []string{}
		for _, s := range e.Shares() {
			shares = append(shares, name(s.Member)+":"+strconv.FormatInt(s.Amount, 10))
		}
		payer, to := "", ""
		if len(e.PaidBy) > 0 {
			payer = k.pairs(e.Payers(), true)
		} else if e.Payer != "" {
			payer = name(e.Payer)
		}
		if e.To != "" {
			to = name(e.To)
		}
		amount := ""
		if e.Amount != 0 {
			amount = strconv.FormatInt(e.Amount, 10)
		}
		note := e.Note
		if e.Items != "" {
			note += " [" + e.Items + "]"
		}
		if e.Kind == KindVoid {
			note = "voids #" + strconv.Itoa(e.Target) + ": " + note
		} else if e.Target != 0 {
			note = "on #" + strconv.Itoa(e.Target) + ": " + note
		} else if e.Field != "" {
			note = e.Field + "=" + note
		}
		voided := ""
		if v := k.voidOf(e.ID); v != 0 {
			voided = strconv.Itoa(v)
		}
		// Only the note is free text. The other columns are numbers, fixed
		// words, or validated nicknames and addresses (shares add digits,
		// ':' and spaces), so they never need quoting and are written raw.
		b.WriteString(strconv.Itoa(e.ID) + "," + e.When().Format("2006-01-02 15:04:05") + "," +
			strconv.FormatInt(e.Height, 10) + "," + e.Kind.String() + "," + name(e.Author) + "," +
			payer + "," + to + "," + amount + "," + strings.Join(shares, " ") + "," +
			csvField(note) + "," + voided + "\n")
		return false
	})
	b.WriteString("```\n")
	if pages > 1 {
		b.WriteString("\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(pages))
		if page > 1 {
			b.WriteString(" · [earlier](" + realmLink(id+"/csv/"+strconv.Itoa(page-1)) + ")")
		}
		if page < pages {
			b.WriteString(" · [later](" + realmLink(id+"/csv/"+strconv.Itoa(page+1)) + ")")
		}
		b.WriteString("\n")
	}
	return b.String()
}

// csvField makes a free-text cell safe to paste into a spreadsheet.
// Backticks in notes are replaced with ' so they cannot end the csv fence.
// A cell starting with = + - @ tab or CR would run as a formula in Excel or
// Google Sheets, so it gets a leading ' (shown as text, not computed).
func csvField(s string) string {
	s = strings.ReplaceAll(s, "`", "'")
	if s != "" && strings.IndexByte("=+-@\t\r", s[0]) >= 0 {
		s = "'" + s
	}
	if strings.ContainsAny(s, ",\"\n\r") {
		return `"` + strings.ReplaceAll(s, `"`, `""`) + `"`
	}
	return s
}

// renderJSON prints balances, plan and members as JSON. Field names are
// stable; amounts are integers in ugnot (the unit x 1e6 for other units).
func renderJSON(k *Kitty) string {
	var b strings.Builder
	b.WriteString(k.head("JSON") + "Amounts are integers in ugnot (millionths of the unit). The plan is the page's \"who pays whom\".\n\n```json\n")
	unit := k.unit()
	b.WriteString(`{"id": ` + strconv.Itoa(k.ID) + `, "name": ` + jsonStr(k.Name) + `, "creator": "` + string(k.Creator) +
		`", "closed": ` + strconv.FormatBool(k.Closed) + `, "unit": ` + jsonStr(unit) +
		`, "spent": ` + strconv.FormatInt(k.spent, 10) + `, "events": ` + strconv.Itoa(k.count) + ",\n \"members\": [")
	for i, m := range k.Members {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("\n  {\"address\": \"" + string(m.Addr) + "\", \"nickname\": " + jsonStr(m.Nickname) +
			", \"balance\": " + strconv.FormatInt(m.Net, 10) + ", \"left\": " + strconv.FormatBool(m.Left) + "}")
	}
	b.WriteString("\n ],\n \"plan\": [")
	for i, t := range k.transfers() {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("\n  {\"from\": \"" + t.From + "\", \"to\": \"" + t.To + "\", \"amount\": " + strconv.FormatInt(t.Amount, 10) + "}")
	}
	b.WriteString("\n ]\n}\n```\n")
	return b.String()
}

func renderBadge(k *Kitty) string {
	bd := k.badge()
	return k.head("badge") + bd + "\n\nPaste this markdown into a realm page or a gnoweb post (it is a snapshot of now):\n\n```markdown\n" +
		bd + "\n```\n\nFor a badge that stays current, call `kitty.Badge(" + strconv.Itoa(k.ID) + ")` from your realm's Render.\n"
}

// badge is a small SVG status image of k, linked to its page.
func (k *Kitty) badge() string {
	status, color := "closed", colorText
	if !k.Closed {
		switch n := len(k.transfers()); n {
		case 0:
			status, color = "all square", colorOwed
		case 1:
			status, color = "1 payment left", colorOwes
		default:
			status, color = strconv.Itoa(n)+" payments left", colorOwes
		}
	}
	name := k.Name
	if utf8.RuneCountInString(name) > 24 {
		name = string([]rune(name)[:23]) + "…"
	}
	lw := 8*utf8.RuneCountInString(name) + 16
	rw := 8*len(status) + 16
	svg := svgOpen(lw+rw, 22) + rect(0, 0, lw+rw, 22, "#555") + rect(lw, 0, rw, 22, color) +
		text(lw/2, 15, name, "#fff", "middle") + text(lw+rw/2, 15, status, "#fff", "middle") + "</svg>"
	alt := "Kitty " + strconv.Itoa(k.ID) + ": " + status
	return "[" + image(alt, svg) + "](" + realmLink(strconv.Itoa(k.ID)) + ")"
}

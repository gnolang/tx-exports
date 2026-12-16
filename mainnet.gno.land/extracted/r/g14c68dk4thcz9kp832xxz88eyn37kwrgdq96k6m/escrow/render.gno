package escrow

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"

	"gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet"
)

const self = "/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/escrow"

// ---------------------------------------------------------------- JSON

// StatsJSON returns the public counters.
func StatsJSON() string {
	return "{" + jint("escrows", int64(stats.Escrows)) + "," + jint("locked", stats.Locked) + "," +
		jint("released", int64(stats.Released)) + "," + jint("paid", stats.Paid) + "," +
		jint("refunded", int64(stats.Refunded)) + "}"
}

// EscrowJSON returns one escrow, or "null".
func EscrowJSON(id uint64) string {
	e := getEscrow(id)
	if e == nil {
		return "null"
	}
	return escrowJSON(e)
}

// EscrowsJSON returns the escrows an address funded or is paid by, newest first (at most 100 of each).
func EscrowsJSON(addr address) string {
	prefix := addr.String() + "/"
	seen := map[uint64]bool{}
	var ids []uint64
	collect(&byFunder, prefix, seen, &ids)
	collect(&byPayee, prefix, seen, &ids)
	// newest first across both lists
	for i := 1; i < len(ids); i++ {
		for j := i; j > 0 && ids[j] > ids[j-1]; j-- {
			ids[j], ids[j-1] = ids[j-1], ids[j]
		}
	}
	items := make([]string, 0, len(ids))
	for _, id := range ids {
		items = append(items, escrowJSON(getEscrow(id)))
	}
	return "[" + strings.Join(items, ",") + "]"
}

func collect(t *avl.Tree, prefix string, seen map[uint64]bool, ids *[]uint64) {
	n := 0
	t.ReverseIterate(prefix, prefix+"~", func(k string, _ any) bool {
		id, _ := strconv.ParseUint(k[len(prefix):], 10, 64)
		if !seen[id] {
			seen[id] = true
			*ids = append(*ids, id)
		}
		n++
		return n >= 100
	})
}

// RecentJSON returns the newest escrows (at most 20).
func RecentJSON() string {
	var items []string
	escrows.ReverseIterate("", "", func(_ string, x any) bool {
		items = append(items, escrowJSON(x.(*Escrow)))
		return len(items) >= 20
	})
	return "[" + strings.Join(items, ",") + "]"
}

func escrowJSON(e *Escrow) string {
	subj := make([]string, len(e.Cond.Subject))
	for i, s := range e.Cond.Subject {
		subj[i] = jquote(s)
	}
	proof := "null"
	if p := e.Proof; p != nil {
		proof = "{" + jstr("key", p.Key) + "," + jstr("from", p.From) + "," + jstr("subject", p.Subject) + "," +
			jint("signedAt", p.SignedAt) + "," + jstr("submitter", p.Submitter.String()) + "}"
	}
	return "{" + jint("id", int64(e.ID)) + "," + jstr("funder", e.Funder.String()) + "," + jstr("payee", e.Payee.String()) + "," +
		jint("amount", e.Amount) + "," + jstr("title", e.Title) + "," +
		`"cond":{` + jstr("domain", e.Cond.Domain) + "," + jstr("from", e.Cond.From) + `,"subject":[` + strings.Join(subj, ",") + "]," +
		jstr("messageId", e.Cond.MessageID) + "," + jstr("body", e.Cond.Body) + "}," +
		jint("createdAt", e.CreatedAt) + "," + jint("deadline", e.Deadline) + "," + jstr("status", e.Status) + "," +
		jint("settledAt", e.SettledAt) + `,"proof":` + proof + "}"
}

func jstr(k, v string) string { return jquote(k) + ":" + jquote(v) }
func jint(k string, v int64) string {
	return jquote(k) + ":" + strconv.FormatInt(v, 10)
}

// jquote quotes s as a JSON string. strconv.Quote is not JSON: it writes
// \U0001xxxx and \xNN escapes that would break every feed containing them.
func jquote(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c == '\n':
			b.WriteString(`\n`)
		case c == '\r':
			b.WriteString(`\r`)
		case c == '\t':
			b.WriteString(`\t`)
		case c < 0x20:
			b.WriteString(`\u00`)
			b.WriteByte("0123456789abcdef"[c>>4])
			b.WriteByte("0123456789abcdef"[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

// ---------------------------------------------------------------- gnoweb

// Render shows the overview at "" and one escrow at "<id>".
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	id, err := strconv.ParseUint(path, 10, 64)
	if err != nil {
		return "# Not found\n\n[Back](" + self + ")\n"
	}
	return renderEscrow(id)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Cachet Escrow\n\n")
	b.WriteString("**GNOT that pays out when an email proves something happened.** Lock a bounty for a contributor and release it ")
	b.WriteString("with the notification of the merge, a payment receipt or a signed contract. The email's DKIM signature, ")
	b.WriteString("body included, is checked on chain against [Cachet's key registry](/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet:keys).\n\n")
	b.WriteString("| Escrows | Locked | Released | Paid out | Refunded |\n|---|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(stats.Escrows) + " | " + gnot(stats.Locked) + " | " + strconv.Itoa(stats.Released) +
		" | " + gnot(stats.Paid) + " | " + strconv.Itoa(stats.Refunded) + " |\n\n")
	b.WriteString("## Recent escrows\n\n")
	n := 0
	escrows.ReverseIterate("", "", func(_ string, x any) bool {
		e := x.(*Escrow)
		b.WriteString("- [#" + u64(e.ID) + " " + md(orUntitled(e.Title)) + "](" + self + ":" + u64(e.ID) + "): " + gnot(e.Amount) +
			", " + e.Status + ", released by mail from @" + md(e.Cond.Domain) + "\n")
		n++
		return n >= 20
	})
	if n == 0 {
		b.WriteString("No escrows yet.\n")
	}
	b.WriteString("\n[Open the app](" + cachet.WebApp + "/escrow)\n")
	return b.String()
}

func renderEscrow(id uint64) string {
	e := getEscrow(id)
	if e == nil {
		return "# Escrow #" + u64(id) + "\n\nNo such escrow.\n"
	}
	var b strings.Builder
	b.WriteString("# Escrow #" + u64(id) + ": " + md(orUntitled(e.Title)) + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Amount | " + gnot(e.Amount) + " |\n")
	b.WriteString("| Status | **" + e.Status + "** |\n")
	b.WriteString("| Payee | `" + e.Payee.String() + "` |\n")
	b.WriteString("| Funder | `" + e.Funder.String() + "` |\n")
	b.WriteString("| Created | " + date(e.CreatedAt) + " |\n")
	b.WriteString("| Refundable after | " + date(e.Deadline) + " |\n\n")
	b.WriteString("## Released by an email that\n\n")
	b.WriteString("- is DKIM-signed by **" + md(e.Cond.Domain) + "**")
	if e.Cond.From != "" {
		b.WriteString(", from " + code(e.Cond.From))
	}
	b.WriteString(", after the escrow was created\n")
	for _, s := range e.Cond.Subject {
		b.WriteString("- has " + code(s) + " in its Subject\n")
	}
	if e.Cond.MessageID != "" {
		b.WriteString("- has " + code(e.Cond.MessageID) + " in its Message-ID\n")
	}
	if e.Cond.Body != "" {
		b.WriteString("- says " + code(e.Cond.Body) + " in its body\n")
	}
	if p := e.Proof; p != nil {
		b.WriteString("\n## Released\n\n")
		b.WriteString("On " + date(e.SettledAt) + " by an email from " + code(p.From) + " signed " + date(p.SignedAt) +
			" with key " + code(p.Key) + ".\n")
		if p.Subject != "" {
			b.WriteString("\nSubject: " + code(p.Subject) + "\n")
		}
	}
	return b.String()
}

func orUntitled(s string) string {
	if s == "" {
		return "untitled"
	}
	return s
}

// md escapes text for Markdown; code puts it in a code span.
func md(s string) string {
	var b strings.Builder
	for _, r := range s {
		if strings.ContainsRune("\\`*_{}[]()<>#+-.!|~", r) {
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

func code(s string) string { return "`" + strings.ReplaceAll(s, "`", "'") + "`" }

func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

func date(t int64) string { return time.Unix(t, 0).UTC().Format("2006-01-02 15:04 UTC") }

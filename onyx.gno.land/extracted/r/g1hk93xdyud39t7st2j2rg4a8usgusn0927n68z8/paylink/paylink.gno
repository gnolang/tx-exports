// Package paylink is Klyro Paylink: on-chain payment requests.
//
// Anyone creates a request (an amount and a note) and shares its link.
// Whoever pays it sends the exact amount, which this realm forwards to the
// creator in the same transaction. The realm never holds funds. A request is
// paid at most once, and its creator can cancel it while it is open.
package paylink

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	denom   = "ugnot"
	maxNote = 140
	pageLen = 20
)

const (
	statusOpen      = "open"
	statusPaid      = "paid"
	statusCancelled = "cancelled"
)

type request struct {
	id      int
	creator address
	amount  int64
	note    string
	status  string
	payer   address
}

var (
	requests avl.Tree // zero-padded id -> *request
	lastID   int
)

// Create opens a request for amount ugnot and returns its id.
func Create(cur realm, amount int64, note string) int {
	if amount <= 0 {
		panic("amount must be positive")
	}
	if len(note) > maxNote {
		panic("note is longer than 140 bytes")
	}

	lastID++
	r := &request{
		id:      lastID,
		creator: cur.Previous().Address(),
		amount:  amount,
		note:    note,
		status:  statusOpen,
	}
	requests.Set(key(r.id), r)
	chain.Emit("Created", "id", strconv.Itoa(r.id), "creator", r.creator.String(), "amount", strconv.FormatInt(amount, 10))
	return r.id
}

// Pay settles an open request. Send exactly the requested ugnot with the call.
func Pay(cur realm, id int) {
	// IsUserCall, not IsUser: a `maketx run` script could spend the sent
	// coins before calling here and still appear to have sent them.
	if !cur.Previous().IsUserCall() {
		panic("pay with a direct call (maketx call)")
	}
	r := mustOpen(id)
	payer := cur.Previous().Address()
	if payer == r.creator {
		panic("you cannot pay your own request")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != r.amount {
		panic("send exactly " + strconv.FormatInt(r.amount, 10) + denom)
	}

	r.status = statusPaid
	r.payer = payer
	banker.NewBanker(banker.BankerTypeOriginSend, cur).SendCoins(cur.Address(), r.creator, sent)
	chain.Emit("Paid", "id", strconv.Itoa(id), "payer", payer.String())
}

// Cancel withdraws an open request. Only its creator may call it.
func Cancel(cur realm, id int) {
	r := mustOpen(id)
	if cur.Previous().Address() != r.creator {
		panic("only the creator can cancel")
	}
	r.status = statusCancelled
	chain.Emit("Cancelled", "id", strconv.Itoa(id))
}

// Info returns "status|amount|creator|note" for apps to read, or "" if there is
// no such request. The note is last because it may contain "|".
func Info(id int) string {
	r := get(id)
	if r == nil {
		return ""
	}
	return r.status + "|" + strconv.FormatInt(r.amount, 10) + "|" + r.creator.String() + "|" + r.note
}

// Render lists the latest requests at "" and one request at "<id>".
func Render(path string) string {
	if path == "" {
		return renderList()
	}
	id, err := strconv.Atoi(path)
	if err != nil {
		return "# Not found\n"
	}
	r := get(id)
	if r == nil {
		return "# Not found\n"
	}
	return renderOne(r)
}

func renderList() string {
	var b strings.Builder
	b.WriteString("# Klyro Paylink\n\n")
	b.WriteString("Ask to be paid in GNOT with a link. The payment goes straight to you.\n\n")
	b.WriteString("[Create a request](" + realmLink() + "$help&func=Create)\n\n")
	if lastID == 0 {
		b.WriteString("No requests yet.\n")
		return b.String()
	}
	b.WriteString("## Latest requests\n\n")
	for id := lastID; id > 0 && id > lastID-pageLen; id-- {
		r := get(id)
		n := strconv.Itoa(r.id)
		b.WriteString("- [#" + n + "](" + realmLink() + ":" + n + ") " + gnot(r.amount) + " GNOT, " + r.status)
		if r.note != "" {
			b.WriteString(": " + sanitize.InlineText(r.note))
		}
		b.WriteString("\n")
	}
	return b.String()
}

func renderOne(r *request) string {
	n := strconv.Itoa(r.id)
	var b strings.Builder
	b.WriteString("# Request #" + n + "\n\n")
	b.WriteString("**" + gnot(r.amount) + " GNOT** (" + r.status + ")\n\n")
	if r.note != "" {
		b.WriteString(sanitize.InlineText(r.note) + "\n\n")
	}
	b.WriteString("- To: " + r.creator.String() + "\n")
	if r.status == statusPaid {
		b.WriteString("- Paid by: " + r.payer.String() + "\n")
	}
	if r.status == statusOpen {
		b.WriteString("\n[Pay " + gnot(r.amount) + " GNOT](" + realmLink() + "$help&func=Pay&id=" + n +
			"&.send=" + strconv.FormatInt(r.amount, 10) + denom + ")")
		b.WriteString(" | [Cancel](" + realmLink() + "$help&func=Cancel&id=" + n + ") (creator only)\n")
	}
	b.WriteString("\n[All requests](" + realmLink() + ")\n")
	return b.String()
}

// realmLink is this realm's gnoweb path, such as "/r/g1.../paylink".
func realmLink() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

// gnot formats ugnot as a GNOT decimal.
func gnot(amount int64) string {
	whole := strconv.FormatInt(amount/1000000, 10)
	frac := amount % 1000000
	if frac == 0 {
		return whole
	}
	return whole + "." + strings.TrimRight(strconv.FormatInt(1000000+frac, 10)[1:], "0")
}

func key(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 19-len(s)) + s
}

func get(id int) *request {
	if id < 1 || id > lastID {
		return nil
	}
	v := requests.Get(key(id))
	if v == nil {
		return nil
	}
	return v.(*request)
}

func mustOpen(id int) *request {
	r := get(id)
	if r == nil {
		panic("no such request")
	}
	if r.status != statusOpen {
		panic("request is already " + r.status)
	}
	return r
}

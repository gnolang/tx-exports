// Portleaf stores payment requests and their execution receipts in this realm.
// No pool, allowance, escrow or privileged owner. Only the funds on the current
// Pay message can move, only to the public address that requested them.
package portleaf

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

type invoice struct {
	id                      int
	owner                   address
	amount, issued, expires int64
	file                    string
	version                 int
	digest, fingerprint     string
	payer                   address
	paid, block, cancelled  int64
}

var serial int
var invoices = make(map[int]*invoice)
var incoming = make(map[address]*history)
var outgoing = make(map[address]*history)

const pageSize = 10

type history struct {
	n     int
	pages map[int][]int
}

func indexBill(index map[address]*history, a address, id int) {
	h := index[a]
	if h == nil {
		h = &history{pages: make(map[int][]int)}
		index[a] = h
	}
	k := h.n / pageSize
	h.pages[k] = append(h.pages[k], id)
	h.n++
}
func historyAt(h *history, page int) ([]int, bool) {
	if h == nil || h.n == 0 || page < 0 || page > (h.n-1)/pageSize {
		return nil, false
	}
	end := h.n - page*pageSize
	ids := []int{}
	for n := end - 1; n >= 0 && n >= end-pageSize; n-- {
		ids = append(ids, h.pages[n/pageSize][n%pageSize])
	}
	return ids, end > pageSize
}
func decimal(i int64) string { return strconv.FormatInt(i, 10) }
func digestOf(b []byte) string {
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}

// Save puts up to 12 KiB into a single transaction. With an empty ID, the
// contract chooses a new ID. To update, provide the ID and its latest version.
// Use Begin / Append / Publish for larger files. All data is public.
func Save(cur realm, id string, expected int, name, mime string, data []byte) string {
	return put(storageCaller(cur), id, expected, name, mime, data)
}

func put(who address, id string, expected int, name, mime string, data []byte) string {
	if len(data) == 0 || len(data) > maxChunkBytes {
		panic("use 1 to 12288 bytes")
	}
	digest := digestOf(data)
	if id == "" {
		if expected != 0 {
			panic("new file starts at zero")
		}
		next := 1
		if c := ownerCatalogs[who]; c != nil {
			next = c.count + 1
		}
		id = digestOf([]byte(who.String() + "|" + strconv.Itoa(next) + "|" + digest))[:32]
	}
	beginFile(who, id, expected, name, mime, len(data), digest)
	appendFile(who, id, expected+1, 0, data, digest)
	publishFile(who, id, expected+1, digest)
	chain.Emit("DocumentSaved", "owner", who.String(), "id", id, "revision", strconv.Itoa(expected+1), "sha256", digest)
	return id
}

// Note saves a public UTF-8 note without requiring Base64 in the gnoweb form.
func Note(cur realm, name, text string) string {
	who := storageCaller(cur)
	if !utf8.ValidString(text) || strings.Contains(text, "\x00") {
		panic("invalid text")
	}
	return put(who, "", 0, name, "text/plain", []byte(text))
}

func (p *invoice) state() string {
	if p.payer != "" {
		return "paid"
	}
	if p.cancelled != 0 {
		return "cancelled"
	}
	if time.Now().Unix() >= p.expires {
		return "expired"
	}
	return "open"
}

func reference(p *invoice, path string) string {
	// Fixed domain, unambiguous delimiters. No free-form user text.
	return digestOf([]byte(strings.Join([]string{"portleaf/request/v1", runtime.ChainID(), path, strconv.Itoa(p.id),
		p.owner.String(), decimal(p.amount), decimal(p.issued), decimal(p.expires), p.file, strconv.Itoa(p.version), p.digest}, "|")))
}

// Request asks for an exact number of ugnot. 1 GNOT = 1000000 ugnot.
// Set minutes to 5..43200. Leave file empty and version 0, or supply a saved
// ID and version that you own. The digest and version remain fixed forever.
func Request(cur realm, ugnot int64, minutes int, file string, version int) int {
	who := storageCaller(cur)
	if ugnot < 1 || ugnot > 1000000000000 {
		panic("invalid amount")
	}
	if minutes < 5 || minutes > 43200 {
		panic("invalid duration")
	}
	p := &invoice{id: serial + 1, owner: who, amount: ugnot, issued: time.Now().Unix(), file: file, version: version}
	p.expires = p.issued + int64(minutes)*60
	if file != "" {
		if !storageHex(file, 32) || version < 1 {
			panic("pin a file revision")
		}
		d := publishedFile(file, version)
		if d == nil || fileRecords[file].owner != who {
			panic("document must be yours")
		}
		p.digest = d.digest
	} else if version != 0 {
		panic("unexpected revision")
	}
	p.fingerprint = reference(p, cur.PkgPath())
	serial = p.id
	invoices[p.id] = p
	indexBill(incoming, who, p.id)
	chain.Emit("PaymentRequested", "id", strconv.Itoa(p.id), "recipient", who.String(), "ugnot", decimal(ugnot), "reference", p.fingerprint)
	return p.id
}

// WithdrawRequest closes one of your own unpaid requests. It moves no funds.
func WithdrawRequest(cur realm, id int) {
	who := storageCaller(cur)
	p := invoices[id]
	if p == nil || p.owner != who {
		panic("not request owner")
	}
	if p.state() != "open" {
		panic("request closed")
	}
	p.cancelled = time.Now().Unix()
	chain.Emit("RequestWithdrawn", "id", strconv.Itoa(id), "recipient", who.String())
}

// Pay settles once. Copy the exact address, amount and fingerprint from the
// request and attach the quoted number of ugnot. No other coin is accepted.
func Pay(cur realm, id int, recipient address, ugnot int64, fingerprint string) {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("direct wallet call required")
	}
	who := cur.Previous().Address()
	p := invoices[id]
	if p == nil || p.state() != "open" {
		panic("request closed")
	}
	if p.owner == who {
		panic("cannot pay yourself")
	}
	if p.owner != recipient || p.amount != ugnot || p.fingerprint != fingerprint || reference(p, cur.PkgPath()) != fingerprint {
		panic("request changed")
	}
	supplied := unsafe.OriginSend()
	if len(supplied) != 1 || supplied[0].Denom != "ugnot" || supplied[0].Amount != p.amount {
		panic("attach exact amount")
	}
	// BankerTypeOriginSend can only spend this message's send envelope.
	// A failed bank send aborts the transaction before recording a receipt.
	bank := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	bank.SendCoins(cur.Address(), p.owner, supplied)
	p.payer = who
	p.paid = time.Now().Unix()
	p.block = runtime.ChainHeight()
	indexBill(outgoing, who, id)
	chain.Emit("PaymentReceived", "id", strconv.Itoa(id), "payer", who.String(), "recipient", p.owner.String(), "ugnot", decimal(ugnot), "reference", fingerprint)
}

// Invoice returns one public payment request or receipt, or JSON null.
func Invoice(id int) string {
	p := invoices[id]
	if p == nil {
		return "null"
	}
	return `{"id":` + strconv.Itoa(id) + `,"status":"` + p.state() + `","recipient":"` + p.owner.String() +
		`","ugnot":"` + decimal(p.amount) + `","created":` + decimal(p.issued) + `,"expires":` + decimal(p.expires) +
		`,"file":"` + p.file + `","revision":` + strconv.Itoa(p.version) + `,"sha256":"` + p.digest +
		`","reference":"` + p.fingerprint + `","payer":"` + p.payer.String() + `","paid":` + decimal(p.paid) +
		`,"height":` + decimal(p.block) + `,"cancelled":` + decimal(p.cancelled) + "}"
}

// Payments lists ten requests created or paid by this address, newest first.
func Payments(who address, sent bool, page int) string {
	var h *history
	if sent {
		h = outgoing[who]
	} else {
		h = incoming[who]
	}
	ids, more := historyAt(h, page)
	var b strings.Builder
	b.WriteString(`{"items":[`)
	for i, id := range ids {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(Invoice(id))
	}
	b.WriteString(`],"more":` + strconv.FormatBool(more) + "}")
	return b.String()
}

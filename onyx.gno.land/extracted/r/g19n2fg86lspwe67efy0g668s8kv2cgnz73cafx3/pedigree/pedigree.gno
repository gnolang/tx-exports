// Package pedigree is a public logbook for physical products that change
// hands: e-bikes, watches, tools, instruments. The owner registers a product
// under a short tag id (printed on a sticker or QR code), approves the
// workshops that may write to it, and transfers it when they sell. Buyers read
// the full history before paying, and a stolen flag warns them off.
package pedigree

import (
	"chain"
	"chain/runtime"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	maxIDLen      = 40
	minIDLen      = 4
	maxTextLen    = 280
	maxNameLen    = 60
	maxEntries    = 500 // per product, keeps every page cheap to render
	maxServicers  = 20  // approved workshops per product
	renderEntries = 50  // newest entries shown on a product page
)

// Entry kinds a log line can have.
const (
	KindRegistered = "registered"
	KindService    = "service"
	KindRepair     = "repair"
	KindInspection = "inspection"
	KindPartSwap   = "part-swap"
	KindTransfer   = "transfer"
	KindStolen     = "stolen"
	KindRecovered  = "recovered"
	KindNote       = "note"
)

// Kinds an owner or approved workshop may write with AddEntry; the others
// are written only by the realm itself.
var writableKinds = map[string]bool{
	KindService: true, KindRepair: true, KindInspection: true, KindPartSwap: true, KindNote: true,
}

// Roles an entry author had when writing it.
const (
	RoleOwner    = "owner"
	RoleWorkshop = "workshop"
)

type Entry struct {
	Kind   string
	Text   string
	Author address
	Role   string // RoleOwner or RoleWorkshop, fixed at write time
	Time   time.Time
	Height int64
}

type Product struct {
	ID        string
	Category  string
	Title     string
	Owner     address
	Stolen    bool
	Servicers *avl.Tree // address string -> bool
	Entries   []Entry
	Created   time.Time
}

type Workshop struct {
	Name string
	URL  string
}

var (
	products  = avl.NewTree() // id -> *Product
	byOwner   = avl.NewTree() // owner address string -> *avl.Tree(id -> bool)
	workshops = avl.NewTree() // address string -> *Workshop
	totalLogs int
)

// ------------------------------------------------------------------ writes

// Register creates a product owned by the caller.
// id: 4-40 chars of a-z, 0-9 and "-", e.g. the code on the product's QR sticker.
// Never use a raw manufacturer serial number: the log is public.
func Register(cur realm, id, category, title string) {
	caller := cur.Previous().Address()
	mustID(id)
	mustText("category", category, maxNameLen, true)
	mustText("title", title, maxNameLen, true)
	if products.Has(id) {
		panic("pedigree: id already registered")
	}
	p := &Product{
		ID:        id,
		Category:  category,
		Title:     title,
		Owner:     caller,
		Servicers: avl.NewTree(),
		Created:   time.Now(),
	}
	products.Set(id, p)
	ownerSet(caller).Set(id, true)
	appendEntry(p, KindRegistered, "Registered by its owner.", caller, RoleOwner)
	chain.Emit("Registered", "id", id, "owner", caller.String())
}

// AddEntry appends a service, repair, inspection, part-swap or note line.
// Allowed for the owner and for workshops the owner approved for this product.
func AddEntry(cur realm, id, kind, text string) {
	caller := cur.Previous().Address()
	p := mustProduct(id)
	if !writableKinds[kind] {
		panic("pedigree: kind must be one of service, repair, inspection, part-swap, note")
	}
	mustText("text", text, maxTextLen, true)
	if caller != p.Owner && !p.Servicers.Has(caller.String()) {
		panic("pedigree: only the owner or an approved workshop can write to this log")
	}
	role := RoleWorkshop
	if caller == p.Owner {
		role = RoleOwner
	}
	appendEntry(p, kind, text, caller, role)
	chain.Emit("Entry", "id", id, "kind", kind, "author", caller.String())
}

// ApproveWorkshop lets the owner grant a workshop write access to one product.
func ApproveWorkshop(cur realm, id string, workshop address) {
	p := mustOwned(cur, id)
	if !workshop.IsValid() {
		panic("pedigree: invalid workshop address")
	}
	if workshop == p.Owner {
		panic("pedigree: the owner can already write")
	}
	if !p.Servicers.Has(workshop.String()) && p.Servicers.Size() >= maxServicers {
		panic("pedigree: too many approved workshops; revoke one first")
	}
	p.Servicers.Set(workshop.String(), true)
	chain.Emit("WorkshopApproved", "id", id, "workshop", workshop.String())
}

// RevokeWorkshop removes a workshop's write access. Its past entries stay.
func RevokeWorkshop(cur realm, id string, workshop address) {
	p := mustOwned(cur, id)
	p.Servicers.Remove(workshop.String())
	chain.Emit("WorkshopRevoked", "id", id, "workshop", workshop.String())
}

// Transfer hands the product to a new owner. Workshop approvals are cleared:
// the new owner decides whom to trust.
func Transfer(cur realm, id string, to address) {
	p := mustOwned(cur, id)
	if !to.IsValid() {
		panic("pedigree: invalid new owner address")
	}
	if to == p.Owner {
		panic("pedigree: already the owner")
	}
	if p.Stolen {
		panic("pedigree: a product flagged stolen cannot be transferred; mark it recovered first")
	}
	from := p.Owner
	ownerSet(from).Remove(p.ID)
	p.Owner = to
	ownerSet(to).Set(p.ID, true)
	p.Servicers = avl.NewTree()
	appendEntry(p, KindTransfer, "Ownership transferred from "+short(from)+" to "+short(to)+".", from, RoleOwner)
	chain.Emit("Transferred", "id", id, "from", from.String(), "to", to.String())
}

// ReportStolen flags the product; every page shows a warning until Recovered.
func ReportStolen(cur realm, id, text string) {
	p := mustOwned(cur, id)
	mustText("text", text, maxTextLen, false)
	if p.Stolen {
		panic("pedigree: already flagged stolen")
	}
	p.Stolen = true
	if text == "" {
		text = "Reported stolen by its owner."
	}
	appendEntry(p, KindStolen, text, p.Owner, RoleOwner)
	chain.Emit("Stolen", "id", id)
}

// Recovered clears the stolen flag.
func Recovered(cur realm, id string) {
	p := mustOwned(cur, id)
	if !p.Stolen {
		panic("pedigree: not flagged stolen")
	}
	p.Stolen = false
	appendEntry(p, KindRecovered, "Marked recovered by its owner.", p.Owner, RoleOwner)
	chain.Emit("Recovered", "id", id)
}

// SetWorkshopProfile publishes the caller's workshop name and website, shown
// next to every entry they write. Anyone can set one; it proves nothing by itself.
func SetWorkshopProfile(cur realm, name, url string) {
	caller := cur.Previous().Address()
	mustText("name", name, maxNameLen, true)
	mustText("url", url, 120, false)
	if url != "" && !strings.HasPrefix(url, "https://") {
		panic("pedigree: url must start with https://")
	}
	workshops.Set(caller.String(), &Workshop{Name: name, URL: url})
}

// ------------------------------------------------------------------ reads

// Info returns owner, stolen flag and entry count for an id (exists=false if unknown).
func Info(id string) (owner address, stolen bool, entries int, exists bool) {
	v := products.Get(id)
	ok := v != nil
	if !ok {
		return "", false, 0, false
	}
	p := v.(*Product)
	return p.Owner, p.Stolen, len(p.Entries), true
}

// CanWrite reports whether addr may add entries to id.
func CanWrite(id string, addr address) bool {
	v := products.Get(id)
	ok := v != nil
	if !ok {
		return false
	}
	p := v.(*Product)
	return addr == p.Owner || p.Servicers.Has(addr.String())
}

// ------------------------------------------------------------------ helpers

func appendEntry(p *Product, kind, text string, author address, role string) {
	if len(p.Entries) >= maxEntries {
		panic("pedigree: this log is full")
	}
	p.Entries = append(p.Entries, Entry{Kind: kind, Text: text, Author: author, Role: role, Time: time.Now(), Height: runtime.ChainHeight()})
	totalLogs++
}

func ownerSet(a address) *avl.Tree {
	v := byOwner.Get(a.String())
	ok := v != nil
	if ok {
		return v.(*avl.Tree)
	}
	t := avl.NewTree()
	byOwner.Set(a.String(), t)
	return t
}

func mustProduct(id string) *Product {
	v := products.Get(id)
	ok := v != nil
	if !ok {
		panic("pedigree: unknown id")
	}
	return v.(*Product)
}

func mustOwned(cur realm, id string) *Product {
	p := mustProduct(id)
	if cur.Previous().Address() != p.Owner {
		panic("pedigree: only the owner can do this")
	}
	return p
}

func mustID(id string) {
	if len(id) < minIDLen || len(id) > maxIDLen {
		panic(ufmt.Sprintf("pedigree: id must be %d-%d characters", minIDLen, maxIDLen))
	}
	for _, c := range id {
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '-' {
			panic("pedigree: id may only contain a-z, 0-9 and -")
		}
	}
}

// mustText rejects empty (when required), over-long and markdown-breaking text,
// because every string ends up inside a rendered page.
func mustText(field, s string, max int, required bool) {
	if required && strings.TrimSpace(s) == "" {
		panic("pedigree: " + field + " is required")
	}
	if len(s) > max {
		panic(ufmt.Sprintf("pedigree: %s is longer than %d bytes", field, max))
	}
	for _, c := range s {
		if c == '\n' || c == '\r' || c < 0x20 {
			panic("pedigree: " + field + " must be a single line of plain text")
		}
	}
}

func short(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

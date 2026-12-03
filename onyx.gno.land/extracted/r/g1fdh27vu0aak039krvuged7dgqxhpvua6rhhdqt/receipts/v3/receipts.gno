// Package receipts is an append-only ledger of file-hash receipts.
//
// A receipt says: "address A recorded SHA-256 H under event E at block N".
// The file itself never goes on chain, only its hash. Anyone holding the
// same file can hash it again and check it against the receipt.
//
// What a receipt proves: the filer knew this exact hash no later than the
// block it was recorded in. What it does not prove: that the file was
// accepted by the event, or that a self-declared note is true. The page
// keeps those two apart on purpose.
//
// There is no admin, no edit and no delete. Not even the deployer can
// change a receipt once it is recorded.
package receipts

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	maxEventLen = 48
	maxTitleLen = 100
	maxNoteLen  = 200
	hashLen     = 64
	maxIDs      = 100 // cap for IDsForHash
)

// Receipt is one recorded hash.
type Receipt struct {
	ID     int
	Event  string    // path-safe slug, e.g. "gnome-tavern-2026"
	Title  string    // what the file is, written by the filer
	Hash   string    // lowercase hex SHA-256 of the file
	Note   string    // optional, self-declared by the filer
	Filer  address   // who signed the Record call
	Via    string    // pkgpath when another realm called Record, "" for a user call
	Height int64     // block height the receipt was recorded at
	Time   time.Time // block time the receipt was recorded at
}

// State lives in avl trees, not slices: a write then touches O(log n)
// nodes instead of re-saving a list that grows with every receipt.
// Each event, hash and address gets its own small bucket, so a Record
// walks one big tree (receipts) plus a few small ones.
var (
	count    int
	events   int      // distinct events
	receipts avl.Tree // padded id -> *Receipt
	buckets  avl.Tree // "e:<event>", "h:<hash>", "a:<addr>" -> *bucket
)

// bucket lists the receipts that share one event, hash or address.
type bucket struct {
	count int
	ids   avl.Tree // padded id -> nil
	seen  avl.Tree // hash buckets only: filer|event -> ID (blocks exact duplicates)
}

// Record stores a receipt and returns its ID.
// The same filer cannot record the same hash twice under the same event.
func Record(cur realm, event, title, sha256Hex, note string) int {
	prev := cur.Previous()
	filer := prev.Address()

	event = strings.TrimSpace(event)
	title = strings.TrimSpace(title)
	note = strings.TrimSpace(note)
	hash := strings.ToLower(strings.TrimSpace(sha256Hex))

	mustEvent(event)
	mustText("title", title, 1, maxTitleLen)
	mustText("note", note, 0, maxNoteLen)
	mustHash(hash)

	// Duplicates are checked inside the hash's own bucket: it is small,
	// so the check stays cheap however many receipts exist overall.
	hb := bucketFor(hashKey(hash))
	dupKey := filer.String() + "|" + event
	if existing, ok := hb.seen.Get(dupKey).(int); ok {
		panic("already recorded as receipt #" + strconv.Itoa(existing))
	}

	count++
	r := &Receipt{
		ID:     count,
		Event:  event,
		Title:  title,
		Hash:   hash,
		Note:   note,
		Filer:  filer,
		Via:    prev.PkgPath(),
		Height: runtime.ChainHeight(),
		Time:   time.Now(), // block time in Gno, not the caller's clock
	}
	if total(eventKey(event)) == 0 {
		events++
	}
	receipts.Set(padID(r.ID), r)
	hb.seen.Set(dupKey, r.ID)
	addIndex(eventKey(event), r.ID)
	addIndex(hashKey(hash), r.ID)
	addIndex(filerKey(filer.String()), r.ID)
	return r.ID
}

// Verify reports whether receipt id carries exactly this SHA-256.
// It never panics, so a client can call it with any input.
func Verify(id int, sha256Hex string) bool {
	r := get(id)
	if r == nil {
		return false
	}
	return r.Hash == strings.ToLower(strings.TrimSpace(sha256Hex))
}

// Count returns how many receipts exist.
func Count() int {
	return count
}

// Get returns one receipt's fields. ok is false when the id does not exist.
func Get(id int) (event, title, hash, note string, filer address, height int64, unixTime int64, ok bool) {
	r := get(id)
	if r == nil {
		return "", "", "", "", "", 0, 0, false
	}
	return r.Event, r.Title, r.Hash, r.Note, r.Filer, r.Height, r.Time.Unix(), true
}

// IDsForHash returns the receipt IDs that carry this hash, oldest first,
// as a comma-separated string ("" when none).
// It returns at most maxIDs entries.
func IDsForHash(sha256Hex string) string {
	return joinIDs(page(hashKey(strings.ToLower(strings.TrimSpace(sha256Hex))), 0, maxIDs, true))
}

func get(id int) *Receipt {
	r, _ := receipts.Get(padID(id)).(*Receipt)
	return r
}

// padID makes ids sort as numbers inside avl string keys.
func padID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func eventKey(event string) string { return "e:" + event }
func hashKey(hash string) string   { return "h:" + hash }
func filerKey(addr string) string  { return "a:" + addr }

func bucketFor(prefix string) *bucket {
	b, _ := buckets.Get(prefix).(*bucket)
	if b == nil {
		b = &bucket{}
		buckets.Set(prefix, b)
	}
	return b
}

func addIndex(prefix string, id int) {
	b := bucketFor(prefix)
	b.ids.Set(padID(id), nil)
	b.count++
}

func total(prefix string) int {
	if b, ok := buckets.Get(prefix).(*bucket); ok {
		return b.count
	}
	return 0
}

// page returns up to limit receipt ids under prefix, skipping the first skip.
// oldestFirst walks ids upward; otherwise newest comes first.
func page(prefix string, skip, limit int, oldestFirst bool) []int {
	ids := []int{}
	b, ok := buckets.Get(prefix).(*bucket)
	if !ok {
		return ids
	}
	walk := func(key string, _ interface{}) bool {
		if skip > 0 {
			skip--
			return false
		}
		id, _ := strconv.Atoi(key)
		ids = append(ids, id)
		return len(ids) >= limit
	}
	if oldestFirst {
		b.ids.Iterate("", "", walk)
	} else {
		b.ids.ReverseIterate("", "", walk)
	}
	return ids
}

func joinIDs(ids []int) string {
	parts := make([]string, 0, len(ids))
	for _, id := range ids {
		parts = append(parts, strconv.Itoa(id))
	}
	return strings.Join(parts, ",")
}

// mustEvent keeps event names safe to use inside a Render path:
// lowercase letters, digits and inner hyphens only.
func mustEvent(event string) {
	if len(event) == 0 || len(event) > maxEventLen {
		panic("event must be 1-" + strconv.Itoa(maxEventLen) + " characters")
	}
	if event[0] == '-' || event[len(event)-1] == '-' {
		panic("event cannot start or end with '-'")
	}
	for i := 0; i < len(event); i++ {
		c := event[i]
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '-' {
			panic("event may only use a-z, 0-9 and '-'")
		}
	}
}

func mustText(field, s string, min, max int) {
	if len(s) < min || len(s) > max {
		panic(field + " must be " + strconv.Itoa(min) + "-" + strconv.Itoa(max) + " bytes")
	}
	for _, c := range s {
		if c < 0x20 || c == 0x7f {
			panic(field + " cannot contain control characters or line breaks")
		}
	}
}

func mustHash(hash string) {
	if len(hash) != hashLen {
		panic("sha256 must be 64 hex characters (the full hash, not a prefix)")
	}
	for i := 0; i < len(hash); i++ {
		c := hash[i]
		if !(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f') {
			panic("sha256 must be hex (0-9, a-f)")
		}
	}
}

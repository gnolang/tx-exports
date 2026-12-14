package refutable

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Ledger bounds.
const (
	MaxEntries      = 1000 // counter-examples per book
	MaxResponses    = 8    // author responses per counter-example
	MaxResponseLen  = 600  // bytes per author response
	MaxClaimIDLen   = 16
)

// Response is a note appended by the paper's author under a counter-example.
type Response struct {
	Author address
	Height int64
	Text   string
}

// CounterExample is a verified, permanent record that a claim fails for a
// parameter set inside the declared domain.
type CounterExample struct {
	Index     int    // 1-based, in submission order
	ClaimID   string
	Params    string // canonical encoding (every key)
	Changed   string // only the keys that differ from the defaults
	Submitter address
	Height    int64
	FailStep  int
	Detail    string
	Responses []Response
}

// Book is an append-only ledger of verified counter-examples. There is no
// method to edit or delete an entry: once Submit accepts it, it stays.
type Book struct {
	entries []*CounterExample
	seen    *avl.Tree // claimID + "|" + canonical params -> index
}

// NewBook returns an empty ledger. Declare it as a realm variable.
func NewBook() *Book {
	return &Book{seen: avl.NewTree()}
}

// Submit verifies a counter-example and appends it. It panics, aborting the
// transaction, when the claim is unknown, the parameters are invalid or
// outside the declared domain, the claim actually holds, the exact same
// counter-example was already recorded, or the ledger is full.
func (b *Book) Submit(m Model, claimID, query string, submitter address, height int64) CounterExample {
	claimID = strings.TrimSpace(claimID)
	if claimID == "" || len(claimID) > MaxClaimIDLen {
		panic("invalid claim id")
	}
	claim, ok := FindClaim(m, claimID)
	if !ok {
		panic("unknown claim " + strconv.Quote(claimID))
	}
	p, err := ParseStrict(m.Params(), query)
	if err != nil {
		panic(err.Error())
	}
	key := claim.ID + "|" + p.Encode()
	if b.seen.Has(key) {
		panic("duplicate: this counter-example is already recorded as #" + strconv.Itoa(b.seen.Get(key).(int)))
	}
	if len(b.entries) >= MaxEntries {
		panic("ledger is full")
	}
	v := claim.Check(Run(m, p))
	if v.Holds {
		panic("rejected: claim " + claim.ID + " holds for these parameters (" + v.Detail + ")")
	}
	ce := &CounterExample{
		Index:     len(b.entries) + 1,
		ClaimID:   claim.ID,
		Params:    p.Encode(),
		Changed:   p.EncodeChanged(),
		Submitter: submitter,
		Height:    height,
		FailStep:  v.Step,
		Detail:    v.Detail,
	}
	b.entries = append(b.entries, ce)
	b.seen.Set(key, ce.Index)
	return *ce
}

// Respond appends an author response under counter-example #index. The
// caller (the realm) is responsible for checking that author is allowed.
// Responses are plain text: newlines are flattened and markdown control
// characters escaped, so a response can never hide or restyle the entry.
func (b *Book) Respond(index int, author address, height int64, text string) {
	if index < 1 || index > len(b.entries) {
		panic("no counter-example #" + strconv.Itoa(index))
	}
	text = strings.TrimSpace(text)
	if text == "" {
		panic("empty response")
	}
	if len(text) > MaxResponseLen {
		panic("response too long (max " + strconv.Itoa(MaxResponseLen) + " bytes)")
	}
	ce := b.entries[index-1]
	if len(ce.Responses) >= MaxResponses {
		panic("too many responses")
	}
	ce.Responses = append(ce.Responses, Response{Author: author, Height: height, Text: PlainText(text)})
}

// Size returns the number of recorded counter-examples.
func (b *Book) Size() int { return len(b.entries) }

// Entry returns a copy of counter-example #index (1-based).
func (b *Book) Entry(index int) (CounterExample, bool) {
	if index < 1 || index > len(b.entries) {
		return CounterExample{}, false
	}
	ce := *b.entries[index-1]
	ce.Responses = append([]Response(nil), ce.Responses...)
	return ce, true
}

// Entries returns copies of all counter-examples, oldest first.
func (b *Book) Entries() []CounterExample {
	out := make([]CounterExample, 0, len(b.entries))
	for i := range b.entries {
		ce, _ := b.Entry(i + 1)
		out = append(out, ce)
	}
	return out
}

// Find returns the index of the counter-example recorded for claimID and
// the canonical parameter encoding, if any.
func (b *Book) Find(claimID, canonical string) (int, bool) {
	v := b.seen.Get(claimID + "|" + canonical)
	if v == nil {
		return 0, false
	}
	return v.(int), true
}

// CountFor returns how many counter-examples break claimID.
func (b *Book) CountFor(claimID string) int {
	n := 0
	for _, ce := range b.entries {
		if ce.ClaimID == claimID {
			n++
		}
	}
	return n
}

// FirstFor returns the earliest counter-example for claimID.
func (b *Book) FirstFor(claimID string) (CounterExample, bool) {
	for _, ce := range b.entries {
		if ce.ClaimID == claimID {
			return b.Entry(ce.Index)
		}
	}
	return CounterExample{}, false
}

// PlainText flattens s to one line and escapes characters that markdown
// would interpret, so user-provided text renders literally.
func PlainText(s string) string {
	var sb strings.Builder
	for _, r := range s {
		switch r {
		case '\n', '\r', '\t':
			sb.WriteByte(' ')
		case '\\', '`', '*', '_', '[', ']', '(', ')', '<', '>', '#', '|', '!', '~', '{', '}':
			sb.WriteByte('\\')
			sb.WriteRune(r)
		default:
			sb.WriteRune(r)
		}
	}
	return sb.String()
}

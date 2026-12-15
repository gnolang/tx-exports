package refutable

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Ledger bounds.
const (
	DefaultMaxPerClaim = 200 // counter-examples per claim
	MaxResponses       = 8   // author responses per counter-example
	MaxResponseLen     = 600 // bytes per author response
	MaxClaimIDLen      = 16
	PageSize           = 20 // counter-examples per rendered page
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

type claimStats struct {
	count int
	first int // index of the first counter-example
}

// Book is an append-only ledger of verified counter-examples. There is no
// method to edit or delete an entry: once Submit accepts it, it stays.
//
// Entries live in fixed-size chunks, so an append rewrites at most one
// chunk of 32 pointers plus a short chunk list, whatever the ledger size.
// The cap is per claim, so spamming one claim can never block
// counter-examples to another.
type Book struct {
	chunks      [][]*CounterExample // entry i (1-based) is chunks[(i-1)/chunkSize][(i-1)%chunkSize]
	seen        *avl.Tree // claimID + "|" + canonical params -> index
	claims      *avl.Tree // claimID -> *claimStats
	size        int
	maxPerClaim int
}

// NewBook returns an empty ledger. Declare it as a realm variable.
func NewBook() *Book {
	return &Book{seen: avl.NewTree(), claims: avl.NewTree(), maxPerClaim: DefaultMaxPerClaim}
}

const chunkSize = 32

func (b *Book) stats(claimID string) *claimStats {
	v := b.claims.Get(claimID)
	if v == nil {
		return nil
	}
	return v.(*claimStats)
}

// Submit verifies a counter-example and appends it. It panics, aborting the
// transaction, when the claim is unknown, the parameters are invalid or
// outside the declared domain, the claim actually holds, the exact same
// counter-example was already recorded, or the claim's quota is used up.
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
	if idx, dup := b.Find(claim.ID, p.Encode()); dup {
		panic("duplicate: this counter-example is already recorded as #" + strconv.Itoa(idx))
	}
	st := b.stats(claim.ID)
	if st != nil && st.count >= b.maxPerClaim {
		panic("claim " + claim.ID + " already has " + strconv.Itoa(st.count) + " counter-examples, the maximum")
	}
	v := claim.Check(Run(m, p))
	if v.Holds {
		panic("rejected: claim " + claim.ID + " holds for these parameters (" + v.Detail + ")")
	}
	b.size++
	ce := &CounterExample{
		Index:     b.size,
		ClaimID:   claim.ID,
		Params:    p.Encode(),
		Changed:   p.EncodeChanged(),
		Submitter: submitter,
		Height:    height,
		FailStep:  v.Step,
		Detail:    v.Detail,
	}
	if n := len(b.chunks); n == 0 || len(b.chunks[n-1]) == chunkSize {
		b.chunks = append(b.chunks, make([]*CounterExample, 0, chunkSize))
	}
	last := len(b.chunks) - 1
	b.chunks[last] = append(b.chunks[last], ce)
	b.seen.Set(key, ce.Index)
	if st == nil {
		b.claims.Set(claim.ID, &claimStats{count: 1, first: ce.Index})
	} else {
		st.count++
	}
	return copyEntry(ce)
}

// Respond appends an author response under counter-example #index. The
// caller (the realm) is responsible for checking that author is allowed.
// Responses are plain text: newlines are flattened and markdown control
// characters escaped, so a response can never hide or restyle the entry.
func (b *Book) Respond(index int, author address, height int64, text string) {
	ce := b.get(index)
	if ce == nil {
		panic("no counter-example #" + strconv.Itoa(index))
	}
	text = strings.TrimSpace(text)
	if text == "" {
		panic("empty response")
	}
	if len(text) > MaxResponseLen {
		panic("response too long (max " + strconv.Itoa(MaxResponseLen) + " bytes)")
	}
	if len(ce.Responses) >= MaxResponses {
		panic("too many responses")
	}
	clean := PlainText(text)
	if strings.TrimSpace(clean) == "" {
		panic("empty response")
	}
	ce.Responses = append(ce.Responses, Response{Author: author, Height: height, Text: clean})
}

func (b *Book) get(index int) *CounterExample {
	if index < 1 || index > b.size {
		return nil
	}
	i := index - 1
	return b.chunks[i/chunkSize][i%chunkSize]
}

func copyEntry(ce *CounterExample) CounterExample {
	c := *ce
	c.Responses = append([]Response(nil), ce.Responses...)
	return c
}

// Size returns the number of recorded counter-examples.
func (b *Book) Size() int { return b.size }

// Entry returns a copy of counter-example #index (1-based).
func (b *Book) Entry(index int) (CounterExample, bool) {
	ce := b.get(index)
	if ce == nil {
		return CounterExample{}, false
	}
	return copyEntry(ce), true
}

// Page returns copies of up to limit counter-examples starting at the
// 0-based offset, oldest first.
func (b *Book) Page(offset, limit int) []CounterExample {
	var out []CounterExample
	if offset < 0 || limit <= 0 {
		return out
	}
	for i := offset + 1; i <= b.size && i <= offset+limit; i++ {
		out = append(out, copyEntry(b.get(i)))
	}
	return out
}

// Entries returns copies of all counter-examples, oldest first.
func (b *Book) Entries() []CounterExample { return b.Page(0, b.size) }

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
	if st := b.stats(claimID); st != nil {
		return st.count
	}
	return 0
}

// FirstFor returns the earliest counter-example for claimID.
func (b *Book) FirstFor(claimID string) (CounterExample, bool) {
	st := b.stats(claimID)
	if st == nil {
		return CounterExample{}, false
	}
	return b.Entry(st.first)
}

// PlainText flattens s to one line and escapes characters that markdown
// would interpret, so user-provided text renders literally. '$' is escaped
// because gnoweb (since gno v1.9.0) renders $…$ as math; '&' because it
// would start an HTML entity. Control characters and bidirectional
// overrides are dropped: they could make a response display as something
// other than what was stored.
func PlainText(s string) string {
	var sb strings.Builder
	for _, r := range s {
		switch {
		case r == '\n' || r == '\r' || r == '\t':
			sb.WriteByte(' ')
			continue
		case r < 0x20 || (r >= 0x7f && r <= 0x9f) || isBidiControl(r):
			continue
		}
		switch r {
		case '\\', '`', '*', '_', '[', ']', '(', ')', '<', '>', '#', '|', '!', '~', '{', '}', '$', '&':
			sb.WriteByte('\\')
			sb.WriteRune(r)
		default:
			sb.WriteRune(r)
		}
	}
	return sb.String()
}

// isBidiControl reports the invisible characters that reorder text:
// marks, embeddings, overrides and isolates, plus the zero-width no-break
// space.
func isBidiControl(r rune) bool {
	return r == 0x061c || r == 0x200e || r == 0x200f || (r >= 0x202a && r <= 0x202e) ||
		(r >= 0x2066 && r <= 0x2069) || r == 0xfeff
}

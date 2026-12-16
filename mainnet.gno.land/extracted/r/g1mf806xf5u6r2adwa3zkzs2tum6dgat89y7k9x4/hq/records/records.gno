// Package records is the Envydia HQ record store: badge logs, door logs,
// file-vault entries. Every case in ARIA Was Here keeps its evidence here.
//
// The rule that makes the game work: only code can change this realm's
// data, and every change is written to a trail that names the whole chain
// of callers. A realm can lie about why it changed a record. It cannot
// hide that it did.
package records

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Entry is one line of the trail. Entries are never edited or deleted.
type Entry struct {
	Seq    int
	Height int64
	Case   string
	Key    string
	Old    string
	New    string
	Chain  []string // callers, nearest first: writer realm, its caller, ..., signer
	Note   string   // the reason the writer gave; may be a lie
}

// Writer returns the realm that called records directly.
func (e Entry) Writer() string {
	if len(e.Chain) == 0 {
		return ""
	}
	return e.Chain[0]
}

// Behind returns the realm that called the writer, if any (the realm "behind" it).
func (e Entry) Behind() string {
	if len(e.Chain) < 3 {
		return ""
	}
	return e.Chain[1]
}

var (
	values avl.Tree // caseID + "/" + key -> string
	trail  avl.Tree // padded seq -> *Entry
	byCase avl.Tree // caseID -> []int (seqs)
	seq    int
)

// writers are the realms, in this realm's own namespace, allowed to write.
var writers = []string{"facilities", "aria"}

// selfPath is this realm's own package path, remembered on the first write so
// Render can link to case pages with a full /r/ path.
var selfPath string

// MaxValueLen keeps records short; long evidence lives off chain.
const MaxValueLen = 160

// Set changes one record of a case. Only allowed writer realms may call it.
// The full caller chain is captured by the chain itself, not by the caller.
func Set(cur realm, caseID, key, value, note string) int {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	prev := cur.Previous()
	if !isWriter(cur.PkgPath(), prev.PkgPath()) {
		panic("records: only Envydia systems may write records; caller " + describe(prev.PkgPath(), prev.Address()))
	}
	if caseID == "" || key == "" {
		panic("records: case and key are required")
	}
	if selfPath == "" {
		selfPath = cur.PkgPath()
	}
	if len(value) > MaxValueLen || len(note) > MaxValueLen {
		panic("records: value or note too long")
	}

	k := caseID + "/" + key
	old := ""
	if v := values.Get(k); v != nil {
		old = v.(string)
	}
	values.Set(k, value)

	seq++
	e := &Entry{
		Seq:    seq,
		Height: runtime.ChainHeight(),
		Case:   caseID,
		Key:    key,
		Old:    old,
		New:    value,
		Chain:  callerChain(8, prev),
		Note:   note,
	}
	trail.Set(pad(seq), e)

	var seqs []int
	if v := byCase.Get(caseID); v != nil {
		seqs = v.([]int)
	}
	seqs = append(seqs, seq)
	byCase.Set(caseID, seqs)

	chain.Emit("RecordChanged",
		"seq", strconv.Itoa(seq),
		"case", caseID,
		"key", key,
		"writer", e.Writer(),
		"behind", e.Behind(),
	)
	return seq
}

// Get returns the current value of a record ("" if never set).
func Get(caseID, key string) string {
	if v := values.Get(caseID + "/" + key); v != nil {
		return v.(string)
	}
	return ""
}

// GetEntry returns a copy of one trail entry by sequence number.
func GetEntry(n int) (Entry, bool) {
	v := trail.Get(pad(n))
	if v == nil {
		return Entry{}, false
	}
	e := *(v.(*Entry))
	e.Chain = append([]string(nil), e.Chain...)
	return e, true
}

// CaseSeqs returns the trail sequence numbers of a case, oldest first.
func CaseSeqs(caseID string) []int {
	if v := byCase.Get(caseID); v != nil {
		src := v.([]int)
		out := make([]int, len(src))
		copy(out, src)
		return out
	}
	return nil
}

// Count returns how many trail entries exist in total.
func Count() int { return seq }

// TrailJSON returns a case's trail as JSON, for the game client.
func TrailJSON(caseID string) string {
	var b strings.Builder
	b.WriteString("[")
	for i, n := range CaseSeqs(caseID) {
		e, _ := GetEntry(n)
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(entryJSON(e))
	}
	b.WriteString("]")
	return b.String()
}

func entryJSON(e Entry) string {
	var b strings.Builder
	b.WriteString(`{"seq":` + strconv.Itoa(e.Seq))
	b.WriteString(`,"height":` + strconv.FormatInt(e.Height, 10))
	b.WriteString(`,"case":` + strconv.Quote(e.Case))
	b.WriteString(`,"key":` + strconv.Quote(e.Key))
	b.WriteString(`,"old":` + strconv.Quote(e.Old))
	b.WriteString(`,"new":` + strconv.Quote(e.New))
	b.WriteString(`,"note":` + strconv.Quote(e.Note))
	b.WriteString(`,"chain":[`)
	for i, c := range e.Chain {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Quote(c))
	}
	b.WriteString("]}")
	return b.String()
}

// callerChain walks back from the writer realm to the transaction signer.
// (A realm-typed first parameter would make this a crossing function,
// so the depth limit comes first.)
func callerChain(max int, r realm) []string {
	var out []string
	for i := 0; i < max; i++ {
		out = append(out, describe(r.PkgPath(), r.Address()))
		if r.PkgPath() == "" {
			break // reached the signer
		}
		r = r.Previous()
	}
	return out
}

func describe(pkgPath string, addr address) string {
	if pkgPath != "" {
		return pkgPath
	}
	return addr.String()
}

func isWriter(self, caller string) bool {
	ns := namespace(self)
	for _, w := range writers {
		if caller == ns+w {
			return true
		}
	}
	return false
}

// namespace returns "gno.land/r/<ns>/" for a realm path in that namespace.
func namespace(path string) string {
	i := strings.LastIndex(path, "/")
	return path[:i+1]
}

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

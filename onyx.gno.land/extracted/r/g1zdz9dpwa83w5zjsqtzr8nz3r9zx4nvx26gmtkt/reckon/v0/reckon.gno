// Reckon: public, auditable models on Gno.land.
//
// The realm is the database and the access-control layer. The formula language
// lives in the stateless `engine` package, so another realm can import the same
// maths without copying it, and anyone can audit it in one file.
//
// Every exported function that writes takes `cur realm` first. The runtime
// mints that token for the crossing call; the caller is simply cur.Previous().
// Reads take no `cur`, so another realm can call Value or SheetJSON directly.
package reckon

import (
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g1zdz9dpwa83w5zjsqtzr8nz3r9zx4nvx26gmtkt/reckon/engine/v0"
)

// Limits are part of the public contract. They keep gas predictable and make
// a hostile sheet a rejected argument rather than a stalled render.
const (
	// MaxSheets is the most models this realm stores.
	MaxSheets = 100
	// MaxTitle is the longest title accepted, in bytes.
	MaxTitle = 80
	// MaxEditors is the most collaborators one sheet may have.
	MaxEditors = 20
	// realmPath is rewritten by scripts/stage-deploy.mjs at publish time.
	realmPath = "gno.land/r/g1zdz9dpwa83w5zjsqtzr8nz3r9zx4nvx26gmtkt/reckon/v0"
)

// Sheet is one model: a grid owned by an address, editable by its editors.
type Sheet struct {
	ID      int
	Title   string
	Owner   address
	Editors []address
	Book    *engine.Book
	Created int64
	Updated int64
	Writes  int
}

var (
	sheets []*Sheet
	nextID int
)

// ---------------------------------------------------------------------------
// Environment
// ---------------------------------------------------------------------------

func caller(cur realm) address { return cur.Previous().Address() }

func height() int64 { return runtime.ChainHeight() }

// ---------------------------------------------------------------------------
// Writes. Each wrapper is one line: the logic below it takes a plain address
// and height, so it is testable without mocking a realm.
// ---------------------------------------------------------------------------

// NewSheet creates an empty model owned by the caller.
func NewSheet(cur realm, title string) (int, error) {
	return newSheet(caller(cur), title, height())
}

// SetCell writes one cell. A leading '=' makes it a formula, an integer is a
// number, anything else is a text label, and an empty string clears the cell.
//
// The write is atomic: a refused formula leaves the sheet exactly as it was.
func SetCell(cur realm, id int, ref string, input string) error {
	return setCell(id, ref, input, caller(cur), height())
}

// ClearCell removes one cell. It is SetCell with an empty input.
func ClearCell(cur realm, id int, ref string) error {
	return setCell(id, ref, "", caller(cur), height())
}

// Rename changes a sheet's title. Owners and editors may rename.
func Rename(cur realm, id int, title string) error {
	return renameSheet(id, title, caller(cur), height())
}

// GrantEditor lets another address write to a sheet. Owner only, idempotent.
func GrantEditor(cur realm, id int, who address) error {
	if !who.IsValid() {
		return errors.New("editor must be a valid gno address")
	}
	return grantEditor(id, caller(cur), who, height())
}

// RevokeEditor removes an editor. Owner only; the owner cannot be removed.
func RevokeEditor(cur realm, id int, who address) error {
	return revokeEditor(id, caller(cur), who, height())
}

// Fork copies a sheet into a new one owned by the caller. The source keeps its
// own history; the copy is independent from the first write.
func Fork(cur realm, id int) (int, error) {
	return forkSheet(id, caller(cur), height())
}

// NewExample creates a sheet pre-filled with one of the gallery models.
// Kinds: "runway", "grant", "vesting".
func NewExample(cur realm, kind string) (int, error) {
	return newExample(caller(cur), kind, height())
}

// ---------------------------------------------------------------------------
// Internals
// ---------------------------------------------------------------------------

func newSheet(owner address, title string, h int64) (int, error) {
	if len(sheets) >= MaxSheets {
		return -1, errors.New("this realm holds 100 sheets; fork or clear one first")
	}
	title = cleanTitle(title)
	if title == "" {
		title = "Untitled model"
	}
	s := &Sheet{
		ID:      nextID,
		Title:   title,
		Owner:   owner,
		Book:    engine.New(),
		Created: h,
		Updated: h,
	}
	sheets = append(sheets, s)
	nextID++
	return s.ID, nil
}

func setCell(id int, ref, input string, who address, h int64) error {
	s, err := editable(id, who)
	if err != nil {
		return err
	}
	if err := s.Book.Set(ref, input); err != nil {
		return err
	}
	s.Updated = h
	s.Writes++
	return nil
}

func renameSheet(id int, title string, who address, h int64) error {
	s, err := editable(id, who)
	if err != nil {
		return err
	}
	title = cleanTitle(title)
	if title == "" {
		return errors.New("a sheet needs a title")
	}
	s.Title = title
	s.Updated = h
	return nil
}

func grantEditor(id int, by, who address, h int64) error {
	s, err := get(id)
	if err != nil {
		return err
	}
	if s.Owner != by {
		return errors.New("only the owner may change editors")
	}
	if who == s.Owner {
		return nil
	}
	for _, e := range s.Editors {
		if e == who {
			return nil
		}
	}
	if len(s.Editors) >= MaxEditors {
		return errors.New("this sheet already has 20 editors")
	}
	s.Editors = append(s.Editors, who)
	s.Updated = h
	return nil
}

func revokeEditor(id int, by, who address, h int64) error {
	s, err := get(id)
	if err != nil {
		return err
	}
	if s.Owner != by {
		return errors.New("only the owner may change editors")
	}
	if who == s.Owner {
		return errors.New("the owner cannot be removed as an editor")
	}
	for i, e := range s.Editors {
		if e == who {
			s.Editors = append(s.Editors[:i], s.Editors[i+1:]...)
			s.Updated = h
			return nil
		}
	}
	return errors.New("that address is not an editor")
}

func forkSheet(id int, owner address, h int64) (int, error) {
	src, err := get(id)
	if err != nil {
		return -1, err
	}
	nid, err := newSheet(owner, "Copy of "+src.Title, h)
	if err != nil {
		return -1, err
	}
	dst, err := get(nid)
	if err != nil {
		return -1, err
	}
	for _, c := range src.Book.Snapshot() {
		if err := dst.Book.Set(c.Ref, c.Input); err != nil {
			// Cannot happen for a valid source, but roll back rather than
			// leave a half-copied sheet in the index.
			sheets = sheets[:len(sheets)-1]
			nextID--
			return -1, err
		}
	}
	dst.Updated = h
	return nid, nil
}

func editable(id int, who address) (*Sheet, error) {
	s, err := get(id)
	if err != nil {
		return nil, err
	}
	if s.Owner == who {
		return s, nil
	}
	for _, e := range s.Editors {
		if e == who {
			return s, nil
		}
	}
	return nil, errors.New("only the owner or an editor may write to this sheet")
}

func get(id int) (*Sheet, error) {
	if id < 0 || id >= len(sheets) || sheets[id] == nil {
		return nil, errors.New("no sheet with id " + strconv.Itoa(id))
	}
	return sheets[id], nil
}

// ---------------------------------------------------------------------------
// Reads. No `cur`: these do not cross into state, and other realms call them.
// ---------------------------------------------------------------------------

// Count is the number of sheets. Cheap enough to poll.
func Count() int { return len(sheets) }

// Value reads one numeric result from a sheet. The second return value is
// false for a missing cell, a text label, or a formula that is in error.
//
// This is the composition hook: a payroll realm, a grant round, or a client
// can read a published model without copying its formulas.
func Value(id int, ref string) (int64, bool) {
	s, err := get(id)
	if err != nil {
		return 0, false
	}
	return s.Book.Value(ref)
}

// SheetJSON returns one sheet as JSON, including every cell's input, text,
// number and error token. Built by hand: no encoder dependency, and the shape
// is stable for clients.
func SheetJSON(id int) string {
	s, err := get(id)
	if err != nil {
		return `{"error":"no such sheet"}`
	}
	return sheetJSON(s)
}

// SheetsJSON returns every sheet's metadata and cells.
func SheetsJSON() string {
	var b strings.Builder
	b.WriteString(`{"sheets":[`)
	first := true
	for _, s := range sheets {
		if s == nil {
			continue
		}
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(sheetJSON(s))
	}
	b.WriteString(`]}`)
	return b.String()
}

func sheetJSON(s *Sheet) string {
	var b strings.Builder
	b.WriteString(`{"id":`)
	b.WriteString(strconv.Itoa(s.ID))
	b.WriteString(`,"title":`)
	b.WriteString(jsonStr(s.Title))
	b.WriteString(`,"owner":`)
	b.WriteString(jsonStr(s.Owner.String()))
	b.WriteString(`,"editors":[`)
	for i, e := range s.Editors {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jsonStr(e.String()))
	}
	b.WriteString(`]`)
	b.WriteString(`,"created":`)
	b.WriteString(strconv.FormatInt(s.Created, 10))
	b.WriteString(`,"updated":`)
	b.WriteString(strconv.FormatInt(s.Updated, 10))
	b.WriteString(`,"writes":`)
	b.WriteString(strconv.Itoa(s.Writes))
	rows, cols := s.Book.Bounds()
	b.WriteString(`,"rows":`)
	b.WriteString(strconv.Itoa(rows))
	b.WriteString(`,"cols":`)
	b.WriteString(strconv.Itoa(cols))
	b.WriteString(`,"cells":`)
	b.WriteString(cellsJSON(s.Book))
	b.WriteString(`}`)
	return b.String()
}

func cellsJSON(bk *engine.Book) string {
	snap := bk.Snapshot()
	var b strings.Builder
	b.WriteString("[")
	for i, c := range snap {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"ref":`)
		b.WriteString(jsonStr(c.Ref))
		b.WriteString(`,"input":`)
		b.WriteString(jsonStr(c.Input))
		b.WriteString(`,"text":`)
		b.WriteString(jsonStr(c.Text))
		b.WriteString(`,"isText":`)
		b.WriteString(strconv.FormatBool(c.IsText))
		b.WriteString(`,"value":`)
		b.WriteString(strconv.FormatInt(c.Value, 10))
		b.WriteString(`,"error":`)
		b.WriteString(jsonStr(c.Err))
		b.WriteString(`}`)
	}
	b.WriteString("]")
	return b.String()
}

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------

// cleanTitle trims, strips control characters, and clips to MaxTitle bytes
// without cutting a UTF-8 sequence in half.
func cleanTitle(s string) string {
	s = strings.TrimSpace(s)
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '\n' || c == '\r' || c == '\t' {
			b.WriteByte(' ')
			continue
		}
		if c < 0x20 || c == 0x7f {
			continue
		}
		b.WriteByte(c)
	}
	return clip(b.String(), MaxTitle)
}

func clip(s string, n int) string {
	if len(s) <= n {
		return s
	}
	s = s[:n]
	for len(s) > 0 {
		b := s[len(s)-1]
		if b&0xC0 == 0x80 {
			s = s[:len(s)-1]
			continue
		}
		if b >= 0xC0 {
			s = s[:len(s)-1]
		}
		break
	}
	return s
}

func parseID(s string) (int, bool) {
	if s == "" || len(s) > 9 {
		return 0, false
	}
	n := 0
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
		n = n*10 + int(s[i]-'0')
	}
	return n, true
}

const hexDigits = "0123456789abcdef"

func jsonStr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(`\u00`)
				b.WriteByte(hexDigits[c>>4])
				b.WriteByte(hexDigits[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:9] + "..." + s[len(s)-4:]
}

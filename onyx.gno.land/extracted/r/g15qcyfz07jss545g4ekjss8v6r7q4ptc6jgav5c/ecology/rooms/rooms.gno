// Package rooms keeps class rooms for the ecology: a teacher (or anyone) creates a room, shares
// one link, and the entries of the class join it. A room stores only its name, who created it and
// the realm paths of its entries. Its page ranks the entries by the replays of 1980 the chain has
// already played for them, in the clean world (gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecology/v2)
// and the noisy world (gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/replay): it reads their
// BoardJSON when the page is rendered, so a room runs no simulation and costs no generation gas.
//
// Create makes a room; the caller is its creator. Join adds an entry to a room; the room's creator or
// the entry's own author (the address in its path) may add it. A room holds at most MaxEntries.
package rooms

import (
	"chain/runtime"
	"strconv"
	"strings"
	"unicode"
)

const (
	// MaxEntries is the most entries one room holds.
	MaxEntries = 300
	// admin's builder re-entries of the clean league's first entries live under this path in the
	// noisy world (noisy/e/<slug>, same code): a room shows them as the entry's noisy result
	reentry = "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/e/"
)

type room struct {
	ID, Name string
	Creator  address
	Height   int64
	Entries  []string
}

var (
	rooms []*room
	byID  = map[string]int{}
)

// Create makes a room named name (3 to 60 letters, digits, spaces and . , : ; ' ( ) & / + -) and
// returns its id: the name in lower case with dashes, then its number.
func Create(cur realm, name string) string {
	return create(cur.Previous().Address(), name)
}

func create(caller address, name string) string {
	name = strings.TrimSpace(name)
	if err := checkName(name); err != "" {
		panic(err)
	}
	id := slug(name) + "-" + strconv.Itoa(len(rooms)+1)
	r := &room{ID: id, Name: name, Creator: caller, Height: runtime.ChainHeight()}
	byID[id] = len(rooms)
	rooms = append(rooms, r)
	return id
}

// Join adds the entry at path (a realm gno.land/r/<address>/<name>) to room id. The caller must be
// the room's creator or the entry's author.
func Join(cur realm, id, path string) int {
	return join(cur.Previous().Address(), id, path)
}

// JoinMany adds several entries to room id in one transaction: paths separated by commas, spaces or
// new lines. The same rules as Join hold for each; it returns the room's number of entries.
func JoinMany(cur realm, id, paths string) int {
	c, n := cur.Previous().Address(), 0
	for _, p := range strings.FieldsFunc(paths, func(r rune) bool { return r == ',' || unicode.IsSpace(r) }) {
		n = join(c, id, p)
	}
	if n == 0 {
		n = len(get(id).Entries)
	}
	return n
}

func join(c address, id, path string) int {
	r := get(id)
	addr := authorOf(path)
	if addr == "" {
		panic("not an entry's realm path: " + path)
	}
	if c != r.Creator && string(c) != addr {
		panic("only the room's creator or the entry's author may add it")
	}
	for _, e := range r.Entries {
		if e == path {
			return len(r.Entries)
		}
	}
	if len(r.Entries) >= MaxEntries {
		panic("the room is full (" + strconv.Itoa(MaxEntries) + " entries)")
	}
	r.Entries = append(r.Entries, path)
	return len(r.Entries)
}

func get(id string) *room {
	i, ok := byID[id]
	if !ok {
		panic("no room " + id)
	}
	return rooms[i]
}

// RoomJSON returns a room: id, name, creator, the block it was created at, and its entries in the
// order they joined.
func RoomJSON(id string) string {
	r := get(id)
	var b strings.Builder
	b.WriteString("{\"id\":" + strconv.Quote(r.ID) + ",\"name\":" + strconv.Quote(r.Name) + ",\"creator\":" + strconv.Quote(string(r.Creator)) +
		",\"height\":" + strconv.FormatInt(r.Height, 10) + ",\"entries\":[")
	for i, e := range r.Entries {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Quote(e))
	}
	b.WriteString("]}")
	return b.String()
}

// RoomsJSON returns every room's id, name and number of entries, newest first.
func RoomsJSON() string {
	var b strings.Builder
	b.WriteString("[")
	for i := len(rooms) - 1; i >= 0; i-- {
		r := rooms[i]
		if i < len(rooms)-1 {
			b.WriteString(",")
		}
		b.WriteString("{\"id\":" + strconv.Quote(r.ID) + ",\"name\":" + strconv.Quote(r.Name) + ",\"entries\":" + strconv.Itoa(len(r.Entries)) + "}")
	}
	b.WriteString("]")
	return b.String()
}

// Row is one entry of a room with its replays' results: shares in billionths of the population
// (-1: no finished replay in that world yet), ranks out of 16, generation it died out (-1: alive).
type Row struct {
	Path, Name                 string
	Clean, Noisy               int64
	CleanRank, NoisyRank       int
	CleanExtinct, NoisyExtinct int
	NoisyReentry               bool
}

// Rank reads each entry's result from the two boards (BoardJSON of ecology/v2 and noisy/replay) and
// orders the entries: those with both replays first, by the mean of their two end shares; then those
// with one, by that share; then those with none yet, in the order they joined.
func Rank(entries []string, clean, noisy string) []Row {
	rows := make([]Row, 0, len(entries))
	for _, p := range entries {
		x := Row{Path: p, Clean: -1, Noisy: -1, CleanExtinct: -1, NoisyExtinct: -1}
		if h := headOf(clean, p); h != "" && field(h, "done") == "true" {
			x.Name = unq(field(h, "name"))
			x.Clean, x.CleanRank, x.CleanExtinct = nanos(field(h, "share")), atoi(field(h, "rank")), atoi(field(h, "extinctGen"))
		}
		h := headOf(noisy, p)
		if h == "" {
			if h = headOf(noisy, reentry+p[strings.LastIndex(p, "/")+1:]); h != "" {
				x.NoisyReentry = true
			}
		}
		if h != "" && field(h, "done") == "true" {
			if x.Name == "" {
				x.Name = unq(field(h, "name"))
			}
			x.Noisy, x.NoisyRank, x.NoisyExtinct = nanos(field(h, "share")), atoi(field(h, "rank")), atoi(field(h, "extinctGen"))
		}
		rows = append(rows, x)
	}
	// insertion sort: stable, and a room is small
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && better(rows[j], rows[j-1]); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	return rows
}

func worlds(x Row) int {
	n := 0
	if x.Clean >= 0 {
		n++
	}
	if x.Noisy >= 0 {
		n++
	}
	return n
}

func score(x Row) int64 {
	s, n := int64(0), int64(0)
	if x.Clean >= 0 {
		s += x.Clean
		n++
	}
	if x.Noisy >= 0 {
		s += x.Noisy
		n++
	}
	if n == 0 {
		return -1
	}
	return s / n
}

func better(a, b Row) bool {
	if worlds(a) != worlds(b) {
		return worlds(a) > worlds(b)
	}
	return score(a) > score(b)
}

// headOf finds the entry's summary in a BoardJSON: the text from its "id" to the next entry.
func headOf(board, path string) string {
	k := "\"id\":" + strconv.Quote(path) + ","
	i := strings.Index(board, k)
	if i < 0 {
		return ""
	}
	rest := board[i:]
	if j := strings.Index(rest, "\"winner\":"); j >= 0 {
		rest = rest[:j]
	}
	return rest
}

// field returns the raw value of the first "key": in s (up to the next comma or brace).
func field(s, key string) string {
	k := "\"" + key + "\":"
	i := strings.Index(s, k)
	if i < 0 {
		return ""
	}
	v := s[i+len(k):]
	if strings.HasPrefix(v, "\"") {
		for j := 1; j < len(v); j++ {
			if v[j] == '\\' {
				j++
				continue
			}
			if v[j] == '"' {
				return v[:j+1]
			}
		}
		return v
	}
	if j := strings.IndexAny(v, ",}"); j >= 0 {
		return v[:j]
	}
	return v
}

func unq(s string) string {
	u, err := strconv.Unquote(s)
	if err != nil {
		return strings.Trim(s, "\"")
	}
	return u
}

func atoi(s string) int {
	n, err := strconv.Atoi(s)
	if err != nil {
		return -1
	}
	return n
}

// nanos reads a share printed with 9 decimals ("0.141906220") as billionths.
func nanos(s string) int64 {
	i := strings.Index(s, ".")
	if i < 0 {
		n, err := strconv.ParseInt(s, 10, 64)
		if err != nil {
			return -1
		}
		return n * 1000000000
	}
	frac := (s[i+1:] + "000000000")[:9]
	a, e1 := strconv.ParseInt(s[:i], 10, 64)
	f, e2 := strconv.ParseInt(frac, 10, 64)
	if e1 != nil || e2 != nil {
		return -1
	}
	return a*1000000000 + f
}

// pct prints billionths as a percentage with two decimals.
func pct(n int64) string {
	c := (n + 50000) / 100000 // hundredths of a percent
	d := c % 100
	s := strconv.FormatInt(c/100, 10) + "."
	if d < 10 {
		s += "0"
	}
	return s + strconv.FormatInt(d, 10) + "%"
}

func ord(n int) string {
	s := strconv.Itoa(n)
	if n%100 >= 11 && n%100 <= 13 {
		return s + "th"
	}
	switch n % 10 {
	case 1:
		return s + "st"
	case 2:
		return s + "nd"
	case 3:
		return s + "rd"
	}
	return s + "th"
}

func cell(share int64, rank, ext int) string {
	if share < 0 {
		return "not played yet"
	}
	if ext >= 0 {
		return "died out at gen " + strconv.Itoa(ext)
	}
	return ord(rank) + " of 16, " + pct(share)
}

// authorOf returns the address in a realm path gno.land/r/<address>/<name>, or "".
func authorOf(p string) string {
	if !strings.HasPrefix(p, "gno.land/r/g1") || len(p) > 120 {
		return ""
	}
	parts := strings.Split(p[len("gno.land/r/"):], "/")
	if len(parts) < 2 || len(parts[0]) != 40 {
		return ""
	}
	for _, s := range parts {
		if s == "" {
			return ""
		}
		for _, c := range s {
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_') {
				return ""
			}
		}
	}
	return parts[0]
}

func checkName(name string) string {
	n := len([]rune(name))
	if n < 3 || n > 60 {
		return "a room's name has 3 to 60 characters"
	}
	for _, c := range name {
		if !(unicode.IsLetter(c) || unicode.IsDigit(c) || strings.ContainsRune(" .,:;'()&/+-", c)) {
			return "a room's name may hold letters, digits, spaces and . , : ; ' ( ) & / + -"
		}
	}
	return ""
}

func slug(name string) string {
	var b strings.Builder
	dash := false
	for _, c := range strings.ToLower(name) {
		if c >= 'a' && c <= 'z' || c >= '0' && c <= '9' {
			b.WriteRune(c)
			dash = false
		} else if !dash && b.Len() > 0 {
			b.WriteString("-")
			dash = true
		}
		if b.Len() >= 32 {
			break
		}
	}
	s := strings.TrimRight(b.String(), "-")
	if s == "" {
		s = "room"
	}
	return s
}

// md makes a name safe in a markdown table cell.
func md(s string) string {
	var b strings.Builder
	for _, c := range s {
		if strings.ContainsRune("|[]<>*_`\\#", c) {
			b.WriteRune('\\')
		}
		if c == '\n' || c == '\r' {
			c = ' '
		}
		b.WriteRune(c)
	}
	return b.String()
}

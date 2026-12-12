package cast

import (
	"strconv"
	"strings"

	"gno.land/p/nt/seqid/v0"
)

// RealmAddress is the address Rifloo records as the author of every entrance this realm writes.
func RealmAddress() string { return self.String() }

// GetCharacter returns one character as JSON, or "null".
func GetCharacter(id uint64) string {
	v := characters.Get(key(id))
	if v == nil {
		return "null"
	}
	return v.(*Character).JSON()
}

// Cast lists a root's characters in the order they were proposed.
// status filters to "open", "accepted" or "declined"; "" lists them all.
func Cast(rootID uint64, status string, offset, limit int) string {
	return toJSON(castOf(rootID, status, offset, limit))
}

// Recent lists the newest characters across every root.
func Recent(offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	list := []*Character{}
	skipped := 0
	characters.ReverseIterate("", "", func(_ string, v any) bool {
		if skipped < offset {
			skipped++
			return false
		}
		list = append(list, v.(*Character))
		return len(list) >= limit
	})
	return toJSON(list)
}

// Count is the number of characters ever proposed.
func Count() int { return characters.Size() }

func castOf(rootID uint64, status string, offset, limit int) []*Character {
	offset, limit = clampPage(offset, limit)
	prefix := key(rootID) + "/"
	list := []*Character{}
	skipped := 0
	byRoot.Iterate(prefix, prefix+"~", func(_ string, v any) bool {
		c := v.(*Character)
		if status != "" && c.Status != status {
			return false
		}
		if skipped < offset {
			skipped++
			return false
		}
		list = append(list, c)
		return len(list) >= limit
	})
	return list
}

func toJSON(list []*Character) string {
	var b strings.Builder
	b.WriteString("[")
	for i, c := range list {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(c.JSON())
	}
	b.WriteString("]")
	return b.String()
}

// JSON renders a copy of the character; callers never get a pointer into state.
func (c *Character) JSON() string {
	decidedBy := ""
	if c.Status != StatusOpen {
		decidedBy = c.DecidedBy.String()
	}
	return `{"id":` + u64(c.ID) +
		`,"rootId":` + u64(c.RootID) +
		`,"name":` + jstr(c.Name) +
		`,"role":` + jstr(c.Role) +
		`,"bio":` + jstr(c.Bio) +
		`,"proposer":` + jstr(c.Proposer.String()) +
		`,"status":` + jstr(c.Status) +
		`,"reason":` + jstr(c.Reason) +
		`,"decidedBy":` + jstr(decidedBy) +
		`,"passageId":` + u64(c.PassageID) +
		`,"height":` + strconv.FormatInt(c.Height, 10) +
		`,"decidedAt":` + strconv.FormatInt(c.DecidedAt, 10) + `}`
}

// ---- helpers ----

func key(id uint64) string             { return seqid.ID(id).String() }
func rootKey(rootID, id uint64) string { return key(rootID) + "/" + key(id) }
func u64(n uint64) string              { return strconv.FormatUint(n, 10) }
func runes(s string) int               { return len([]rune(s)) }

func clampPage(offset, limit int) (int, int) {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 50 {
		limit = 50
	}
	return offset, limit
}

const hexDigits = "0123456789abcdef"

// jstr returns s as a JSON string literal.
func jstr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch r {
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
			if r < 0x20 {
				b.WriteString(`\u00`)
				b.WriteByte(hexDigits[r>>4])
				b.WriteByte(hexDigits[r&0xF])
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}

func parseUint(s string) (uint64, error) { return strconv.ParseUint(s, 10, 64) }

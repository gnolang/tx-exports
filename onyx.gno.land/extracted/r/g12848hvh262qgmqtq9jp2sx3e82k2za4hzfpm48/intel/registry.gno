package intel

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	maxNameChars = 40
	maxNoteChars = 200
	maxPageLimit = 100
	jsonHexChars = "0123456789abcdef"
)

var (
	// entities maps target.String() -> *Entity.
	entities = avl.NewTree()
	// votes maps (target.String() + ":" + voter.String()) -> "endorse" | "flag".
	votes = avl.NewTree()

	totalEndorsements int64
)

// RegisterLabel registers a new label for target, or updates an existing label
// if and only if unsafe.OriginCaller() is the original Author.
func RegisterLabel(cur realm, target address, name, category, note string) {
	caller := unsafe.OriginCaller()
	if !caller.IsValid() {
		panic("invalid caller address")
	}
	if !target.IsValid() {
		panic("invalid target address")
	}

	cleanName := strings.TrimSpace(name)
	nameChars := countRunes(cleanName)
	if nameChars < 1 || nameChars > maxNameChars {
		panic("name must be between 1 and 40 characters")
	}

	if !IsValidCategory(category) {
		panic("invalid category")
	}

	cleanNote := strings.TrimSpace(note)
	if countRunes(cleanNote) > maxNoteChars {
		panic("note must be at most 200 characters")
	}

	key := target.String()
	height := runtime.ChainHeight()

	if raw := entities.Get(key); raw != nil {
		ent := raw.(*Entity)
		if ent.Author != caller {
			panic("only the original author can update this label")
		}
		ent.Name = cleanName
		ent.Category = category
		ent.Note = cleanNote
		ent.BlockHeight = height
		return
	}

	ent := &Entity{
		Address:      target,
		Name:         cleanName,
		Category:     category,
		Note:         cleanNote,
		Author:       caller,
		Endorsements: 0,
		Flags:        0,
		BlockHeight:  height,
	}
	entities.Set(key, ent)
}

// Endorse increments a registered target entity's endorsement counter.
// Each caller may vote (endorse or flag) at most once per target address.
func Endorse(cur realm, target address) {
	caller := unsafe.OriginCaller()
	if !caller.IsValid() {
		panic("invalid caller address")
	}
	if !target.IsValid() {
		panic("invalid target address")
	}

	key := target.String()
	raw := entities.Get(key)
	if raw == nil {
		panic("target address is not registered")
	}

	voteKey := key + ":" + caller.String()
	if votes.Has(voteKey) {
		panic("caller has already voted on this address")
	}

	votes.Set(voteKey, "endorse")
	ent := raw.(*Entity)
	ent.Endorsements++
	totalEndorsements++
}

// Flag increments a registered target entity's risk flag counter.
// Each caller may vote (endorse or flag) at most once per target address.
func Flag(cur realm, target address) {
	caller := unsafe.OriginCaller()
	if !caller.IsValid() {
		panic("invalid caller address")
	}
	if !target.IsValid() {
		panic("invalid target address")
	}

	key := target.String()
	raw := entities.Get(key)
	if raw == nil {
		panic("target address is not registered")
	}

	voteKey := key + ":" + caller.String()
	if votes.Has(voteKey) {
		panic("caller has already voted on this address")
	}

	votes.Set(voteKey, "flag")
	ent := raw.(*Entity)
	ent.Flags++
}

// GetLabelJSON returns a manually escaped JSON object for addr, or "{}" if not found.
func GetLabelJSON(addr string) string {
	key := strings.TrimSpace(addr)
	if key == "" {
		return "{}"
	}

	raw := entities.Get(key)
	if raw == nil {
		return "{}"
	}

	return encodeEntityJSON(raw.(*Entity))
}

// ListLabelsJSON returns a paginated, manually escaped JSON array of registered entities.
func ListLabelsJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 {
		return "[]"
	}
	if limit > maxPageLimit {
		limit = maxPageLimit
	}
	if offset >= entities.Size() {
		return "[]"
	}

	var b strings.Builder
	b.Grow(256)
	b.WriteByte('[')

	first := true
	entities.IterateByOffset(offset, limit, func(key string, value any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(encodeEntityJSON(value.(*Entity)))
		return false
	})

	b.WriteByte(']')
	return b.String()
}

func encodeEntityJSON(e *Entity) string {
	var b strings.Builder
	b.Grow(256)
	b.WriteString(`{"address":"`)
	b.WriteString(escapeJSON(e.Address.String()))
	b.WriteString(`","name":"`)
	b.WriteString(escapeJSON(e.Name))
	b.WriteString(`","category":"`)
	b.WriteString(escapeJSON(e.Category))
	b.WriteString(`","note":"`)
	b.WriteString(escapeJSON(e.Note))
	b.WriteString(`","author":"`)
	b.WriteString(escapeJSON(e.Author.String()))
	b.WriteString(`","endorsements":`)
	b.WriteString(strconv.FormatInt(e.Endorsements, 10))
	b.WriteString(`,"flags":`)
	b.WriteString(strconv.FormatInt(e.Flags, 10))
	b.WriteString(`,"blockHeight":`)
	b.WriteString(strconv.FormatInt(e.BlockHeight, 10))
	b.WriteByte('}')
	return b.String()
}

// escapeJSON escapes strings according to RFC 8259 without relying on encoding/json.
func escapeJSON(s string) string {
	var b strings.Builder
	b.Grow(len(s))

	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\b':
			b.WriteString(`\b`)
		case '\f':
			b.WriteString(`\f`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(`\u00`)
				b.WriteByte(jsonHexChars[c>>4])
				b.WriteByte(jsonHexChars[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}

	return b.String()
}

func countRunes(s string) int {
	n := 0
	for range s {
		n++
	}
	return n
}
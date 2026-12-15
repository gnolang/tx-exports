// Package wire provides typed event emission and schema descriptor helpers
// for Gno.land realms, wrapping chain.Emit with zero external dependencies.
package wire

import (
	"chain"
	"strconv"
	"strings"
)

// Version identifies the wire schema envelope version.
const Version = "0.1.0"

// Attr represents a typed key-value attribute attached to an emitted GnoEvent.
type Attr struct {
	Key   string
	Value string
}

// Str creates a string event attribute.
func Str(key, val string) Attr {
	return Attr{Key: key, Value: val}
}

// Int creates a base-10 int event attribute.
func Int(key string, val int) Attr {
	return Attr{Key: key, Value: strconv.Itoa(val)}
}

// Int64 creates a base-10 int64 event attribute.
func Int64(key string, val int64) Attr {
	return Attr{Key: key, Value: strconv.FormatInt(val, 10)}
}

// Uint64 creates a base-10 uint64 event attribute.
func Uint64(key string, val uint64) Attr {
	return Attr{Key: key, Value: strconv.FormatUint(val, 10)}
}

// Bool creates a boolean event attribute ("true" or "false").
func Bool(key string, val bool) Attr {
	return Attr{Key: key, Value: strconv.FormatBool(val)}
}

// Addr creates an address event attribute.
func Addr(key string, val address) Attr {
	return Attr{Key: key, Value: val.String()}
}

// Coin creates a formatted chain.Coin attribute (e.g. "1000ugnot").
func Coin(key string, val chain.Coin) Attr {
	return Attr{Key: key, Value: val.String()}
}

// Coins creates a comma-separated chain.Coins attribute.
func Coins(key string, val chain.Coins) Attr {
	return Attr{Key: key, Value: val.String()}
}

// Emit forwards a typed event and its attributes to chain.Emit.
// Panics if eventType is empty or any attribute key is empty.
func Emit(eventType string, attrs ...Attr) {
	if eventType == "" {
		panic("wire: eventType cannot be empty")
	}
	flat := flattenAttrs(attrs)
	chain.Emit(eventType, flat...)
}

func flattenAttrs(attrs []Attr) []string {
	flat := make([]string, 0, len(attrs)*2)
	for _, a := range attrs {
		if a.Key == "" {
			panic("wire: attribute key cannot be empty")
		}
		flat = append(flat, a.Key, a.Value)
	}
	return flat
}

// FieldSpec describes an event attribute name and canonical Gno/Wire type
// (e.g. "string", "uint64", "int64", "bool", "address", "coin", "coins").
type FieldSpec struct {
	Name string
	Type string
}

// EventSpec describes an emitted event type and its attribute schema.
type EventSpec struct {
	Name   string
	Fields []FieldSpec
}

// Field constructs a FieldSpec for use in EventSpec.
func Field(name, typ string) FieldSpec {
	return FieldSpec{Name: name, Type: typ}
}

// Event constructs an EventSpec for use in SchemaJSON.
func Event(name string, fields ...FieldSpec) EventSpec {
	return EventSpec{Name: name, Fields: fields}
}

// SchemaJSON serializes event specifications into deterministic JSON without
// requiring encoding/json, making it cheap to expose via a realm helper or
// store in the Cask directory realm.
func SchemaJSON(realmVersion string, events ...EventSpec) string {
	var b strings.Builder
	b.WriteString(`{"wireVersion":`)
	writeJSONString(&b, Version)
	b.WriteString(`,"realmVersion":`)
	writeJSONString(&b, realmVersion)
	b.WriteString(`,"events":[`)
	for i, ev := range events {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"name":`)
		writeJSONString(&b, ev.Name)
		b.WriteString(`,"fields":[`)
		for j, f := range ev.Fields {
			if j > 0 {
				b.WriteByte(',')
			}
			b.WriteString(`{"name":`)
			writeJSONString(&b, f.Name)
			b.WriteString(`,"type":`)
			writeJSONString(&b, f.Type)
			b.WriteByte('}')
		}
		b.WriteString(`]}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

func writeJSONString(b *strings.Builder, s string) {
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
				const hex = "0123456789abcdef"
				b.WriteByte(hex[c>>4])
				b.WriteByte(hex[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
}

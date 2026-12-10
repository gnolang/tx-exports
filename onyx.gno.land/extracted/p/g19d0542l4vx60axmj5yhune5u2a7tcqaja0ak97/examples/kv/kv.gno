// Package kv is example code for Gage: a tiny key=value list format.
//
//	Format([{"a","1"},{"b","x;y"}]) == `a=1;b=x\;y`
//
// The characters '\', '=' and ';' are escaped with a backslash.
package kv

import (
	"errors"
	"strings"
)

type Pair struct{ Key, Value string }

func escape(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '\\' || c == '=' || c == ';' {
			b.WriteByte('\\')
		}
		b.WriteByte(c)
	}
	return b.String()
}

// Format encodes pairs.
func Format(pairs []Pair) string {
	var b strings.Builder
	for i, p := range pairs {
		if i > 0 {
			b.WriteByte(';')
		}
		b.WriteString(escape(p.Key))
		b.WriteByte('=')
		b.WriteString(escape(p.Value))
	}
	return b.String()
}

// Parse decodes the output of Format.
func Parse(s string) ([]Pair, error) {
	pairs := []Pair{}
	if s == "" {
		return pairs, nil
	}
	var key, cur strings.Builder
	inValue := false
	flush := func() error {
		if !inValue {
			return errors.New("missing '='")
		}
		pairs = append(pairs, Pair{Key: key.String(), Value: cur.String()})
		key.Reset()
		cur.Reset()
		inValue = false
		return nil
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '\\':
			i++
			if i >= len(s) {
				return nil, errors.New("dangling escape")
			}
			cur.WriteByte(s[i])
		case c == '=' && !inValue:
			key.WriteString(cur.String())
			cur.Reset()
			inValue = true
		case c == '=':
			return nil, errors.New("unescaped '=' in value")
		case c == ';':
			if err := flush(); err != nil {
				return nil, err
			}
		default:
			cur.WriteByte(c)
		}
	}
	if err := flush(); err != nil {
		return nil, err
	}
	return pairs, nil
}

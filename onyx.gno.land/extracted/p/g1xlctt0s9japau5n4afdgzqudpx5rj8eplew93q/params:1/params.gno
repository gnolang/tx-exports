// Package params defines how a parametric model describes its adjustable
// inputs (a "schema") and how a room or app references a model with
// chosen values (a "ref"). It is pure logic with no chain dependencies.
//
// Schema format, entries separated by ";":
//
//	name:int:min:max:default
//	name:choice:a|b|c:default
//	name:color:#rrggbb
//
// Ref format:
//
//	id@version?name=value&name=value
//
// Example: bookshelf@2?shelves=4&wood=oak&tint=#8b5a2b
package params

import (
	"errors"
	"strconv"
	"strings"
)

const (
	KindInt    = "int"
	KindChoice = "choice"
	KindColor  = "color"
)

type Spec struct {
	Name    string
	Kind    string
	Min     int
	Max     int
	Options []string
	Default string
}

type Ref struct {
	ID      string
	Version int // 0 means "latest"
	Values  map[string]string
}

// ValidName allows lowercase letters, digits and underscore, max 20 chars.
func ValidName(s string) bool {
	if s == "" || len(s) > 20 {
		return false
	}
	for _, c := range s {
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_'
		if !ok {
			return false
		}
	}
	return true
}

func validHex(s string) bool {
	if len(s) != 7 || s[0] != '#' {
		return false
	}
	for _, c := range s[1:] {
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
		if !ok {
			return false
		}
	}
	return true
}

// ParseSpecs parses a schema string. An empty string means no parameters.
func ParseSpecs(s string) ([]Spec, error) {
	var out []Spec
	if strings.TrimSpace(s) == "" {
		return out, nil
	}
	seen := map[string]bool{}
	for _, part := range strings.Split(s, ";") {
		f := strings.Split(strings.TrimSpace(part), ":")
		if len(f) < 3 {
			return nil, errors.New("bad param: " + part)
		}
		sp := Spec{Name: f[0], Kind: f[1]}
		if !ValidName(sp.Name) {
			return nil, errors.New("bad param name: " + sp.Name)
		}
		if seen[sp.Name] {
			return nil, errors.New("duplicate param: " + sp.Name)
		}
		seen[sp.Name] = true

		switch sp.Kind {
		case KindInt:
			if len(f) != 5 {
				return nil, errors.New("int param needs name:int:min:max:default")
			}
			min, err1 := strconv.Atoi(f[2])
			max, err2 := strconv.Atoi(f[3])
			def, err3 := strconv.Atoi(f[4])
			if err1 != nil || err2 != nil || err3 != nil {
				return nil, errors.New("int param has non-numeric bounds: " + sp.Name)
			}
			if min > max || def < min || def > max {
				return nil, errors.New("int param bounds invalid: " + sp.Name)
			}
			sp.Min, sp.Max, sp.Default = min, max, f[4]
		case KindChoice:
			if len(f) != 4 {
				return nil, errors.New("choice param needs name:choice:a|b|c:default")
			}
			opts := strings.Split(f[2], "|")
			found := false
			for _, o := range opts {
				if !ValidName(o) {
					return nil, errors.New("bad option in " + sp.Name + ": " + o)
				}
				if o == f[3] {
					found = true
				}
			}
			if !found {
				return nil, errors.New("default not in options: " + sp.Name)
			}
			sp.Options, sp.Default = opts, f[3]
		case KindColor:
			if len(f) != 3 || !validHex(f[2]) {
				return nil, errors.New("color param needs name:color:#rrggbb")
			}
			sp.Default = f[2]
		default:
			return nil, errors.New("unknown param kind: " + sp.Kind)
		}
		out = append(out, sp)
	}
	return out, nil
}

// ParseRef parses "id@version?name=value&name=value". The version and the
// query are optional; Version 0 means latest.
func ParseRef(s string) (Ref, error) {
	r := Ref{Values: map[string]string{}}
	base, query := s, ""
	if i := strings.Index(s, "?"); i >= 0 {
		base, query = s[:i], s[i+1:]
	}
	id := base
	if i := strings.Index(base, "@"); i >= 0 {
		id = base[:i]
		v, err := strconv.Atoi(base[i+1:])
		if err != nil || v < 1 {
			return r, errors.New("bad version in ref: " + s)
		}
		r.Version = v
	}
	if !ValidName(id) {
		return r, errors.New("bad model id in ref: " + s)
	}
	r.ID = id
	if query != "" {
		for _, kv := range strings.Split(query, "&") {
			p := strings.SplitN(kv, "=", 2)
			if len(p) != 2 || !ValidName(p[0]) || p[1] == "" {
				return r, errors.New("bad value in ref: " + kv)
			}
			r.Values[p[0]] = p[1]
		}
	}
	return r, nil
}

// Resolve checks values against the schema and returns the full set with
// defaults filled in. Unknown names and out-of-range values are errors.
func Resolve(specs []Spec, values map[string]string) (map[string]string, error) {
	out := map[string]string{}
	for _, sp := range specs {
		out[sp.Name] = sp.Default
	}
	for name, v := range values {
		var sp *Spec
		for i := range specs {
			if specs[i].Name == name {
				sp = &specs[i]
				break
			}
		}
		if sp == nil {
			return nil, errors.New("unknown param: " + name)
		}
		switch sp.Kind {
		case KindInt:
			n, err := strconv.Atoi(v)
			if err != nil || n < sp.Min || n > sp.Max {
				return nil, errors.New("value out of range: " + name)
			}
		case KindChoice:
			found := false
			for _, o := range sp.Options {
				if o == v {
					found = true
				}
			}
			if !found {
				return nil, errors.New("not an allowed option: " + name)
			}
		case KindColor:
			if !validHex(v) {
				return nil, errors.New("bad color: " + name)
			}
		}
		out[name] = v
	}
	return out, nil
}

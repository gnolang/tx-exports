// Package manifest is the fixed "kit" a Commons room uses to describe how it
// should look. A room never ships models or code: it publishes one line of
// data, and a frontend draws the room from its own prop library.
//
// Layout line format:
//
//	theme=library;props=bookshelf,globe;actions=checkin,board
//
// A prop is either a built-in kit name or a pinned reference to an external
// model, "id@version" with optional settings, e.g. "bookshelf@2?shelves=4".
// This package only checks syntax; the frontend resolves references and falls
// back to the default prop when one cannot be found. The package is pure:
// no realm imports, no clock, no state.
package manifest

import (
	"strconv"
	"strings"
)

var Themes = []string{"tavern", "library", "arena", "study", "vault", "market"}

var Props = []string{
	"table", "bookshelf", "globe", "fireplace",
	"chest", "anvil", "dice_table", "banner",
}

var Actions = []string{"checkin", "board", "quest", "reward"}

const (
	DefaultTheme = "tavern"
	DefaultProp  = "table"
	MaxProps     = 6
	maxRefValue  = 20
)

// Layout is a room's self-description.
type Layout struct {
	Theme   string
	Props   []string
	Actions []string
}

func contains(list []string, v string) bool {
	for _, x := range list {
		if x == v {
			return true
		}
	}
	return false
}

// validName allows lowercase letters, digits and underscore, 1-20 chars.
func validName(s string) bool {
	if s == "" || len(s) > 20 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_'
		if !ok {
			return false
		}
	}
	return true
}

// validRefValue allows letters, digits, underscore and '#' (for colors).
func validRefValue(s string) bool {
	if s == "" || len(s) > maxRefValue {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == '_' || c == '#'
		if !ok {
			return false
		}
	}
	return true
}

// isLibraryRef reports whether p is "id@version" or
// "id@version?name=value&name=value". The version is required so a room
// always points at one immutable version.
func isLibraryRef(p string) bool {
	base, query := p, ""
	hasQuery := false
	if i := strings.Index(p, "?"); i >= 0 {
		base, query, hasQuery = p[:i], p[i+1:], true
	}
	at := strings.Index(base, "@")
	if at < 1 || !validName(base[:at]) {
		return false
	}
	v, err := strconv.Atoi(base[at+1:])
	if err != nil || v < 1 {
		return false
	}
	if !hasQuery {
		return true
	}
	if query == "" {
		return false
	}
	for _, kv := range strings.Split(query, "&") {
		parts := strings.SplitN(kv, "=", 2)
		if len(parts) != 2 || !validName(parts[0]) || !validRefValue(parts[1]) {
			return false
		}
	}
	return true
}

// Sanitize returns a valid Layout. Unknown values fall back to defaults, so
// a bad manifest can never break the scene.
func Sanitize(l Layout) Layout {
	out := Layout{Theme: l.Theme}
	if !contains(Themes, out.Theme) {
		out.Theme = DefaultTheme
	}
	for _, p := range l.Props {
		if len(out.Props) >= MaxProps {
			break
		}
		if !contains(Props, p) && !isLibraryRef(p) {
			p = DefaultProp
		}
		out.Props = append(out.Props, p)
	}
	for _, a := range l.Actions {
		if contains(Actions, a) && !contains(out.Actions, a) {
			out.Actions = append(out.Actions, a)
		}
	}
	return out
}

// String serializes a sanitized Layout as one line.
func (l Layout) String() string {
	s := Sanitize(l)
	return "theme=" + s.Theme +
		";props=" + strings.Join(s.Props, ",") +
		";actions=" + strings.Join(s.Actions, ",")
}

// Parse reads a layout line. Unknown keys and malformed parts are ignored.
func Parse(s string) Layout {
	var l Layout
	for _, part := range strings.Split(s, ";") {
		kv := strings.SplitN(strings.TrimSpace(part), "=", 2)
		if len(kv) != 2 {
			continue
		}
		switch kv[0] {
		case "theme":
			l.Theme = kv[1]
		case "props":
			if kv[1] != "" {
				l.Props = strings.Split(kv[1], ",")
			}
		case "actions":
			if kv[1] != "" {
				l.Actions = strings.Split(kv[1], ",")
			}
		}
	}
	return l
}

// Normalize parses and re-serializes a layout line, replacing anything
// invalid with defaults. Realms store the normalized form.
func Normalize(s string) string {
	return Parse(s).String()
}

// Package catalog is an owner-curated list of Gno realms.
package catalog

import (
	"strings"
	"unicode"
	"unicode/utf8"

	"gno.land/p/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/apijson/v0"
	"gno.land/p/nt/avl/v0"
)

const (
	owner          address = "g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6"
	realmPrefix            = "gno.land/r/"
	maxPathBytes           = 240
	maxDescription         = 256
	maxEntries             = 64
)

// The zero tree is empty. Each key is the full realm path and each value is its description.
var entries avl.Tree

// AddEntry adds a new realm to the catalog.
func AddEntry(cur realm, realmPath, description string) {
	requireOwner(cur)
	validateRealmPath(realmPath)
	validateDescription(description)
	if entries.Has(realmPath) {
		panic("catalog entry already exists")
	}
	if entries.Size() >= maxEntries {
		panic("catalog is full")
	}
	entries.Set(realmPath, description)
}

// UpdateEntry replaces the description of an existing catalog entry.
func UpdateEntry(cur realm, realmPath, description string) {
	requireOwner(cur)
	validateRealmPath(realmPath)
	validateDescription(description)
	if !entries.Has(realmPath) {
		panic("catalog entry is missing")
	}
	entries.Set(realmPath, description)
}

// RemoveEntry removes an existing realm from the catalog.
func RemoveEntry(cur realm, realmPath string) {
	requireOwner(cur)
	validateRealmPath(realmPath)
	if !entries.Has(realmPath) {
		panic("catalog entry is missing")
	}
	entries.Remove(realmPath)
}

// Count returns the current number of catalog entries.
func Count() int64 {
	return int64(entries.Size())
}

// Render serves a Markdown catalog and a paginated entries API.
func Render(path string) string {
	route, matched, err := apijson.ParseRoute(path)
	if !matched {
		return renderMarkdown()
	}
	if err != nil {
		return apijson.Envelope(apijson.String(err.Error()), "")
	}
	if route.Name != "entries" {
		return apijson.Envelope(apijson.String("unknown API route"), "")
	}
	page, err := apijson.Page(&entries, route.Cursor, route.Limit, encodeEntry)
	if err != nil {
		return apijson.Envelope(apijson.String(err.Error()), "")
	}
	return page
}

func encodeEntry(realmPath string, value any) (apijson.Value, error) {
	return apijson.Object(
		apijson.Field{Name: "realm", Value: apijson.String(realmPath)},
		apijson.Field{Name: "description", Value: apijson.String(value.(string))},
	)
}

func renderMarkdown() string {
	const heading = "# Typeglass Realm Catalog"
	if entries.Size() == 0 {
		return heading + "\n\nNo realms have been added."
	}
	var out strings.Builder
	out.WriteString(heading + "\n")
	entries.Iterate("", "", func(path string, value any) bool {
		out.WriteString("\n- [" + path + "](" + path[len("gno.land"):] + ") — ")
		for _, c := range value.(string) {
			if strings.ContainsRune("\\*_<>[]\x60&~!|", c) {
				out.WriteByte('\\')
			}
			out.WriteRune(c)
		}
		return false
	})
	return out.String()
}

func requireOwner(cur realm) {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	if cur.Previous().Address() != owner {
		panic("catalog owner required")
	}
}

func validateRealmPath(path string) {
	if len(path) > maxPathBytes || !strings.HasPrefix(path, realmPrefix) ||
		strings.HasSuffix(path, "_test") || strings.HasSuffix(path, "_filetest") {
		panic("invalid realm path")
	}
	for _, segment := range strings.Split(path[len(realmPrefix):], "/") {
		if !validPathSegment(segment) {
			panic("invalid realm path")
		}
	}
}

// Match the pinned Gno path-segment grammar without rewriting the input.
func validPathSegment(segment string) bool {
	if len(segment) == 0 || segment[0] < 'a' || segment[0] > 'z' {
		return false
	}
	separator := false
	for i := 1; i < len(segment); i++ {
		c := segment[i]
		switch {
		case c >= 'a' && c <= 'z' || c >= '0' && c <= '9':
			separator = false
		case (c == '-' || c == '_') && !separator:
			separator = true
		default:
			return false
		}
	}
	return !separator
}

func validateDescription(description string) {
	if len(description) > maxDescription || !utf8.ValidString(description) || strings.TrimSpace(description) == "" {
		panic("invalid entry description")
	}
	for _, c := range description {
		if !unicode.IsPrint(c) {
			panic("invalid entry description")
		}
	}
}

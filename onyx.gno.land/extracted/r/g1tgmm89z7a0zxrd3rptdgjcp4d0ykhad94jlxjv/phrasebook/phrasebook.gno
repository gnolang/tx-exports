// Package phrasebook maps Gno error text and Go habits to the reason and a fix.
package phrasebook

import (
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

type Entry struct {
	Slug    string
	Match   []string // substrings of the error text, all lowercase
	Go      string   // what a Go developer expects
	Gno     string   // what Gno does instead, and why
	Fix     string   // the corrected code
}

var entries = avl.NewTree()

func add(e *Entry) { entries.Set(e.Slug, e) }

func init() {
	add(&Entry{
		Slug:  "avl-get-one-value",
		Match: []string{"assignment mismatch: 2 variables but", ".get returns 1 value"},
		Go:    "A map lookup gives two values: v, ok := m[k].",
		Gno:   "avl.Tree.Get returns one value, nil when the key is missing. Check for nil instead of ok.",
		Fix:   "v := tree.Get(k)\nif v == nil { /* missing */ }",
	})
	add(&Entry{
		Slug:  "pkg-name-path",
		Match: []string{"does not match path element"},
		Go:    "A Go package name can differ from its directory.",
		Gno:   "On chain, the package name must equal the last element of its path.",
		Fix:   "path gno.land/r/you/probe needs `package probe`",
	})
	add(&Entry{
		Slug:  "fee-per-gas",
		Match: []string{"insufficient fees", "as block gas price"},
		Go:    "No gas in Go.",
		Gno:   "The fee must cover the gas you ask for: at least 1 ugnot per 1000 gas.",
		Fix:   "-gas-wanted 15000000 needs -gas-fee 15000ugnot or more",
	})
}

// Lookup returns the matching entries for an error message.
func Lookup(errText string) string {
	t := strings.ToLower(errText)
	out := ""
	entries.Iterate("", "", func(_ string, v any) bool {
		e := v.(*Entry)
		for _, m := range e.Match {
			if strings.Contains(t, m) {
				out += ufmt.Sprintf("## %s\nIn Go: %s\nIn Gno: %s\nFix:\n```go\n%s\n```\n\n", e.Slug, e.Go, e.Gno, e.Fix)
				break
			}
		}
		return false
	})
	if out == "" {
		return "No match yet."
	}
	return out
}

func Render(path string) string {
	if path != "" {
		return Lookup(path)
	}
	return "# Phrasebook\nPaste a Gno error after the colon in the URL, or call Lookup."
}

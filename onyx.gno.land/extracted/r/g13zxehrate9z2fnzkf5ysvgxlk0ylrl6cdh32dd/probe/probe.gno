// Package probe checks, on onyx, the platform features a later realm needs:
// approval of a package importing avl, a wallet-less form, a refused call,
// and a Render that recovers from a panic. It reveals nothing else.
package probe

import (
	"chain/runtime"
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

var notes avl.Tree // key: 8-digit id -> note text

// Count returns how many letters a-z the text has, or a refusal.
func Count(text string) string {
	for i := 0; i < len(text); i++ {
		if text[i] < 'a' || text[i] > 'z' {
			return "REFUSED: byte " + strconv.Itoa(i+1) + " is not a letter a-z"
		}
	}
	return "OK: " + strconv.Itoa(len(text)) + " letters"
}

// Note stores a lowercase word. Anything else panics, so the tx is refused.
func Note(cur realm, text string) int {
	if text == "" || strings.HasPrefix(Count(text), "REFUSED") {
		panic("REFUSED: a note is one or more letters a-z")
	}
	id := notes.Size() + 1
	s := strconv.Itoa(id)
	notes.Set(strings.Repeat("0", 8-len(s))+s, text+" @"+strconv.FormatInt(runtime.ChainHeight(), 10))
	return id
}

func Render(path string) (page string) {
	defer func() {
		if recover() != nil {
			page = "# Recovered\n\nThe page panicked and recover() caught it.\n"
		}
	}()
	route, query, _ := strings.Cut(path, "?")
	switch route {
	case "count":
		q, _ := url.ParseQuery(query)
		return "# Count\n\n" + Count(q.Get("text")) + "\n"
	case "boom":
		var xs []int
		return strconv.Itoa(xs[len(route)]) // index out of range, on purpose
	}
	return "# Probe\n\n" + strconv.Itoa(notes.Size()) + " notes.\n\n" +
		"<gno-form path=\"count\">\n<gno-textarea name=\"text\" rows=\"2\" value=\"\" />\n</gno-form>\n"
}

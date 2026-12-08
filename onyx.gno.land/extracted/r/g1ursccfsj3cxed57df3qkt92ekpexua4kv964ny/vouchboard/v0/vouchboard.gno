// Package vouchboard is a demo app built on Assay: a message board where only
// addresses vouched for by a trusted issuer may post.
//
// The whole integration with Assay is one line inside PostMessage:
//
//	assay.Require(author, schema, trusted)
//
// The board owner decides which issuers to trust; Assay stores the claims.
package vouchboard

import (
	"chain"
	"strconv"

	"gno.land/p/nt/avl/v0"

	assay "gno.land/r/g1ursccfsj3cxed57df3qkt92ekpexua4kv964ny/assay/v0"
)

const (
	schema     = "kyc-basic" // the Assay claim this board requires
	maxTextLen = 280
	maxTrusted = 10
)

// Entry is one message on the board.
type Entry struct {
	ID     int
	Author address
	Text   string
}

var (
	owner   = address("g1ursccfsj3cxed57df3qkt92ekpexua4kv964ny")
	trusted = []address{owner} // issuers whose claims this board accepts
	posts   = avl.NewTree()    // zero-padded id -> *Entry
	nextID  = 1
)

// PostMessage adds a message. It aborts unless the caller holds a valid claim
// under the board's schema from one of the trusted issuers.
func PostMessage(cur realm, text string) {
	author := cur.Previous().Address()

	assay.Require(author, schema, trusted) // the one-line gate

	if len(text) == 0 || len(text) > maxTextLen {
		panic("message must be 1 to 280 characters")
	}

	id := nextID
	nextID++
	posts.Set(padID(id), &Entry{ID: id, Author: author, Text: text})
	chain.Emit("Posted",
		"id", strconv.Itoa(id),
		"author", author.String(),
	)
}

// AddTrustedIssuer lets the owner accept claims from one more issuer.
func AddTrustedIssuer(cur realm, issuer address) {
	if cur.Previous().Address() != owner {
		panic("only the owner can change trusted issuers")
	}
	if !issuer.IsValid() {
		panic("invalid issuer address")
	}
	for _, t := range trusted {
		if t == issuer {
			return
		}
	}
	if len(trusted) >= maxTrusted {
		panic("too many trusted issuers (max 10)")
	}
	trusted = append(trusted, issuer)
	chain.Emit("TrustedIssuerAdded", "issuer", issuer.String())
}

// TrustedIssuers returns a copy of the accepted issuers.
func TrustedIssuers() []address {
	out := make([]address, len(trusted))
	copy(out, trusted)
	return out
}

// Render is the board's web page.
func Render(path string) string {
	out := "# Vouchboard\n\n"
	out += "A demo app built on Assay. Only addresses holding a valid `" + schema + "` "
	out += "claim from a trusted issuer can post.\n\n"

	out += "Trusted issuers:\n"
	for _, t := range trusted {
		out += "- " + t.String() + "\n"
	}

	out += "\n## Latest messages\n\n"
	if posts.Size() == 0 {
		return out + "_No messages yet._\n"
	}
	posts.ReverseIterateByOffset(0, 20, func(key string, v any) bool {
		e := v.(*Entry)
		out += "- **" + e.Author.String() + "**: " + e.Text + "\n"
		return false
	})
	return out
}

// padID makes ids sort in numeric order as string keys.
func padID(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

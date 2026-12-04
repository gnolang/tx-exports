// Package guestbook is a public guestbook: anyone can sign it with a short
// message, and each entry keeps who signed, what they wrote and the block
// height it was signed at. It holds no coins and has no admin.
package guestbook

import (
	"chain/runtime"
	"strconv"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// MaxMessage is the longest message accepted, in characters.
const MaxMessage = 280

// How many entries Render shows.
const shown = 20

type entry struct {
	signer  address
	message string
	height  int64
}

// entries is keyed by a zero-padded sequence number, so key order is
// signing order.
var entries avl.Tree

func key(i int) string {
	s := strconv.Itoa(i)
	return strings.Repeat("0", 10-len(s)) + s
}

// Sign adds an entry signed by the caller. The message is trimmed and must
// be 1 to 280 characters. It returns the new entry's number (from 1).
func Sign(cur realm, message string) int {
	message = strings.TrimSpace(message)
	if message == "" {
		panic("guestbook: the message is empty")
	}
	if !utf8.ValidString(message) {
		panic("guestbook: the message is not valid text")
	}
	if utf8.RuneCountInString(message) > MaxMessage {
		panic("guestbook: the message is longer than 280 characters")
	}
	n := entries.Size() + 1
	entries.Set(key(n), entry{signer: cur.Previous().Address(), message: message, height: runtime.ChainHeight()})
	return n
}

// Count reports how many entries the guestbook has.
func Count() int {
	return entries.Size()
}

// EntryAt returns entry number n (from 1): who signed it, the message, and
// the block height.
func EntryAt(n int) (signer address, message string, height int64) {
	v := entries.Get(key(n))
	if v == nil {
		panic("guestbook: no entry " + strconv.Itoa(n))
	}
	e := v.(entry)
	return e.signer, e.message, e.height
}

// Render lists the newest 20 entries, newest first.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Guestbook\n\n")
	if entries.Size() == 0 {
		b.WriteString("No entries yet. Be the first to sign.\n")
		return b.String()
	}
	b.WriteString(strconv.Itoa(entries.Size()) + " entries. The newest " + strconv.Itoa(shown) + ", newest first:\n\n")
	count := 0
	entries.ReverseIterate("", "", func(_ string, value any) bool {
		e := value.(entry)
		b.WriteString("- **" + e.signer.String() + "** (block " + strconv.FormatInt(e.height, 10) + "): " + sanitize.InlineText(e.message) + "\n")
		count++
		return count >= shown
	})
	return b.String()
}

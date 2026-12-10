// Package guestbook (v2) is the smallest useful Totient integration: one
// entry per Google account. It shows both ways a realm can trust a Totient
// identity.
//
//  1. Sign: no wallet. The visitor's browser session key signs the action,
//     a relayer pays gas, and totient.Authorize returns the identity.
//  2. SignWithWallet: the visitor calls from a wallet linked to their Google
//     identity (totient.LinkWallet), and totient.IdentityOf maps the caller.
//
// Both paths write to the same entry, so one person cannot sign twice by
// switching paths. v2 uses totient/v2, emits events, refuses characters that
// disguise text, sanitizes Render and pages it. See docs/INTEGRATE.md.
package guestbook

import (
	"chain"
	"strconv"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	totient "gno.land/r/nym-totient000/totient/v2"
)

const (
	maxLen  = 140
	perPage = 25
)

type entry struct {
	Identity string
	Message  string
	Seq      int // order of first signing
}

var (
	entries avl.Tree // identity -> *entry
	order   avl.Tree // zero-padded seq -> identity
	nextSeq int
)

// SignAction is the action string a session key signs for Sign.
func SignAction(message string) string {
	return "guestbook:" + message
}

// Sign writes message as the entry of the session's Google identity. The
// session key must have signed SignAction(message) with its next sequence
// number; Authorize checks that and burns the sequence number.
func Sign(cur realm, message, sessionPubHex string, seq int64, sigHex string) string {
	message = mustText(message)
	id := totient.Authorize(cross(cur), sessionPubHex, SignAction(message), seq, sigHex)
	write(id, message, "session")
	return id
}

// SignWithWallet writes message as the entry of the Google identity linked
// to the calling wallet.
func SignWithWallet(cur realm, message string) string {
	message = mustText(message)
	id, ok := totient.IdentityOf(cur.Previous().Address())
	if !ok {
		panic("guestbook: this wallet is not linked to a Google identity")
	}
	write(id, message, "wallet")
	return id
}

func write(id, message, via string) {
	if v := entries.Get(id); v != nil {
		v.(*entry).Message = message
	} else {
		nextSeq++
		entries.Set(id, &entry{Identity: id, Message: message, Seq: nextSeq})
		order.Set(pad(nextSeq), id)
	}
	chain.Emit("Signed", "identity", id, "via", via)
}

// Entry returns the message signed by identity.
func Entry(identity string) (string, bool) {
	v := entries.Get(identity)
	if v == nil {
		return "", false
	}
	return v.(*entry).Message, true
}

// Count is the number of distinct Google identities that signed.
func Count() int {
	return entries.Size()
}

// JSON lists up to limit entries (newest first) starting at offset, as
// [{"identity":...,"message":...}], for apps.
func JSON(offset, limit int) string {
	if limit < 1 || limit > 100 {
		limit = 100
	}
	if offset < 0 {
		offset = 0
	}
	out := "["
	first := true
	order.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		e := entries.Get(v.(string)).(*entry)
		if !first {
			out += ","
		}
		first = false
		out += `{"identity":` + jsonString(e.Identity) + `,"message":` + jsonString(e.Message) + `}`
		return false
	})
	return out + "]"
}

// mustText trims s and refuses empty or long text, invalid UTF-8, C0/C1
// controls, bidi overrides and zero-width characters.
func mustText(s string) string {
	s = strings.TrimSpace(s)
	if s == "" || len(s) > maxLen || !utf8.ValidString(s) {
		panic("guestbook: message must be 1 to 140 bytes of UTF-8")
	}
	for _, c := range s {
		if c < 0x20 || (c >= 0x7f && c <= 0x9f) {
			panic("guestbook: message must not contain control characters")
		}
		if (c >= 0x200b && c <= 0x200f) || (c >= 0x202a && c <= 0x202e) || (c >= 0x2066 && c <= 0x2069) || c == 0xfeff {
			panic("guestbook: message must not contain invisible or direction-changing characters")
		}
	}
	return s
}

// Render lists entries newest first, 25 per page; the path is the page
// number ("" or "1" for the first).
func Render(path string) string {
	page := 1
	if path != "" {
		n, err := strconv.Atoi(path)
		if err != nil || n < 1 {
			return "# Guestbook\n\nNo such page.\n"
		}
		page = n
	}
	var b strings.Builder
	b.WriteString("# Guestbook\n\nOne entry per Google account, checked on chain by Totient. " +
		strconv.Itoa(entries.Size()) + " entries.\n\n")
	if entries.Size() == 0 {
		b.WriteString("No entries yet.\n")
		return b.String()
	}
	order.ReverseIterateByOffset((page-1)*perPage, perPage, func(_ string, v any) bool {
		e := entries.Get(v.(string)).(*entry)
		b.WriteString("- `" + e.Identity[:12] + "…` " + sanitize.InlineText(e.Message) + "\n")
		return false
	})
	pages := (entries.Size() + perPage - 1) / perPage
	if page > 1 {
		b.WriteString("\n[newer](/r/nym-totient000/totient/guestbook/v2:" + strconv.Itoa(page-1) + ")")
	}
	if page < pages {
		b.WriteString("\n[older](/r/nym-totient000/totient/guestbook/v2:" + strconv.Itoa(page+1) + ")")
	}
	return b.String()
}

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

// jsonString quotes s as a JSON string.
func jsonString(s string) string {
	const hexd = "0123456789abcdef"
	out := make([]byte, 0, len(s)+2)
	out = append(out, '"')
	for _, r := range s {
		switch {
		case r == '"' || r == '\\':
			out = append(out, '\\', byte(r))
		case r < 0x20 || r == 0x7f:
			out = append(out, '\\', 'u', '0', '0', hexd[r>>4], hexd[r&0xf])
		default:
			out = append(out, string(r)...)
		}
	}
	return string(append(out, '"'))
}

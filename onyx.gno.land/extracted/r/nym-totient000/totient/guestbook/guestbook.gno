// Package guestbook is the smallest useful Totient integration: one entry per
// Google account. It shows both ways a realm can trust a Totient identity.
//
//  1. Sign: no wallet. The visitor's browser session key signs the action,
//     a relayer pays gas, and totient.Authorize returns the identity.
//  2. SignWithWallet: the visitor calls from a wallet they linked to their
//     Google identity, and totient.IdentityOf maps the caller to it.
//
// Both paths write to the same entry, so one person cannot sign twice by
// switching paths. See docs/INTEGRATE.md.
package guestbook

import (
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	totient "gno.land/r/nym-totient000/totient/v1"
)

const maxLen = 140

var entries avl.Tree // identity -> message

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
	entries.Set(id, message)
	return id
}

// SignWithWallet writes message as the entry of the Google identity linked
// to the calling wallet (see totient.LinkAddress).
func SignWithWallet(cur realm, message string) string {
	message = mustText(message)
	id, ok := totient.IdentityOf(cur.Previous().Address())
	if !ok {
		panic("guestbook: this wallet is not linked to a Google identity")
	}
	entries.Set(id, message)
	return id
}

// Entry returns the message signed by identity.
func Entry(identity string) (string, bool) {
	v := entries.Get(identity)
	if v == nil {
		return "", false
	}
	return v.(string), true
}

// Count is the number of distinct Google identities that signed.
func Count() int {
	return entries.Size()
}

func mustText(s string) string {
	s = strings.TrimSpace(s)
	if s == "" || len(s) > maxLen || !utf8.ValidString(s) {
		panic("guestbook: message must be 1 to 140 bytes of UTF-8")
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			panic("guestbook: message must not contain control characters")
		}
	}
	return s
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Guestbook\n\nOne entry per Google account, checked on chain by Totient.\n\n")
	if entries.Size() == 0 {
		b.WriteString("No entries yet.\n")
		return b.String()
	}
	entries.Iterate("", "", func(id string, v any) bool {
		msg := strings.NewReplacer("|", "\\|", "<", "&lt;", ">", "&gt;", "`", "\\`").Replace(v.(string))
		b.WriteString("- `" + id[:12] + "…` " + msg + "\n")
		return false
	})
	return b.String()
}

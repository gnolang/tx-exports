// Package tavernbook is the demo project for Comped: a guest book anyone can
// sign with one short line. Newcomers sign it with no GNOT; the project's
// sponsor realm pays the fee and the storage.
package tavernbook

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"

	"gno.land/r/g1lgewvk845mr04qdegs72k28qksfwhefka4k26c/comped/sponsor"
)

const maxLine = 140

// entries is keyed by a zero-padded counter. Each value is one compact
// string, "author|unix seconds|line", to keep the storage paid per line low.
var (
	entries = avl.NewTree()
	count   int
)

func key(i int) string {
	s := strconv.Itoa(i)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

// Sign adds one line to the book. When the signer's call was paid by a
// Comped grant, it tells the sponsor realm the call ran.
func Sign(cur realm, line string) {
	line = strings.TrimSpace(line)
	if line == "" {
		panic("tavernbook: write something")
	}
	if len(line) > maxLine {
		panic("tavernbook: keep it under 140 bytes")
	}
	if strings.ContainsAny(line, "\n\r|<>[]`*_#!\\") {
		panic("tavernbook: plain text on one line, please")
	}
	author := cur.Previous().Address()
	entries.Set(key(count), author.String()+"|"+strconv.FormatInt(time.Now().Unix(), 10)+"|"+line)
	count++
	if sponsor.HasOpenGrant(author) && sponsor.CanConfirm(cur.PkgPath()) {
		sponsor.Confirm(cross(cur), author)
	}
}

// Count is the number of lines signed.
func Count() int { return count }

// Render shows the latest lines, newest first.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Tavern Book\n\n")
	b.WriteString("Sign with one line. First-timers with an empty wallet: the house covers it. See the tab at [sponsor](/r/g1lgewvk845mr04qdegs72k28qksfwhefka4k26c/comped/sponsor).\n\n")
	if count == 0 {
		b.WriteString("Nobody has signed yet.\n")
		return b.String()
	}
	entries.ReverseIterateByOffset(0, 50, func(_ string, v any) bool {
		parts := strings.SplitN(v.(string), "|", 3)
		a := parts[0]
		sec, _ := strconv.ParseInt(parts[1], 10, 64)
		b.WriteString("- **" + a[:8] + "..." + a[len(a)-4:] + "**, " + time.Unix(sec, 0).UTC().Format("Jan 2 15:04") + ": " + parts[2] + "\n")
		return false
	})
	return b.String()
}

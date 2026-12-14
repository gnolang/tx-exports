package growth

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
)

// Canon is one line per drawn thing. The browser prints the same lines
// (prototype/first-frame/check.mjs) and the hashes are compared in the tests.
func Canon(g Grown) string {
	var b strings.Builder
	line := func(s string) {
		if b.Len() > 0 {
			b.WriteString("\n")
		}
		b.WriteString(s)
	}
	for _, s := range g.Segments {
		line("s " + it(s.Wood) + " " + it(s.ID) + " " + it(s.X0) + " " + it(s.Y0) + " " + it(s.CX) + " " + it(s.CY) + " " + it(s.X1) + " " + it(s.Y1) + " " + it(s.W0) + " " + it(s.W1))
	}
	for _, f := range g.Flowers {
		line("f " + it(f.Wood) + " " + it(f.X) + " " + it(f.Y) + " " + it(f.Size) + " " + it(f.Rot) + " " + it(f.Kind))
	}
	for _, l := range g.Leaves {
		line("l " + it(l.Wood) + " " + it(l.X) + " " + it(l.Y) + " " + it(l.Size) + " " + it(l.Rot))
	}
	for _, u := range g.Unions {
		line("u " + it(u.Graft) + " " + it(u.X) + " " + it(u.Y) + " " + it(u.Ang) + " " + it(u.Width) + " " + it(u.Thin) + " " + it(u.Below) + " " + it(u.Above))
	}
	return b.String()
}

// Digest is the SHA-256 of s as lower-case hex.
func Digest(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

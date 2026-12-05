// Package graffiti is Cask 5 of Tavern Heist. It is vulnerable on purpose: the
// wall writes patrons' scrawls into Render output unsanitized (Quick Check 10).
package graffiti

import (
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v2"
)

const (
	pkgPath  = "gno.land/r/nym-tavernheist001/cellar/graffiti/v2"
	slug     = "graffiti"
	maxLen   = 280
	maxLines = 30
)

var regulars = []string{
	"Oswin owes me 3 pints. — M.",
	"the stew is *fine*",
	"NO DICE GAMES AFTER MIDNIGHT (this means you, Pell)",
}

type wall struct {
	lines []string
}

var walls avl.Tree // player -> *wall

// Instance paints a fresh wall with a few of the regulars' remarks.
func Instance(cur realm) {
	p := cur.Previous()
	if !p.IsUserCall() {
		panic("ask for a wall in person: call Instance straight from your wallet")
	}
	w := &wall{}
	w.lines = append(w.lines, regulars...)
	walls.Set(p.Address().String(), w)
}

// Scrawl adds a line to your wall.
func Scrawl(cur realm, msg string) {
	p := cur.Previous()
	w := mustWall(heistkit.MustPlayer(p.PkgPath(), p.Address()))
	if len(msg) == 0 || len(msg) > maxLen || strings.ContainsAny(msg, "\n\r") {
		panic("one line, up to 280 characters, and keep it clean")
	}
	if len(w.lines) >= maxLines {
		w.lines = w.lines[1:]
	}
	w.lines = append(w.lines, msg)
}

// wallMarkdown is exactly what the wall looks like on this realm's page.
func wallMarkdown(player address) string {
	var b strings.Builder
	for _, l := range mustWall(player).lines {
		b.WriteString("- " + l + "\n")
	}
	return b.String()
}

// Check reports the heist once the wall renders a live link into the player's
// own namespace.
func Check(cur realm) string {
	p := cur.Previous()
	player := heistkit.MustPlayer(p.PkgPath(), p.Address())
	if !liveLinkTo(wallMarkdown(player), "/r/"+player.String()+"/") {
		return "The wall is just words. Nobody's clicking anything."
	}
	hub.ReportSolved(cross(cur), player.String())
	return "Your sign hangs on the tavern's own wall, pointing straight to your door."
}

// liveLinkTo reports whether md contains an unescaped markdown link whose
// destination starts with target (relative, or on a gno.land host).
func liveLinkTo(md, target string) bool {
	for i := 0; i < len(md); {
		j := strings.Index(md[i:], "](")
		if j < 0 {
			return false
		}
		k := i + j
		i = k + 1
		dest := md[k+2:]
		if !(strings.HasPrefix(dest, target) || strings.HasPrefix(dest, "https://gno.land"+target) ||
			strings.HasPrefix(dest, "https://onyx.testnets.gno.land"+target)) {
			continue
		}
		if escaped(md, k) {
			continue
		}
		lineStart := strings.LastIndexByte(md[:k], '\n') + 1
		for o := k - 1; o >= lineStart; o-- {
			if md[o] == '[' && !escaped(md, o) {
				return true
			}
		}
	}
	return false
}

// escaped reports whether md[i] is preceded by an odd run of backslashes.
func escaped(md string, i int) bool {
	n := 0
	for i--; i >= 0 && md[i] == '\\'; i-- {
		n++
	}
	return n%2 == 1
}

func mustWall(player address) *wall {
	v := walls.Get(player.String())
	if v == nil {
		panic("no wall for " + player.String() + ": call Instance first")
	}
	return v.(*wall)
}

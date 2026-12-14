package card

import (
	"strings"
	"testing"
)

var hopper = Card{Season: "s1", Persona: "realm-hopper", Rarity: Epic, Share: 450, Top: 6, Txs: 1284, Days: 34, Arrived: 22,
	Earned: []Earned{{"early", Common}, {"pioneer", Epic}, {"streak", Common}, {"triple-threat", Epic}}, AsOf: "2026-12-30"}

// The URL goes into markdown and an <img> as it is, so it must hold nothing either would change.
func TestURLIsSafeInMarkdown(t *testing.T) {
	all := append(Personas(), "visitor", "nobody")
	for _, id := range all {
		c := hopper
		c.Persona = id
		u := c.URL(230)
		if !strings.HasPrefix(u, "data:image/svg+xml;charset=utf-8,%3Csvg%20") || !strings.HasSuffix(u, "%3C/svg%3E") {
			t.Errorf("%s: not an svg: %s", id, u[:60])
		}
		if i := strings.IndexAny(u, " #<>\"\\&\n"); i >= 0 {
			t.Errorf("%s: unsafe %q at %d", id, u[i], i)
		}
		if strings.Count(u, "(") != strings.Count(u, ")") {
			t.Errorf("%s: unbalanced parentheses", id)
		}
		if strings.Count(u, "%3Cg%20") != strings.Count(u, "%3C/g%3E") {
			t.Errorf("%s: unbalanced groups", id)
		}
	}
}

// Every character a card sets has an outline, so no text goes missing.
func TestEveryCharacterHasAnOutline(t *testing.T) {
	set := func(style, text string) {
		if _, ok := widths[style+text]; ok {
			return
		}
		for _, r := range text {
			if _, ok := widths[style+string(r)]; !ok {
				t.Errorf("style %s: no outline for %q of %q", style, string(r), text)
			}
		}
	}
	for id, p := range personas {
		if len(p.title) > 14 {
			set("t", p.title)
		} else {
			set("T", p.title)
		}
		if len(p.line) > 46 {
			set("f", p.line)
		} else {
			set("F", p.line)
		}
		for _, c := range []Card{{Persona: id, Top: 100}, {Persona: id, Share: 1234}, {Persona: id, Share: 45}} {
			for _, line := range c.caption(p) {
				set("C", line)
			}
		}
	}
	for _, r := range []string{"LEGENDARY", "EPIC", "RARE", "COMMON"} {
		set("m", " · "+r)
	}
	set("m", "S1234567890")
	set("m", "DEMO")
	set("S", "2026-12-30")
	set("H", "1,234,567,890")
	set("V", "1,234,567,890")
}

func TestPersonasInOrder(t *testing.T) {
	if got := strings.Join(Personas(), " "); got != "builder validator day-one-explorer realm-hopper defi-pilot collector player-one gnot-courier first-steps" {
		t.Error(got)
	}
	for _, id := range append(Personas(), "visitor") {
		if badges[id] == "" || palettes[id].hi == "" {
			t.Errorf("%s has no art", id)
		}
	}
}

func TestNumbers(t *testing.T) {
	for n, want := range map[int]string{0: "0", 999: "999", 1284: "1,284", 1755321: "1,755,321"} {
		if got := thousands(n); got != want {
			t.Errorf("thousands(%d) = %s", n, got)
		}
	}
	for bp, want := range map[int]string{4: "0.0", 45: "0.5", 450: "4.5", 999: "10.0", 1000: "10", 3907: "39"} {
		if got := percent(bp); got != want {
			t.Errorf("percent(%d) = %s", bp, got)
		}
	}
	for bp, want := range map[int]Rarity{-1: Common, 100: Legendary, 101: Epic, 500: Epic, 1500: Rare, 1501: Common} {
		if got := RarityOf(bp); got != want {
			t.Errorf("RarityOf(%d) = %s", bp, got)
		}
	}
}

// Package blocks lets a Noren page hide some of the blocks the Noren hub
// draws for it (hub/v4 PageBlocks): the goal, the wishlist, recent
// supporters, reactions, the ema wall, and the page's own seals. Hidden
// blocks keep their data; the page only stops showing them, on gno.land and
// in the Noren app alike (DECISIONS.md ADR-34). blocks/v1 keeps reactions
// when only supporters are hidden (ADR-37).
//
// Filter works on the hub's markdown, whose shape is fixed for a deployed
// hub version: every block starts with its own "## " or "### " heading, and
// user text inside it is escaped, so it cannot start a line with "#" and
// pass for a heading.
package blocks

import (
	"errors"
	"strings"
)

// Block keys, in the order the editor shows them.
const (
	Goal       = "goal"
	Wishlist   = "wish"
	Supporters = "supporters"
	Reactions  = "reacts"
	Ema        = "ema"
	Seals      = "seals"
)

// ErrUnknown is returned for a key that is not a block.
var ErrUnknown = errors.New("blocks: unknown block")

// Keys lists every block a page can hide.
func Keys() []string {
	return []string{Goal, Wishlist, Supporters, Reactions, Ema, Seals}
}

func known(k string) bool {
	for _, x := range Keys() {
		if x == k {
			return true
		}
	}
	return false
}

// Parse reads a hidden list: block keys separated by commas, each once.
func Parse(list string) ([]string, error) {
	if list == "" {
		return nil, nil
	}
	out := []string{}
	for _, k := range strings.Split(list, ",") {
		if !known(k) {
			return nil, ErrUnknown
		}
		for _, seen := range out {
			if seen == k {
				return nil, ErrUnknown
			}
		}
		out = append(out, k)
	}
	return out, nil
}

// Hidden reports whether key is in a hidden list. An invalid list hides
// nothing, so a page always renders.
func Hidden(list, key string) bool {
	keys, err := Parse(list)
	if err != nil {
		return false
	}
	for _, k := range keys {
		if k == key {
			return true
		}
	}
	return false
}

// sectionOf names the block a heading line starts, or "" for a block that
// is always shown (tips, paid links).
func sectionOf(line string) string {
	switch {
	case strings.HasPrefix(line, "### 🎯 "):
		return Goal
	case strings.HasPrefix(line, "### 🎁 Wishlist"):
		return Wishlist
	case strings.HasPrefix(line, "### 🌸 Recent supporters"):
		return Supporters
	case strings.HasPrefix(line, "### 絵馬 Ema wall"):
		return Ema
	case strings.HasPrefix(line, "### 応援 Seals"):
		return Seals
	}
	return ""
}

// Filter returns the hub's markdown for a page without the hidden blocks.
func Filter(md, hidden string) string {
	keys, err := Parse(hidden)
	if err != nil || len(keys) == 0 {
		return md
	}
	hide := map[string]bool{}
	for _, k := range keys {
		hide[k] = true
	}
	var out []string
	current := ""
	for _, line := range strings.Split(md, "\n") {
		if strings.HasPrefix(line, "## ") || strings.HasPrefix(line, "### ") {
			current = sectionOf(line)
		}
		// The reaction buttons share one line inside the supporters block, but
		// they are their own block: hiding supporters keeps them, and hiding
		// reactions removes only them (blocks/v0 hid them with supporters).
		if strings.HasPrefix(line, "<gno-button") && strings.Contains(line, "func=React") {
			if !hide[Reactions] {
				out = append(out, line)
			}
			continue
		}
		if hide[current] {
			continue
		}
		out = append(out, line)
	}
	return strings.Join(out, "\n")
}

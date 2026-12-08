// Package backstage is a second, independent realm that opens a perk for
// holders of a Backed pass. It shares no state with Backed and needs no
// permission from it: it only asks whether the caller holds a confirmed pass of
// the tier it requires. Any Gno realm can gate a feature the same way.
//
// The perk here is a members' wall: Patron passes (the third tier) and above of
// a campaign may leave one line on it.
package backstage

import (
	"strconv"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/g1sqzt0a3890zfsm4tel4ux29f685cygtukcuyan/backed"
)

const (
	MinTier = 2 // the third tier, counted from zero
	maxLine = 80
)

type note struct {
	by       address
	campaign uint64
	text     string
}

var (
	wall   avl.Tree // sequence -> *note
	signed avl.Tree // campaign/address -> true
	last   uint64
)

// Sign leaves one line on a campaign's members' wall.
func Sign(cur realm, campaignID uint64, line string) {
	caller := cur.Previous().Address()
	if !backed.HasPass(caller, campaignID, MinTier) {
		panic("the wall is for holders of a confirmed Patron pass or above")
	}
	line = strings.TrimSpace(line)
	if !plain(line) {
		panic("write one plain line of at most 80 characters, without links")
	}
	key := seqid.ID(campaignID).String() + "/" + caller.String()
	if signed.Has(key) {
		panic("this address has already signed")
	}
	signed.Set(key, true)
	last++
	wall.Set(seqid.ID(last).String(), &note{by: caller, campaign: campaignID, text: line})
}

// plain keeps a line from becoming markup, a link or a control sequence on the page.
func plain(line string) bool {
	if line == "" || utf8.RuneCountInString(line) > maxLine || strings.ContainsAny(line, "[]()<>`|*_#!\\") ||
		strings.Contains(line, "://") || strings.Contains(strings.ToLower(line), "www.") {
		return false
	}
	for _, r := range line {
		if r < 0x20 || r == 0x7f || (r >= 0x202a && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069) {
			return false
		}
	}
	return true
}

// CanSign says whether an address would be let in.
func CanSign(who address, campaignID uint64) bool { return backed.HasPass(who, campaignID, MinTier) }

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Backstage\n\nA perk opened by another realm: holders of a Patron pass or above in a Backed campaign sign the wall.\n\n")
	n := 0
	wall.ReverseIterate("", "", func(_ string, v any) bool {
		e := v.(*note)
		b.WriteString("- Campaign " + strconv.FormatUint(e.campaign, 10) + ": " + e.text + " — " + e.by.String() + "\n")
		n++
		return n >= 30
	})
	if n == 0 {
		b.WriteString("Nobody has signed yet.\n")
	}
	return b.String()
}

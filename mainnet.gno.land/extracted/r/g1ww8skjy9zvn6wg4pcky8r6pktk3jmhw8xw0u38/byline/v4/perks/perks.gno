// Package perks demonstrates real cross-realm composability on Gno.land.
// It imports Byline v4's hub realm to gate collector-only perks using HasCollected()
// and IsSupporter(), and imports avl + svgcard for O(log N) storage and formatted receipts.
package perks

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/avl"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/svgcard"
	"gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/hub"
)

type Perk struct {
	ID          uint64
	Creator     string
	PostID      uint64
	Title       string
	Description string
	Claims      []address
}

var (
	perksTree   *avl.Tree // PadUint64(id) -> *Perk
	claimedTree *avl.Tree // PadUint64(perkID) + ":" + addr -> bool
	nextPerkID  uint64    = 1
)

func init() {
	resetPerks()
}

func resetPerks() {
	perksTree = avl.NewTree()
	claimedTree = avl.NewTree()
	nextPerkID = 1
}

func getPerk(id uint64) (*Perk, bool) {
	v, ok := perksTree.Get(avl.PadUint64(id))
	if !ok || v == nil {
		return nil, false
	}
	return v.(*Perk), true
}

func claimKey(perkID uint64, addr address) string {
	return avl.PadUint64(perkID) + ":" + addr.String()
}

// CreatePerk lets any registered Byline creator attach a collector-gated perk to a postID.
func CreatePerk(cur realm, postID uint64, title, description string) uint64 {
	caller := cur.Previous().Address()
	handle := hub.ResolveAddress(caller)
	if handle == "" {
		panic("only registered Byline creators can create perks")
	}
	if !hub.PostExists(postID) {
		panic("target post does not exist")
	}
	title = strings.TrimSpace(title)
	if title == "" || len(title) > 80 {
		panic("perk title must be 1 to 80 characters")
	}

	id := nextPerkID
	nextPerkID++
	perksTree.Set(avl.PadUint64(id), &Perk{
		ID:          id,
		Creator:     handle,
		PostID:      postID,
		Title:       title,
		Description: strings.TrimSpace(description),
	})

	chain.Emit(
		"PerkCreated",
		"perkId", strconv.FormatUint(id, 10),
		"creator", handle,
		"postId", strconv.FormatUint(postID, 10),
	)
	return id
}

// ClaimPerk verifies cross-realm that the caller owns a GRC721 edition of the target post
// (via hub.HasCollected) OR is a verified supporter (via hub.IsSupporter).
func ClaimPerk(cur realm, perkID uint64) {
	caller := cur.Previous().Address()
	perk, ok := getPerk(perkID)
	if !ok {
		panic("perk not found")
	}
	if !hub.HasCollected(caller, perk.PostID) && !hub.IsSupporter(caller, perk.Creator) {
		panic("must hold an edition of this post or tip the creator to claim")
	}
	key := claimKey(perkID, caller)
	if claimedTree.Has(key) {
		panic("perk already claimed by this address")
	}
	claimedTree.Set(key, true)
	perk.Claims = append(perk.Claims, caller)

	chain.Emit(
		"PerkClaimed",
		"perkId", strconv.FormatUint(perkID, 10),
		"claimer", caller.String(),
	)
}

func HasClaimed(perkID uint64, addr address) bool {
	return claimedTree.Has(claimKey(perkID, addr))
}

func escJSON(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c >= 0x20 {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}

func GetPerksJSON() string {
	var b strings.Builder
	b.WriteByte('[')
	first := true
	perksTree.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Perk)
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"id":` + strconv.FormatUint(p.ID, 10) +
			`,"creator":"` + escJSON(p.Creator) +
			`","postId":` + strconv.FormatUint(p.PostID, 10) +
			`,"title":"` + escJSON(p.Title) +
			`","description":"` + escJSON(p.Description) +
			`","claimCount":` + strconv.Itoa(len(p.Claims)) + `}`)
		return false
	})
	b.WriteByte(']')
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Byline Collector Perks\n\n")
	b.WriteString("Cross-realm collector & supporter gates powered by `hub.HasCollected` and `hub.IsSupporter`.\n\n")
	if perksTree.Size() == 0 {
		b.WriteString("_No perks created yet._\n")
		return b.String()
	}
	perksTree.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Perk)
		b.WriteString("## " + p.Title + "\n\n")
		b.WriteString("By `@" + p.Creator + "` · Gated to Post #" + strconv.FormatUint(p.PostID, 10) + " · Claims: " + strconv.Itoa(len(p.Claims)) + "\n\n")
		if p.Description != "" {
			b.WriteString(p.Description + "\n\n")
		}
		for _, c := range p.Claims {
			b.WriteString("- Claimed by `" + svgcard.ShortAddr(c.String()) + "`\n")
		}
		b.WriteString("\n")
		return false
	})
	return b.String()
}

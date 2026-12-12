package bell

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Unit tests for the validation helpers. Behaviour across realm calls
// (who may post, opt-in, rate limits, acks) is covered by the filetests,
// because only a separate calling package can play a user or another realm.

func TestValidKind(t *testing.T) {
	uassert.True(t, validKind("claim"))
	uassert.True(t, validKind("bounty_paid-2"))
	uassert.False(t, validKind(""))
	uassert.False(t, validKind("Claim"))
	uassert.False(t, validKind("has space"))
	uassert.False(t, validKind(strings.Repeat("a", MaxKindLen+1)))
}

func TestValidTitle(t *testing.T) {
	uassert.True(t, validTitle("Your claim on quest #12 was approved"))
	uassert.False(t, validTitle(""))
	uassert.False(t, validTitle("two\nlines"))
	uassert.False(t, validTitle("carriage\rreturn"))
	uassert.True(t, validTitle(strings.Repeat("x", MaxTitleLen)))
	uassert.False(t, validTitle(strings.Repeat("x", MaxTitleLen+1)))
}

func TestValidLink(t *testing.T) {
	uassert.True(t, validLink(""))
	uassert.True(t, validLink("https://gno.land/r/acme/quests:12"))
	uassert.True(t, validLink("/r/acme/quests:12"))
	uassert.False(t, validLink("http://insecure.example"))
	uassert.False(t, validLink("javascript:alert(1)"))
	uassert.False(t, validLink("//evil.example"))
	uassert.False(t, validLink("https://x.example/a)(b"))
	uassert.False(t, validLink("https://x.example/\"onmouseover"))
	uassert.False(t, validLink("https://x.example/a b"))
	uassert.False(t, validLink("https://x.example/\x00a"))
	uassert.False(t, validLink("https://x.example/\x1ba"))
	uassert.False(t, validLink("/r/acme/quests\x7f"))
	uassert.False(t, validLink("https://"+strings.Repeat("a", MaxLinkLen)))
}

func TestValidRealmPath(t *testing.T) {
	uassert.True(t, validRealmPath("gno.land/r/acme/quests"))
	uassert.True(t, validRealmPath("gno.land/r/g1abc/tallypact"))
	uassert.False(t, validRealmPath("gno.land/r/"))
	uassert.False(t, validRealmPath("gno.land/p/nt/avl/v0"))
	uassert.False(t, validRealmPath("gno.land/r/a|b"))
	uassert.False(t, validRealmPath("gno.land/r/a b"))
}

func TestValidName(t *testing.T) {
	uassert.True(t, validName("MilestoneApproved", false))
	uassert.True(t, validName("acme.v2:Claimed-1_x", false))
	uassert.False(t, validName("", false))
	uassert.True(t, validName("", true))
	uassert.False(t, validName("bad type!", false))
	uassert.False(t, validName(strings.Repeat("a", MaxNameLen+1), false))
}

func TestValidHash(t *testing.T) {
	good := "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
	uassert.True(t, validHash(good))
	uassert.False(t, validHash(strings.ToUpper(good)))
	uassert.False(t, validHash(good[:63]))
	uassert.False(t, validHash(good[:63]+"g"))
}

func TestRoomInResetsWindow(t *testing.T) {
	w := &window{}
	for i := 0; i < 3; i++ {
		uassert.True(t, roomIn(w, 100, 3))
		w.count++
	}
	uassert.False(t, roomIn(w, 100+WindowBlocks-1, 3), "same window is full")
	uassert.True(t, roomIn(w, 100+WindowBlocks, 3), "new window has room")
	uassert.Equal(t, 0, w.count)
}

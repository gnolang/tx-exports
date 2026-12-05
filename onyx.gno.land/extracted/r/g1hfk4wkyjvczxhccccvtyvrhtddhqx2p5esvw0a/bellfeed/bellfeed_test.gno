package bellfeed

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/urequire/v0"
)

func TestPostAndFeed(cur realm, t *testing.T) {
	urequire.True(t, strings.Contains(Render(""), "_Nothing published yet._"))
	urequire.Equal(t, "", FeedSince(0))

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("crier")))
	urequire.Equal(t, 1, Post(cross(cur), "Market day", "Stalls open at the ninth bell"))
	urequire.Equal(t, 2, Post(cross(cur), "Lost goat", ""))

	lines := strings.Split(strings.TrimSuffix(FeedSince(0), "\n"), "\n")
	urequire.Equal(t, 2, len(lines))
	urequire.True(t, strings.HasPrefix(lines[0], "1\t"), lines[0])
	urequire.True(t, strings.HasSuffix(lines[0], "\t\"Market day\"\t\"Stalls open at the ninth bell\""), lines[0])
	urequire.Equal(t, 1, len(strings.Split(strings.TrimSuffix(FeedSince(1), "\n"), "\n")))
	urequire.Equal(t, "", FeedSince(2))

	out := Render("")
	urequire.True(t, strings.Contains(out, "- **#2 Lost goat**\n- **#1 Market day**: Stalls open at the ninth bell\n"), out)
}

func TestPostRejects(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("crier")))
	urequire.AbortsWithMessage(t, cur, "feed: title is empty", func() { Post(cross(cur), " ", "body") })
	urequire.AbortsWithMessage(t, cur, "feed: body is longer than 280 bytes", func() { Post(cross(cur), "t", strings.Repeat("b", 281)) })
}

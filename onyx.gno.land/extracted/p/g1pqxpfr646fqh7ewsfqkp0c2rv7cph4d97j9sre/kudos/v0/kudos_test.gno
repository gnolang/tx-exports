package kudos

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

func TestSeasonMath(t *testing.T) {
	uassert.Equal(t, int64(0), SeasonOf(0))
	uassert.Equal(t, int64(0), SeasonOf(SeasonLenSeconds-1))
	uassert.Equal(t, int64(1), SeasonOf(SeasonLenSeconds))
	uassert.Equal(t, int64(2), SeasonOf(2*SeasonLenSeconds+123))
	uassert.Equal(t, SeasonLenSeconds, SeasonStart(1))
	uassert.Equal(t, 2*SeasonLenSeconds, SeasonEnd(1))
	// A season's end is the next season's start.
	uassert.Equal(t, SeasonStart(7), SeasonEnd(6))
	uassert.Equal(t, int64(0), DayOf(0))
	uassert.Equal(t, int64(1), DayOf(DaySeconds))
	uassert.Equal(t, int64(3), DayOf(3*DaySeconds+3600))
}

func TestBadgeCatalogue(t *testing.T) {
	urequire.True(t, len(Badges) == 9, "catalogue size")
	seen := map[string]bool{}
	for _, b := range Badges {
		urequire.True(t, b.ID != "" && b.Name != "" && b.Description != "", "badge fields set: "+b.ID)
		urequire.True(t, !seen[b.ID], "duplicate badge id "+b.ID)
		seen[b.ID] = true
		got, ok := BadgeByID(b.ID)
		urequire.True(t, ok, "lookup "+b.ID)
		uassert.Equal(t, b.Name, got.Name)
	}
	_, ok := BadgeByID("nope")
	uassert.True(t, !ok, "unknown badge must not resolve")
}

func TestValidText(t *testing.T) {
	uassert.True(t, ValidText("Great work, thanks!", 1, 140))
	uassert.True(t, ValidText("it's a (test) & more: yes; ok?", 1, 140))
	uassert.True(t, ValidText("", 0, 24))
	uassert.True(t, !ValidText("", 1, 24))
	uassert.True(t, !ValidText("has [link](x)", 1, 140))
	uassert.True(t, !ValidText("<script>alert(1)</script>", 1, 140))
	uassert.True(t, !ValidText("pipe | here", 1, 140))
	uassert.True(t, !ValidText("back`tick", 1, 140))
	uassert.True(t, !ValidText("hash #tag", 1, 140))
	uassert.True(t, !ValidText("star *bold*", 1, 140))
	uassert.True(t, !ValidText("under_score", 1, 140))
	uassert.True(t, !ValidText("emoji ok?", 1, 5)) // too long for max=5

	uassert.Equal(t, "", TextError("message", "fine text", 1, 140))
	uassert.True(t, TextError("message", "", 1, 140) != "")
	uassert.True(t, TextError("name", "bad|name", 1, 24) != "")
}

func TestFormatGNOT(t *testing.T) {
	uassert.Equal(t, "0 GNOT", FormatGNOT(0))
	uassert.Equal(t, "1 GNOT", FormatGNOT(1_000_000))
	uassert.Equal(t, "1.5 GNOT", FormatGNOT(1_500_000))
	uassert.Equal(t, "0.01 GNOT", FormatGNOT(10_000))
	uassert.Equal(t, "0.000001 GNOT", FormatGNOT(1))
	uassert.Equal(t, "123.456789 GNOT", FormatGNOT(123_456_789))
	uassert.Equal(t, "10 GNOT", FormatGNOT(WhaleUgnot))
	uassert.Equal(t, "-2.25 GNOT", FormatGNOT(-2_250_000))
}

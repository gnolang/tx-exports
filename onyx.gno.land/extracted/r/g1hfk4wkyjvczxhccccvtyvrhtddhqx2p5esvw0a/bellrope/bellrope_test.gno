package bellrope

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/urequire/v0"
)

func TestPull(cur realm, t *testing.T) {
	urequire.True(t, strings.Contains(Render(""), "has not been pulled"))
	urequire.Equal(t, "", Reading())
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("ringer")))
	Pull(cross(cur), "  the north wind  ")
	urequire.Equal(t, "the north wind", Reading())
	out := Render("")
	urequire.True(t, strings.Contains(out, "the north wind\n"), out)
	urequire.True(t, strings.Contains(out, "Pulls: 1 · last at block"), out)
}

func TestPullRejects(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("ringer")))
	urequire.AbortsWithMessage(t, cur, "reading is empty", func() { Pull(cross(cur), "  ") })
	urequire.AbortsWithMessage(t, cur, "reading is longer than 80 bytes", func() { Pull(cross(cur), strings.Repeat("x", 81)) })
	urequire.AbortsWithMessage(t, cur, "reading contains a control character", func() { Pull(cross(cur), "a\nb") })
}

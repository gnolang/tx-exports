package sealview

import (
	"strings"
	"testing"

	"gno.land/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealwax/v1"
	"gno.land/p/nt/uassert/v0"
)

func TestFormatting(t *testing.T) {
	uassert.Equal(t, "1.5 GNOT", GNOT(1_500_000))
	uassert.Equal(t, "0.000001 GNOT", GNOT(1))
	uassert.Equal(t, "2 GNOT", GNOT(2_000_000))
	uassert.Equal(t, "-0.25 GNOT", GNOT(-250_000))
	uassert.Equal(t, "1 block", Plural(1, "block"))
	uassert.Equal(t, "0 blocks", Plural(0, "block"))
	uassert.Equal(t, "45 s", Duration(45))
	uassert.Equal(t, "2 min", Duration(100))
	uassert.Equal(t, "1 h", Duration(3600))
	uassert.Equal(t, "1 h 30 min", Duration(5400))
	uassert.Equal(t, "3 days", Duration(3*86400))
	uassert.Equal(t, "—", Countdown(0, 4))
	uassert.Equal(t, "15 blocks (≈ 1 min)", Countdown(15, 4))
	uassert.Equal(t, "▰▰▰▰▰▱▱▱▱▱ 1/2", Progress(1, 2, 10))
	uassert.Equal(t, "▱▱▱▱ 0/0", Progress(0, 0, 4))
	uassert.Equal(t, "g1d26su8…2ez60", ShortAddr("g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60"))
}

func TestTimeline(t *testing.T) {
	uassert.True(t, strings.Contains(Timeline(sealwax.PhaseCommit), "**🔒 Commit ◀ now**"))
	tl := Timeline(sealwax.PhaseClosed)
	uassert.True(t, strings.Contains(tl, "~~🔒 Commit~~"))
	uassert.True(t, strings.Contains(tl, "**🏁 Results ◀ now**"))
}

func TestSealHelper(t *testing.T) {
	who := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	round := "gno.land/r/demo/x:1"
	out := SealHelper(round, who, "hello|world", "0123456789abcdef")
	uassert.True(t, strings.Contains(out, "25613d1ede81233863d12574b914ec405eeb6bfc78773ca2ae6cd122255cfce9"), out)
	uassert.True(t, strings.Contains(out, `hello\|world`), "value must be table-escaped")
	uassert.True(t, strings.Contains(SealHelper(round, "nope", "v", "0123456789abcdef"), "Enter the address"))
	uassert.True(t, strings.Contains(SealHelper(round, who, "v", "bad salt!"), "The salt must be"))
	uassert.True(t, strings.Contains(SealRecipe(round, "2"), "ROUND='gno.land/r/demo/x:1'"))
}

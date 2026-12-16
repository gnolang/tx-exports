package samego

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nt/urequire/v0"
	"gno.land/p/onbloc/json/v0"
	"gno.land/p/onbloc/uint256/v0"
)

// Every library path the essentials page names must import; if one moves,
// this file stops compiling.
var (
	_ avl.Tree
	_ ownable.Ownable
	_ seqid.ID
	_ = ufmt.Sprintf
	_ = urequire.NoError
	_ = json.Marshal
	_ = uint256.NewUint
)

func TestEssentialsLive(t *testing.T) {
	want := []string{"3 of go, true", "a b c", "true, false", "callback ran 1 time", "false, true"}
	uassert.Equal(t, len(want), len(lives))
	for i, l := range lives {
		uassert.Equal(t, want[i], l.run(), l.what)
	}
}

func TestEssentialsPage(t *testing.T) {
	out := Render("gno")
	uassert.True(t, strings.Contains(out, "| "+lives[1].what+" | `"+lives[1].code+"` | `a b c` |"))
	uassert.True(t, strings.Contains(renderLLMs(), "Gno essentials (what Go doesn't have):"))
}

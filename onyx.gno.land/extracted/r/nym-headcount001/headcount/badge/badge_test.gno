package badge

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

const red = `fill="#e5484d"`

func rings(svg string) int { return strings.Count(svg, `fill="none"`) }

func TestPictureOneDotEach(t *testing.T) {
	svg := picture(2, 1)
	uassert.Equal(t, 1, strings.Count(svg, red))
	uassert.Equal(t, 1, rings(svg))
	uassert.True(t, strings.Contains(svg, "2 people · 1 came back"))
	uassert.True(t, strings.Contains(svg, "counted on chain · Headcount"))

	one := picture(1, 0)
	uassert.True(t, strings.Contains(one, "1 person · 0 came back"))
	uassert.Equal(t, 0, strings.Count(one, red))
	uassert.Equal(t, 1, rings(one))
}

// Above twenty people a dot stands for a round number, and the badge says so.
func TestPictureRoundUnits(t *testing.T) {
	svg := picture(45, 20) // one dot is 5 people: 9 dots, 4 of them red
	uassert.Equal(t, 4, strings.Count(svg, red))
	uassert.Equal(t, 5, rings(svg))
	uassert.True(t, strings.Contains(svg, "one dot is 5 people"))

	all := picture(20, 3) // twenty people still get a dot each
	uassert.Equal(t, 20, strings.Count(all, "<circle"))
	uassert.True(t, strings.Contains(all, "counted on chain"))

	big := picture(12345, 6000) // one dot is 1,000 people
	uassert.True(t, strings.Contains(big, "12,345 people · 6,000 came back"))
	uassert.True(t, strings.Contains(big, "one dot is 1,000 people"))
	uassert.True(t, strings.Count(big, "<circle") <= maxDots)
}

func TestPictureNeverClaimsMoreThanCounted(t *testing.T) {
	svg := picture(3, 9) // cannot happen; still no more red than people
	uassert.Equal(t, 3, strings.Count(svg, red))
	uassert.Equal(t, 0, rings(svg))
}

func TestForRefusesBadPaths(t *testing.T) {
	for _, p := range []string{"r/alice/<img src=x>", "p/alice/lib", "alice", "r/alice/[x](y)"} {
		out := For(p)
		uassert.Equal(t, "*Headcount badge: not a realm path.*", out, p)
	}
}

func TestForBeforeTheFirstCount(t *testing.T) {
	out := For("r/nobody/nothing")
	uassert.True(t, strings.HasPrefix(out, "[![Headcount: this realm has not been counted yet](data:image/svg+xml;base64,"))
	uassert.True(t, strings.HasSuffix(out, "](/r/nym-headcount001/headcount/board:how)"))
}

func TestEscape(t *testing.T) {
	uassert.Equal(t, "a &lt;b&gt; &amp; &quot;c&quot; &#39;d&#39;", escape(`a <b> & "c" 'd'`))
}

func TestPages(t *testing.T) {
	home := Render("")
	uassert.True(t, strings.Contains(home, "# Headcount badge"))
	uassert.True(t, strings.Contains(home, `import "gno.land/r/nym-headcount001/headcount/badge"`))

	bad := Render("r/alice/<img src=x>")
	uassert.True(t, strings.HasPrefix(bad, "# Not a realm path"))
	uassert.False(t, strings.Contains(bad, "<img"))

	one := Render("r/nobody/nothing")
	uassert.True(t, strings.Contains(one, "# Badge for r/nobody/nothing"))
	uassert.True(t, strings.Contains(one, "has not been counted yet"))
	uassert.True(t, strings.Contains(one, `badge.For("gno.land/r/nobody/nothing")`))
}

package cartograph

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

func TestParseCSVList(t *testing.T) {
	got := ParseCSVList(" gno.land/p/nt/ufmt/v0 , gno.land/p/nt/avl/v0, , gno.land/p/nt/ufmt/v0 ")
	want := []string{
		"gno.land/p/nt/avl/v0",
		"gno.land/p/nt/ufmt/v0",
	}
	urequire.Equal(t, len(want), len(got))
	for i := range want {
		uassert.Equal(t, want[i], got[i])
	}

	uassert.True(t, len(ParseCSVList("  ,  ")) == 0)
	uassert.True(t, len(ParseCSVList("")) == 0)
}

func TestValidatePath(t *testing.T) {
	validPaths := []string{
		"gno.land/p/nt/avl/v0",
		"gno.land/r/gnoland/boards2/v0",
		"gno.land/r/g1svdvf043npqdw4ecqap2qvyqx7dfet7uzlywpk/cartograph",
		"gno.land/p/demo/my_pkg-1",
	}
	for _, p := range validPaths {
		uassert.NoError(t, ValidatePath(p), "expected valid path: "+p)
	}

	invalidPaths := []string{
		"",
		"github.com/gnolang/gno",
		"gno.land/r/",
		"gno.land/p/",
		"gno.land/r/foo/",
		"gno.land/p/foo//bar",
		"gno.land/r/foo/../bar",
		"gno.land/r/foo bar",
		"gno.land/x/unknown",
	}
	for _, p := range invalidPaths {
		uassert.Error(t, ValidatePath(p), "expected invalid path: "+p)
	}
}

func TestHasCycle(t *testing.T) {
	acyclic := map[string][]string{
		"gno.land/r/a": {"gno.land/p/b", "gno.land/p/c"},
		"gno.land/p/b": {"gno.land/p/d"},
		"gno.land/p/c": {"gno.land/p/d"},
	}
	uassert.False(t, HasCycle(acyclic, "gno.land/r/a"))

	cyclic := map[string][]string{
		"gno.land/p/a": {"gno.land/p/b"},
		"gno.land/p/b": {"gno.land/p/c"},
		"gno.land/p/c": {"gno.land/p/a"},
	}
	uassert.True(t, HasCycle(cyclic, "gno.land/p/a"))

	selfLoop := map[string][]string{
		"gno.land/p/self": {"gno.land/p/self"},
	}
	uassert.True(t, HasCycle(selfLoop, "gno.land/p/self"))
	uassert.False(t, HasCycle(cyclic, ""))
}

func TestComputeBlastRadius(t *testing.T) {
	reverseAdj := map[string][]string{
		"gno.land/p/nt/avl/v0":      {"gno.land/p/nt/commondao/v0", "gno.land/r/demo/profile"},
		"gno.land/p/nt/commondao/v0": {"gno.land/r/gnoland/boards2/v0", "gno.land/r/nt/commondao"},
		"gno.land/r/demo/profile":    {"gno.land/r/gnoland/boards2/v0"},
	}

	got := ComputeBlastRadius(reverseAdj, "gno.land/p/nt/avl/v0")
	want := []string{
		"gno.land/p/nt/commondao/v0",
		"gno.land/r/demo/profile",
		"gno.land/r/gnoland/boards2/v0",
		"gno.land/r/nt/commondao",
	}

	urequire.Equal(t, len(want), len(got))
	for i := range want {
		uassert.Equal(t, want[i], got[i])
	}

	// Handles cycles safely without infinite loop and excludes target itself.
	cyclicRev := map[string][]string{
		"gno.land/p/x": {"gno.land/p/y"},
		"gno.land/p/y": {"gno.land/p/x", "gno.land/r/z"},
	}
	gotCyclic := ComputeBlastRadius(cyclicRev, "gno.land/p/x")
	urequire.Equal(t, 2, len(gotCyclic))
	uassert.Equal(t, "gno.land/p/y", gotCyclic[0])
	uassert.Equal(t, "gno.land/r/z", gotCyclic[1])
}

func TestRiskScore(t *testing.T) {
	pureScore, pureBadge := RiskScore(Node{
		Path:         "gno.land/p/nt/ufmt/v0",
		Kind:         KindPackage,
		ExportsCount: 4,
	})
	uassert.Equal(t, BadgePure, pureBadge)
	uassert.Equal(t, 8, pureScore)

	roScore, roBadge := RiskScore(Node{
		Path:         "gno.land/r/demo/docs",
		Kind:         KindRealm,
		ExportsCount: 2,
		HasRender:    true,
	})
	uassert.Equal(t, BadgeReadOnly, roBadge)
	uassert.Equal(t, 19, roScore)

	statefulScore, statefulBadge := RiskScore(Node{
		Path:          "gno.land/r/gnoland/boards2/v0",
		Kind:          KindRealm,
		ExportsCount:  10,
		CrossingCount: 5,
		HasRender:     true,
		Imports:       []string{"gno.land/p/nt/avl/v0"},
	})
	uassert.Equal(t, BadgeStateful, statefulBadge)
	uassert.Equal(t, 88, statefulScore)

	bankerScore, bankerBadge := RiskScore(Node{
		Path:          "gno.land/r/demo/disperse",
		Kind:          KindRealm,
		ExportsCount:  3,
		CrossingCount: 2,
		UsesBanker:    true,
	})
	uassert.Equal(t, BadgeTreasuryCritical, bankerBadge)
	uassert.Equal(t, 76, bankerScore)
}

func TestRenderDependencySVG(t *testing.T) {
	center := Node{
		Path:          "gno.land/r/demo/treasury",
		Kind:          KindRealm,
		ExportsCount:  5,
		CrossingCount: 3,
		UsesBanker:    true,
		HasRender:     true,
	}
	svgOut := RenderDependencySVG(
		center,
		[]string{"gno.land/p/nt/avl/v0", "gno.land/p/nt/ownable/v0"},
		[]string{"gno.land/r/demo/dao"},
	)

	uassert.True(t, strings.HasPrefix(svgOut, "<svg "))
	uassert.True(t, strings.HasSuffix(svgOut, "</svg>"))
	uassert.True(t, strings.Contains(svgOut, "TREASURY_CRITICAL"))
	uassert.True(t, strings.Contains(svgOut, "p/nt/avl/v0"))
	uassert.True(t, strings.Contains(svgOut, "r/demo/dao"))

	md := RenderDependencyMarkdown(center, []string{"gno.land/p/nt/avl/v0"}, nil)
	uassert.True(t, strings.HasPrefix(md, "![Dependency graph for gno.land/r/demo/treasury](data:image/svg+xml;base64,"))
}

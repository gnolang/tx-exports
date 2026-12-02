package cartograph

import (
	"strings"
	"testing"

	pcar "gno.land/p/g1svdvf043npqdw4ecqap2qvyqx7dfet7uzlywpk/cartograph"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

func resetAtlasState() {
	nodes = avl.NewTree()
	reverseDeps = avl.NewTree()
	endorsements = avl.NewTree()
	endorsementVoters = avl.NewTree()
	totalIndexed = 0
	totalEdges = 0
	lastSyncHeight = 0
}

func TestRegisterAndUpdate(cur realm, t *testing.T) {
	resetAtlasState()

	RegisterNode(
		cross(cur),
		"gno.land/r/demo/vault",
		pcar.KindRealm,
		"defi",
		"Treasury vault demo",
		"gno.land/p/nt/avl/v0, gno.land/p/nt/ownable/v0",
		5, 3, true, true,
	)

	n, ok := GetNode("gno.land/r/demo/vault")
	urequire.True(t, ok)
	uassert.Equal(t, pcar.KindRealm, n.Kind)
	uassert.Equal(t, 2, len(n.Imports))
	uassert.True(t, n.UsesBanker)

	indexed, edges, _ := GetStats()
	uassert.Equal(t, 1, indexed)
	uassert.Equal(t, 2, edges)

	uassert.Equal(t, 1, len(GetDirectDependents("gno.land/p/nt/avl/v0")))
	uassert.Equal(t, 1, len(GetDirectDependents("gno.land/p/nt/ownable/v0")))

	// Update node: drop ownable, add ufmt — stale reverse edge must be removed!
	RegisterNode(
		cross(cur),
		"gno.land/r/demo/vault",
		pcar.KindRealm,
		"defi",
		"Treasury vault v2",
		"gno.land/p/nt/avl/v0, gno.land/p/nt/ufmt/v0",
		6, 3, true, true,
	)

	indexed, edges, _ = GetStats()
	uassert.Equal(t, 1, indexed)
	uassert.Equal(t, 2, edges)
	uassert.Equal(t, 0, len(GetDirectDependents("gno.land/p/nt/ownable/v0")))
	uassert.Equal(t, 1, len(GetDirectDependents("gno.land/p/nt/ufmt/v0")))
}

func TestReverseDepsAndBlastRadius(cur realm, t *testing.T) {
	resetAtlasState()

	RegisterNode(cross(cur), "gno.land/p/nt/avl/v0", pcar.KindPackage, "stdlib", "AVL tree", "", 11, 0, false, false)
	RegisterNode(cross(cur), "gno.land/p/nt/commondao/v0", pcar.KindPackage, "governance", "DAO primitives", "gno.land/p/nt/avl/v0", 14, 0, false, false)
	RegisterNode(cross(cur), "gno.land/r/demo/profile", pcar.KindRealm, "identity", "User profiles", "gno.land/p/nt/avl/v0", 4, 2, false, true)
	RegisterNode(cross(cur), "gno.land/r/gnoland/boards2/v0", pcar.KindRealm, "social", "Boards forum", "gno.land/p/nt/commondao/v0,gno.land/r/demo/profile", 12, 8, false, true)

	direct := GetDirectDependents("gno.land/p/nt/avl/v0")
	urequire.Equal(t, 2, len(direct))
	uassert.Equal(t, "gno.land/p/nt/commondao/v0", direct[0])
	uassert.Equal(t, "gno.land/r/demo/profile", direct[1])

	blast := GetBlastRadius("gno.land/p/nt/avl/v0")
	urequire.Equal(t, 3, len(blast))
	uassert.Equal(t, "gno.land/p/nt/commondao/v0", blast[0])
	uassert.Equal(t, "gno.land/r/demo/profile", blast[1])
	uassert.Equal(t, "gno.land/r/gnoland/boards2/v0", blast[2])
}

func TestBatchRegister(cur realm, t *testing.T) {
	resetAtlasState()

	rows := `
# Onyx-1 ecosystem seed batch
gno.land/p/nt/avl/v0|package|data|Balanced AVL tree||11|0|false|false
gno.land/p/nt/mux/v0|package|web|Markdown mux router||6|0|false|false
gno.land/r/demo/disperse|realm|defi|Batch token dispenser|gno.land/p/nt/avl/v0|3|2|true|true
gno.land/r/gnoland/home|realm|portal|Landing hub|gno.land/p/nt/mux/v0,gno.land/p/nt/avl/v0|2|1|false|true
`
	BatchRegister(cross(cur), rows)

	indexed, edges, _ := GetStats()
	uassert.Equal(t, 4, indexed)
	uassert.Equal(t, 3, edges)

	disperse, ok := GetNode("gno.land/r/demo/disperse")
	urequire.True(t, ok)
	uassert.True(t, disperse.UsesBanker)
	_, badge := pcar.RiskScore(disperse)
	uassert.Equal(t, pcar.BadgeTreasuryCritical, badge)

	avlBlast := GetBlastRadius("gno.land/p/nt/avl/v0")
	uassert.Equal(t, 2, len(avlBlast))
}

func TestEndorseNoDoubleVote(cur realm, t *testing.T) {
	resetAtlasState()

	RegisterNode(cross(cur), "gno.land/p/nt/ufmt/v0", pcar.KindPackage, "fmt", "String formatting", "", 5, 0, false, false)

	// Alice endorses once.
	testing.SetRealm(testing.NewUserRealm(alice))
	Endorse(cross(cur), "gno.land/p/nt/ufmt/v0")
	uassert.Equal(t, 1, GetEndorsements("gno.land/p/nt/ufmt/v0"))

	// Alice cannot double-vote.
	uassert.AbortsWithMessage(t, cur, "cartograph: caller already endorsed gno.land/p/nt/ufmt/v0", func() {
		Endorse(cross(cur), "gno.land/p/nt/ufmt/v0")
	})

	// Bob can endorse independently.
	testing.SetRealm(testing.NewUserRealm(bob))
	Endorse(cross(cur), "gno.land/p/nt/ufmt/v0")
	uassert.Equal(t, 2, GetEndorsements("gno.land/p/nt/ufmt/v0"))

	// Non-user realm call must be rejected.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/caller"))
	uassert.AbortsWithMessage(t, cur, "cartograph: Endorse requires a direct user call", func() {
		Endorse(cross(cur), "gno.land/p/nt/ufmt/v0")
	})
}

func TestRenderRoutes(cur realm, t *testing.T) {
	resetAtlasState()

	BatchRegister(cross(cur), strings.Join([]string{
		"gno.land/p/nt/avl/v0|package|data|AVL tree||11|0|false|false",
		"gno.land/r/gnoland/boards2/v0|realm|social|On-chain boards|gno.land/p/nt/avl/v0|12|8|false|true",
		"gno.land/r/demo/disperse|realm|defi|Treasury disperse|gno.land/p/nt/avl/v0|3|2|true|true",
	}, "\n"))

	home := Render("")
	uassert.True(t, strings.Contains(home, "Cartograph — Gno Dependency Atlas"))
	uassert.True(t, strings.Contains(home, "Total Indexed Nodes | 3"))
	uassert.True(t, strings.Contains(home, "TREASURY_CRITICAL"))

	onlyRealms := Render("?kind=realm")
	uassert.True(t, strings.Contains(onlyRealms, "gno.land/r/gnoland/boards2/v0"))
	uassert.True(t, strings.Contains(onlyRealms, "gno.land/r/demo/disperse"))

	onlyPackages := Render("?kind=package")
	uassert.True(t, strings.Contains(onlyPackages, "gno.land/p/nt/avl/v0"))
	uassert.False(t, strings.Contains(onlyPackages, "gno.land/r/demo/disperse"))

	nodeWildcard := Render("node/gno.land/p/nt/avl/v0")
	uassert.True(t, strings.Contains(nodeWildcard, "Transitive Blast Radius (2 Total Impacted)"))
	uassert.True(t, strings.Contains(nodeWildcard, "data:image/svg+xml;base64,"))

	nodeEncoded := Render("node/gno.land%2Fp%2Fnt%2Favl%2Fv0")
	uassert.True(t, strings.Contains(nodeEncoded, "Transitive Blast Radius (2 Total Impacted)"))

	nodeQuery := Render("node?path=gno.land/r/gnoland/boards2/v0")
	uassert.True(t, strings.Contains(nodeQuery, "STATEFUL"))
	uassert.True(t, strings.Contains(nodeQuery, "gno.land/p/nt/avl/v0"))

	graphView := Render("graph")
	uassert.True(t, strings.Contains(graphView, "Ecosystem Dependency Graph"))
	uassert.True(t, strings.Contains(graphView, "```mermaid"))
	uassert.True(t, strings.Contains(graphView, "flowchart LR"))

	notFound := Render("unknown/route")
	uassert.True(t, len(notFound) > 0)
}

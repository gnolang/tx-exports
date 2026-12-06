package rpcatlas

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

func resetState() {
	endpoints = avl.NewTree()
	byURL = avl.NewTree()
	listerCount = avl.NewTree()
	nextID = 0
}

func TestRegisterValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(alice))
	cases := []struct {
		chain, kind, url, label, msg string
	}{
		{"", "rpc", "https://a.org", "", "chain id must be 1 to 32 characters"},
		{"Onyx 1", "rpc", "https://a.org", "", "chain id may contain only a-z, 0-9, '-', '.', '_'"},
		{"onyx-1", "grpc", "https://a.org", "", "kind must be one of: rpc, ws, gnoweb, indexer"},
		{"onyx-1", "rpc", "http://a.org", "", "url for kind rpc must start with https://"},
		{"onyx-1", "ws", "https://a.org/websocket", "", "url for kind ws must start with wss://"},
		{"onyx-1", "rpc", "https://a.org/|x", "", "url contains characters that are not allowed"},
		{"onyx-1", "rpc", "https://a.org/(x)", "", "url contains characters that are not allowed"},
		{"onyx-1", "rpc", "https://a.org", strings.Repeat("x", MaxLabelLen+1), ufmt.Sprintf("label must be one line of at most %d bytes", MaxLabelLen)},
		{"onyx-1", "rpc", "https://a.org", "two\nlines", ufmt.Sprintf("label must be one line of at most %d bytes", MaxLabelLen)},
	}
	for _, c := range cases {
		uassert.AbortsWithMessage(t, cur, c.msg, func() {
			Register(cross(cur), c.chain, c.kind, c.url, c.label)
		}, c.chain+" "+c.kind+" "+c.url)
	}
	uassert.Equal(t, 0, endpoints.Size())
}

func TestRegisterDuplicateAndCap(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "onyx-1", "rpc", "https://rpc.example.org:443", "Example")
	uassert.Equal(t, 1, id)
	uassert.AbortsWithMessage(t, cur, "endpoint already listed for this chain", func() {
		Register(cross(cur), "onyx-1", "rpc", "https://rpc.example.org:443", "")
	})
	// The same URL on another chain is a different entry.
	uassert.Equal(t, 2, Register(cross(cur), "gnoland-1", "rpc", "https://rpc.example.org:443", ""))
	for i := 3; i <= MaxEndpointsPerLister; i++ {
		Register(cross(cur), "onyx-1", "rpc", "https://n"+strconv.Itoa(i)+".example.org", "")
	}
	uassert.AbortsWithMessage(t, cur, ufmt.Sprintf("a lister can have at most %d endpoints", MaxEndpointsPerLister), func() {
		Register(cross(cur), "onyx-1", "rpc", "https://one-too-many.example.org", "")
	})
	// Another lister is not affected by alice's cap.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.NotAborts(t, cur, func() {
		Register(cross(cur), "onyx-1", "gnoweb", "https://bob.example.org", "")
	})
}

func TestRemove(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "onyx-1", "rpc", "https://rpc.example.org", "")
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "only the lister can remove this endpoint", func() {
		Remove(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	Remove(cross(cur), id)
	uassert.Equal(t, 0, endpoints.Size())
	uassert.Equal(t, 0, countOf(alice))
	uassert.AbortsWithMessage(t, cur, "unknown endpoint id 1", func() {
		Remove(cross(cur), id)
	})
	// The URL can be listed again after removal.
	uassert.Equal(t, 2, Register(cross(cur), "onyx-1", "rpc", "https://rpc.example.org", ""))
}

func TestProbeVerdicts(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	a := Register(cross(cur), "onyx-1", "rpc", "https://a.example.org", "")
	b := Register(cross(cur), "onyx-1", "rpc", "https://b.example.org", "")
	c := Register(cross(cur), "onyx-1", "rpc", "https://c.example.org", "")
	d := Register(cross(cur), "onyx-1", "rpc", "https://d.example.org", "")

	uassert.True(t, strings.HasPrefix(StatusOf(a), "unknown"), StatusOf(a))

	testing.SetRealm(testing.NewUserRealm(bob))
	Probe(cross(cur), a, 5000, 40, true)
	Probe(cross(cur), b, 5001, 90, true)
	Probe(cross(cur), c, 4900, 30, true) // 100 blocks behind the median
	Probe(cross(cur), d, 0, 3000, false)

	uassert.True(t, strings.HasPrefix(StatusOf(a), "live"), StatusOf(a))
	uassert.True(t, strings.HasPrefix(StatusOf(b), "live"), StatusOf(b))
	uassert.True(t, strings.HasPrefix(StatusOf(c), "lagging"), StatusOf(c))
	uassert.True(t, strings.HasPrefix(StatusOf(d), "down"), StatusOf(d))
	uassert.Equal(t, int64(5000), GetSnapshot(c).Reference)

	// Fastest live endpoint first; lagging and down are excluded.
	live := LiveEndpoints("onyx-1", "rpc")
	uassert.Equal(t, 2, len(live))
	uassert.Equal(t, "https://a.example.org", live[0])
	uassert.Equal(t, "https://b.example.org", live[1])
	uassert.Equal(t, 0, len(LiveEndpoints("onyx-1", "ws")))

	// A second prober outvotes a failing one only with a majority.
	testing.SetRealm(testing.NewUserRealm(carol))
	Probe(cross(cur), d, 5000, 50, true)
	uassert.True(t, strings.HasPrefix(StatusOf(d), "live"), StatusOf(d)) // 1 of 2 ok is not a minority

	// Everything goes stale once probes are old.
	testing.SetHeight(1000 + params.MaxAge + 1)
	uassert.True(t, strings.HasPrefix(StatusOf(a), "stale"), StatusOf(a))
	uassert.Equal(t, 0, len(LiveEndpoints("onyx-1", "rpc")))
}

func TestProbeValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "onyx-1", "rpc", "https://a.example.org", "")
	uassert.AbortsWithMessage(t, cur, "height must not be negative", func() {
		Probe(cross(cur), id, -1, 10, true)
	})
	uassert.AbortsWithMessage(t, cur, ufmt.Sprintf("latency must be between 0 and %d ms", MaxLatencyMs), func() {
		Probe(cross(cur), id, 10, MaxLatencyMs+1, true)
	})
	uassert.AbortsWithMessage(t, cur, "unknown endpoint id 7", func() {
		Probe(cross(cur), 7, 10, 10, true)
	})
	// A failed probe never carries a height.
	Probe(cross(cur), id, 123456, 10, false)
	uassert.Equal(t, int64(0), GetSnapshot(id).Result.Height)
}

func TestProberCapEvictsOnlyStale(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "onyx-1", "rpc", "https://a.example.org", "")
	for i := 0; i < MaxProbersPerEndpoint; i++ {
		testing.SetHeight(int64(100 + i))
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("prober" + strconv.Itoa(i))))
		Probe(cross(cur), id, 1000, 10, true)
	}
	e := mustGet(id)
	uassert.Equal(t, MaxProbersPerEndpoint, e.probes.Size())

	// All slots fresh: a newcomer is refused, nobody is pushed out.
	testing.SetHeight(500)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("newcomer")))
	uassert.AbortsWithMessage(t, cur, "all prober slots of this endpoint hold fresh probes; try again later", func() {
		Probe(cross(cur), id, 1000, 10, true)
	})
	uassert.True(t, e.probes.Has(testutils.TestAddress("prober0").String()))

	// An existing prober can always refresh its own probe.
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("prober0")))
	uassert.NotAborts(t, cur, func() {
		Probe(cross(cur), id, 1001, 10, true)
	})

	// Once the oldest probe is stale, a newcomer takes its slot.
	testing.SetHeight(101 + params.MaxAge + 1) // prober1 (at 101) is now stale, prober0 was refreshed at 500
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("newcomer")))
	Probe(cross(cur), id, 1000, 10, true)
	uassert.Equal(t, MaxProbersPerEndpoint, e.probes.Size())
	uassert.False(t, e.probes.Has(testutils.TestAddress("prober1").String()), "stale prober must be evicted")
	uassert.True(t, e.probes.Has(testutils.TestAddress("prober0").String()), "refreshed prober must stay")
	uassert.True(t, e.probes.Has(testutils.TestAddress("newcomer").String()))
}

func TestProbeBatch(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(200)
	testing.SetRealm(testing.NewUserRealm(alice))
	a := Register(cross(cur), "onyx-1", "rpc", "https://a.example.org", "")
	b := Register(cross(cur), "onyx-1", "gnoweb", "https://b.example.org", "")
	testing.SetRealm(testing.NewUserRealm(bob))
	n := ProbeBatch(cross(cur), ufmt.Sprintf("%d:7000:40:1; %d:7001:60:1\n99:5:5:1", a, b))
	uassert.Equal(t, 2, n) // id 99 does not exist and is skipped
	uassert.True(t, strings.HasPrefix(StatusOf(a), "live"), StatusOf(a))
	uassert.True(t, strings.HasPrefix(StatusOf(b), "live"), StatusOf(b))

	uassert.AbortsWithMessage(t, cur, "malformed entry: 1:2:3", func() {
		ProbeBatch(cross(cur), "1:2:3")
	})
	uassert.AbortsWithMessage(t, cur, "malformed entry: 1:2:3:yes", func() {
		ProbeBatch(cross(cur), "1:2:3:yes")
	})
	long := strings.Repeat("1:1:1:1;", MaxBatchLines+1)
	uassert.AbortsWithMessage(t, cur, ufmt.Sprintf("at most %d entries per batch", MaxBatchLines), func() {
		ProbeBatch(cross(cur), long)
	})
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(300)
	out := Render("")
	uassert.True(t, strings.Contains(out, "No endpoints listed yet"), out)

	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "onyx-1", "rpc", "https://rpc.example.org", "Example | *bold*")
	testing.SetRealm(testing.NewUserRealm(bob))
	Probe(cross(cur), id, 9000, 55, true)

	out = Render("")
	uassert.True(t, strings.Contains(out, "## onyx-1"), out)
	uassert.True(t, strings.Contains(out, "`https://rpc.example.org`"), out)
	uassert.True(t, strings.Contains(out, "🟢 live"), out)
	uassert.True(t, strings.Contains(out, "55 ms"), out)
	uassert.True(t, strings.Contains(out, "Reference height: 9000"), out)
	uassert.True(t, strings.Contains(out, "**1 endpoint** on **1 chain**, observed by **1 prober**"), out)
	uassert.False(t, strings.Contains(out, "Example | *bold*"), "label must be escaped in a table cell")
	uassert.False(t, strings.Contains(out, "✅"+" |"), "unknown lister must not get the validator badge")

	detail := Render("e/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(detail, "# Endpoint #1"), detail)
	uassert.True(t, strings.Contains(detail, "| yes | 9000 | 55 ms |"), detail)
	uassert.True(t, strings.Contains(out, "(/r/g1e8vfg5h2z2s4ejgycjgwpymgjhjcskm8rzzxgw/rpcatlas:e/1)"), "endpoint link must name the realm path")
	uassert.True(t, strings.Contains(out, "(/r/g1e8vfg5h2z2s4ejgycjgwpymgjhjcskm8rzzxgw/rpcatlas$help&func=Register&"), "tx link must name the realm path")
	uassert.True(t, strings.Contains(out, "url=https%3A%2F%2F"), "tx link arguments must be url-encoded")
	uassert.True(t, strings.Contains(Render("e/999"), "Unknown endpoint"))
	uassert.True(t, strings.Contains(Render("e/abc"), "Unknown endpoint"))
}

func TestProbeTargets(cur realm, t *testing.T) {
	resetState()
	uassert.Equal(t, "", ProbeTargets())
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "onyx-1", "rpc", "https://a.example.org:443", "A label with spaces")
	Register(cross(cur), "onyx-1", "ws", "wss://a.example.org/websocket", "")
	uassert.Equal(t, "1 rpc onyx-1 https://a.example.org:443\n2 ws onyx-1 wss://a.example.org/websocket\n", ProbeTargets())
}

func TestIsActiveValidatorOperatorUnknown(t *testing.T) {
	uassert.False(t, IsActiveValidatorOperator(alice))
}

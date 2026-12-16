package realmatlas

import (
	"strings"
	"testing"
)

const (
	keeper = address("g1yfw3upppgepahra50lkyrtthc95t0rvpwutmd5")
	sailor = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
)

func reset() {
	islands = nil
	index = map[string]int{}
	events = nil
	totalTips, totalFlags = 0, 0
}

func asUser(who address) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
}

func TestRegisterHeartbeatFlag(cur realm, t *testing.T) {
	reset()
	asUser(sailor)
	id := Register(cross(cur), "gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/harbour", "")
	if id < seedCount || IslandCount() != seedCount+1 {
		t.Fatalf("register id=%d count=%d", id, IslandCount())
	}
	if again := Register(cross(cur), "gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/harbour", ""); again != id {
		t.Fatalf("dedupe failed: %d", again)
	}
	Heartbeat(cross(cur), "gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/harbour")
	PlantFlag(cross(cur), "gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/harbour")
	if islands[0].Activity != 1 || islands[0].Flags != 1 {
		t.Fatalf("activity/flags: %+v", islands[0])
	}
	if !strings.Contains(Lookup(islands[0].Path), "Harbour") {
		t.Fatalf("lookup: %s", Lookup(islands[0].Path))
	}
}

func TestBatchKeeperOnly(cur realm, t *testing.T) {
	reset()
	asUser(keeper)
	chartedBy = address("g1jxtwc3wjvfxqq843mck2ptr2a4whudkps5yjs7") // test realm caller
	out := RegisterBatch(cross(cur), "gno.land/r/demo/counter\ngno.land/r/demo/profile\ngno.land/r/demo/counter\njunk")
	if !strings.Contains(out, "charted=2") || IslandCount() != seedCount+1 {
		t.Fatalf("batch: %s count=%d", out, IslandCount())
	}
}

func TestRenderViews(cur realm, t *testing.T) {
	reset()
	chartedBy = address("g1jxtwc3wjvfxqq843mck2ptr2a4whudkps5yjs7")
	asUser(keeper)
	RegisterBatch(cross(cur), "gno.land/r/demo/counter\ngno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/harbour")
	for _, p := range []string{"", "leaderboard", "island/demo/profile", "search/profile"} {
		out := Render(p)
		if len(out) < 100 {
			t.Fatalf("render %q too short", p)
		}
	}
	if !strings.Contains(Render(""), "![The Realm Atlas Ocean](<data:image/svg+xml;utf8,%3Csvg") || !strings.Contains(Render(""), "4392 islands charted") {
		t.Fatalf("ocean render missing svg image/count")
	}
	rx, ry := 0, 0
	_ = rx
	_ = ry
	region := Render("region/0/0")
	if !strings.Contains(region, "Sea 0,0") {
		t.Fatalf("region render: %.80s", region)
	}
}

package tavern_ping

import (
	"strings"
	"testing"
)

var player = address("g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh")

func reset() {
	houseTicks, lastTickHeight = 0, 0
	pings, lastPinger, lastPingHeight, lastMessage = 0, "", 0, ""
}

func TestHouseTickOnlyHouse(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(house))
	if got := HouseTick(cross(cur)); got != 1 {
		t.Fatalf("HouseTick() = %d, want 1", got)
	}

	testing.SetRealm(testing.NewUserRealm(player))
	if rec := revive(func() { HouseTick(cross(cur)) }); rec == nil {
		t.Fatalf("expected non-house caller to panic")
	}
	if houseTicks != 1 {
		t.Fatalf("non-house caller changed houseTicks to %d", houseTicks)
	}
}

func TestPing(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(player))
	if got := Ping(cross(cur), "hola"); got != 1 {
		t.Fatalf("Ping() = %d, want 1", got)
	}
	if lastPinger != player {
		t.Fatalf("lastPinger = %s, want %s", lastPinger, player)
	}
	if lastMessage != "hola" {
		t.Fatalf("lastMessage = %q, want %q", lastMessage, "hola")
	}
}

func TestPingRejectsBadMessages(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(player))
	bad := []string{"", strings.Repeat("a", MaxMessageLen+1), "caña", "a\nb", "\x00"}
	for _, m := range bad {
		if rec := revive(func() { Ping(cross(cur), m) }); rec == nil {
			t.Fatalf("expected Ping(%q) to panic", m)
		}
	}
	if pings != 0 {
		t.Fatalf("bad messages changed pings to %d", pings)
	}
}

func TestStateJSON(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(player))
	Ping(cross(cur), `say "hi"`)
	got := StateJSON()
	for _, want := range []string{
		`"house":"` + house.String() + `"`,
		`"houseTicks":0`,
		`"pings":1`,
		`"lastPinger":"` + player.String() + `"`,
		`"lastMessage":"say \"hi\""`,
	} {
		if !strings.Contains(got, want) {
			t.Fatalf("StateJSON() = %s, missing %s", got, want)
		}
	}
}

func TestRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(player))
	Ping(cross(cur), "[x](javascript:alert(1))")
	out := Render("")
	if !strings.Contains(out, "Pings: **1**") {
		t.Fatalf("Render missing ping count:\n%s", out)
	}
	if strings.Contains(out, "[x](javascript") {
		t.Fatalf("Render did not sanitize the message:\n%s", out)
	}
	if !strings.Contains(out, "$help&func=Ping") {
		t.Fatalf("Render missing tx link:\n%s", out)
	}
}

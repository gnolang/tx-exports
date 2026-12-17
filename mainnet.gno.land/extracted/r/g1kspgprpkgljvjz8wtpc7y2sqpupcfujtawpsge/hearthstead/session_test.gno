package hearthstead

import (
	"strings"
	"testing"
	"time"
)

var sessKey = chainAddr(900)

func TestSessionPlaysForOwner(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "Join first", func() { AuthorizeSession(cross(cur), sessKey, 24) })
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	mustAbort(t, "hours must be between", func() { AuthorizeSession(cross(cur), sessKey, 0) })
	mustAbort(t, "hours must be between", func() { AuthorizeSession(cross(cur), sessKey, MaxSessionHours+1) })
	mustAbort(t, "invalid session address", func() { AuthorizeSession(cross(cur), alice, 24) })
	AuthorizeSession(cross(cur), sessKey, 24)
	k, until := SessionOf(alice)
	if k != sessKey || until.IsZero() {
		t.Fatal("session not recorded")
	}

	// The session key acts as Alice.
	testing.SetRealm(testing.NewUserRealm(sessKey))
	fx, fy := findTile(func(x, y int) bool { return isGrass(x, y) && nearTerrain(x, y, 1, TForest) })
	place(alice, fx, fy)
	StartJob(cross(cur), "woodcutting")
	v, _ := GetVillager(alice)
	if v.Job != Woodcutting {
		t.Fatal("session did not act for its owner")
	}
	if _, isVillager := villagers[sessKey]; isVillager {
		t.Fatal("session key became a villager")
	}
	if _, isVillager := villagers[sessKey]; isVillager {
		t.Fatal("session key is a villager")
	}

	// But it cannot move value out or make more sessions.
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	testing.SetRealm(testing.NewUserRealm(sessKey))
	mustAbort(t, "own wallet", func() { Transfer(cross(cur), bob, 1) })
	mustAbort(t, "own wallet", func() { Give(cross(cur), "Bob", "wood", 1) })
	mustAbort(t, "own wallet", func() { AuthorizeSession(cross(cur), chainAddr(901), 24) })

	// After it expires it is just a stranger.
	skip(25 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(sessKey))
	mustAbort(t, "Join first", func() { Collect(cross(cur)) })
	noNegatives(t)
}

func TestSessionReplaceAndRevoke(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	mustAbort(t, "villager itself", func() { AuthorizeSession(cross(cur), alice, 24) })
	AuthorizeSession(cross(cur), sessKey, 24)
	testing.SetRealm(testing.NewUserRealm(alice))
	mustAbort(t, "plays for someone else", func() { AuthorizeSession(cross(cur), sessKey, 24) })

	// A new key replaces the old one.
	testing.SetRealm(testing.NewUserRealm(bob))
	AuthorizeSession(cross(cur), chainAddr(901), 2)
	if _, still := sessions[sessKey]; still {
		t.Fatal("old session should be gone")
	}
	// The session can end itself.
	testing.SetRealm(testing.NewUserRealm(chainAddr(901)))
	RevokeSession(cross(cur))
	if k, _ := SessionOf(bob); k != "" {
		t.Fatal("session not revoked")
	}
	mustAbort(t, "no session to revoke", func() { RevokeSession(cross(cur)) })
}

func TestWalkSpeedLimit(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	gx, gy := findTile(func(x, y int) bool {
		for d := 0; d <= 12; d++ {
			if !walkable(terrainAt(x+d, y)) {
				return false
			}
		}
		return true
	})
	place(alice, gx, gy)
	villagers[alice].LastMove = time.Now()
	mustAbort(t, "too far to walk so quickly", func() { Walk(cross(cur), gx+3, gy) })
	Walk(cross(cur), gx+2, gy) // the slack allows a step or two at once
	Walk(cross(cur), gx+2, gy) // standing still is fine
	skip(time.Second)          // one block: 5 seconds of walking
	testing.SetRealm(testing.NewUserRealm(alice))
	Walk(cross(cur), gx+12, gy)
	v, _ := GetVillager(alice)
	if v.X != gx+12 || v.Y != gy || v.walking(time.Now()) {
		t.Fatal("walk did not move the villager there instantly")
	}
	wx, wy := findTile(func(x, y int) bool { return terrainAt(x, y) == TWater })
	mustAbort(t, "cannot stand on water", func() { Walk(cross(cur), wx, wy) })
	mustAbort(t, "outside the world", func() { Walk(cross(cur), -1, 0) })
}

func TestLiveAPI(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	buildNow(Well, hx+2, hy)
	give(alice, Bundle{Wood: 100})
	Propose(cross(cur), "House", hx+1, hy)
	AuthorizeSession(cross(cur), sessKey, 3)
	out := Render("api/live/alice")
	mustHave(t, out, `"buildings":[[1,2,`, `"sites":[{"id":1,"kind":0`, `"by":"Alice"`, `"me":{"name":"Alice"`, `"session":"`+sessKey.String()+`"`, `"villagers":[{"name":"Alice"`)
	if strings.Count(out, "{") != strings.Count(out, "}") || strings.Count(out, "[") != strings.Count(out, "]") {
		t.Fatal("unbalanced JSON")
	}
	mustNotHave(t, Render("api/live"), `"me":`)
	mustNotHave(t, Render("api/live/<script>"), `"me":`, "<script>")
	mustHave(t, Render("api/live/"+alice.String()), `"me":{"name":"Alice"`)
	mustNotHave(t, Render("api/live/"+bob.String()), `"me":`)
}

// Keys are granted without the key's consent, so a stranger's address named as
// someone's key must be able to take itself back, and stale grants must not
// crash pages.
func TestSessionKeyCannotBeHijacked(cur realm, t *testing.T) {
	reset()
	victim := chainAddr(901)
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	AuthorizeSession(cross(cur), victim, 1) // Alice names a stranger as her key

	// The stranger can still join: signing Join frees the address.
	testing.SetRealm(testing.NewUserRealm(victim))
	Join(cross(cur), "Victim")
	if _, ok := villagers[victim]; !ok {
		t.Fatal("victim could not join")
	}
	if k, _ := SessionOf(alice); k != "" {
		t.Fatal("alice still holds the victim as her key")
	}
	if AgentPlaying(alice) {
		t.Fatal("stale agent")
	}

	// An expired key that changes hands leaves no dangling pointer behind.
	k2 := chainAddr(902)
	testing.SetRealm(testing.NewUserRealm(alice))
	AuthorizeSession(cross(cur), k2, 1)
	sessions[k2].Expires = time.Now().Add(-time.Minute) // let it expire
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	AuthorizeSession(cross(cur), k2, 24) // Bob takes the expired key
	testing.SetRealm(testing.NewUserRealm(alice))
	mustAbort(t, "no session", func() { RevokeSession(cross(cur)) })
	if k, _ := SessionOf(bob); k != k2 {
		t.Fatal("bob lost his key")
	}
	AuthorizeSession(cross(cur), chainAddr(903), 24) // must not delete Bob's key
	if k, _ := SessionOf(bob); k != k2 {
		t.Fatal("alice deleted bob's key")
	}
	_ = Render("v/Bob")
	_ = Render("api/live/" + bob.String())
}

// Borrowed gold stays with the borrower until the loan is repaid.
func TestNoGivingWhileInDebt(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	bankCash = 100
	Borrow(cross(cur), 20)
	mustAbort(t, "repay your bank loan", func() { Give(cross(cur), "Bob", "gold", 5) })
	mustAbort(t, "repay your bank loan", func() { Give(cross(cur), "Bob", "wood", 1) })
	mustAbort(t, "repay your bank loan", func() { Transfer(cross(cur), bob, 5) })
	Repay(cross(cur), 0)
	villagers[alice].Res[Gold] += 10
	Give(cross(cur), "Bob", "gold", 5)
}

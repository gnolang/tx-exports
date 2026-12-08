package hearthstead

import (
	"testing"
	"time"
)

func goToChest(cur realm, t *testing.T) {
	GoHome(cross(cur))
	villagers[alice].IX, villagers[alice].IY = isleChestX+1, isleChestY+1
}

func TestDailyChestOncePerDayAtHome(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	mustAbort(t, "go home to your island", func() { OpenChest(cross(cur)) })
	GoHome(cross(cur)) // the jetty is too far from the chest
	mustAbort(t, "walk up to your chest", func() { OpenChest(cross(cur)) })
	villagers[alice].IX, villagers[alice].IY = isleChestX+1, isleChestY+1

	before := villagers[alice].Res
	out := OpenChest(cross(cur))
	mustHave(t, out, "Day 1 chest:")
	v := villagers[alice]
	if v.ChestStreak != 1 || v.LastChest == "" || v.chestReady(time.Now()) {
		t.Fatal("chest not recorded")
	}
	if v.Res[Gold] <= before[Gold] {
		t.Fatal("every chest has some gold")
	}
	mustAbort(t, "already opened today's chest", func() { OpenChest(cross(cur)) })

	// The gift is fixed by address and day.
	g1 := chestRoll(alice, 100, 3)
	g2 := chestRoll(alice, 100, 3)
	if g1.describe() != g2.describe() {
		t.Fatal("chest roll should be deterministic")
	}
	noNegatives(t)
}

func TestChestStreakGrowsAndResets(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	goToChest(cur, t)
	for day := 1; day <= ChestStreakCycle+1; day++ {
		OpenChest(cross(cur))
		want := (day-1)%ChestStreakCycle + 1
		eq(t, "streak day", int64(villagers[alice].ChestStreak), int64(want))
		skip(24 * time.Hour)
		testing.SetRealm(testing.NewUserRealm(alice))
	}
	// Day 7 is the big one.
	big := chestRoll(alice, 1, ChestStreakCycle)
	small := chestRoll(alice, 1, 1)
	if big.Res[Gold] < small.Res[Gold]+15 {
		t.Fatal("day 7 should give much more gold")
	}
	// Missing a day starts the streak again.
	skip(48 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	OpenChest(cross(cur))
	eq(t, "streak after a missed day", int64(villagers[alice].ChestStreak), 1)
	noNegatives(t)
}

func TestChestProduceFallsBackToFoodWhenDepotIsFull(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	goToChest(cur, t)
	is := islands[alice]
	is.Produce[CropWheat] = depotCap[is.DepotLevel] // full
	// Find a day whose chest gives produce.
	day := dayOf(time.Now())
	var g ChestGift
	for skipDays := 0; skipDays < 60; skipDays++ {
		g = chestRoll(alice, day+int64(skipDays), 1)
		if g.Crop >= 0 {
			if skipDays > 0 {
				skip(time.Duration(skipDays) * 24 * time.Hour)
				testing.SetRealm(testing.NewUserRealm(alice))
			}
			break
		}
	}
	if g.Crop < 0 {
		t.Skip("no produce chest in 60 days")
	}
	food := villagers[alice].Res[Food]
	OpenChest(cross(cur))
	eq(t, "depot unchanged when full", is.stored(), depotCap[is.DepotLevel])
	if villagers[alice].Res[Food] < food+g.Units*crops[g.Crop].FoodValue {
		t.Fatal("produce should be cooked into food when the depot is full")
	}
	out := Render("api/live/alice")
	mustHave(t, out, `"chestReady":false`, `"chestStreak":1`, `"lastChest":"`)
}

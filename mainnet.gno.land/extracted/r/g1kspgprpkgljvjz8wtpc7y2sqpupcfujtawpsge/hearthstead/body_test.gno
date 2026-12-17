package hearthstead

import (
	"strings"
	"testing"
	"time"
)

func TestSkillLevels(cur realm, t *testing.T) {
	eq(t, "start", int64(skillLevel(0)), 1)
	eq(t, "30 xp", int64(skillLevel(30)), 2)
	eq(t, "89 xp", int64(skillLevel(89)), 2)
	eq(t, "90 xp", int64(skillLevel(90)), 3)
	eq(t, "no top level", int64(skillLevel(15*100*99)), 100)
	eq(t, "just below 100", int64(skillLevel(15*100*99-1)), 99)
	for xp := int64(0); xp < 2000; xp += 7 {
		lv := int64(skillLevel(xp))
		if 15*lv*(lv-1) > xp || 15*(lv+1)*lv <= xp {
			t.Fatalf("level %d wrong for %d xp", lv, xp)
		}
	}
}

func TestTrainAtTheYard(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	v := villagers[alice]
	place(alice, 40, 40)
	mustAbort(t, "training yard", func() { Train(cross(cur), "strength") })
	place(alice, YardX+1, YardY)
	mustAbort(t, "train strength, endurance or agility", func() { Train(cross(cur), "juggling") })
	cap0 := v.staminaCap()
	eq(t, "plain training", Train(cross(cur), "endurance"), TrainXP)
	Train(cross(cur), "endurance")
	Train(cross(cur), "endurance")
	eq(t, "endurance 2", int64(v.level(SkillEnd)), 2)
	eq(t, "a level raises stamina, endurance more", int64(v.staminaCap()), int64(cap0+4+6))

	// protein for the day doubles what training gives
	v.Res[Food] = 20
	v.StaminaAt = time.Now()
	v.Stamina = 0
	Eat(cross(cur), 13)
	kcal, protein := v.fedToday(time.Now())
	eq(t, "kcal counted", kcal, 13*FoodKcal)
	eq(t, "protein counted", protein, 13*FoodProtein)
	v.setStamina(50, time.Now())
	eq(t, "well fed training", Train(cross(cur), "strength"), 2*TrainXP)

	// strength adds to what a swing brings in
	v.Skill[SkillStr] = 30 + 60 + 90 // level 4
	eq(t, "strength bonus", v.strPct(), 109)

	// nothing gets built on the yard
	give(alice, Bundle{Wood: 50})
	mustAbort(t, "the training yard is there", func() { PlaceBlock(cross(cur), "torch", YardX, YardY) })
}

func TestEatProduce(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	v := villagers[alice]
	mustAbort(t, "your chest has only 0 wheat", func() { EatProduce(cross(cur), "wheat", 1) })
	is := islandOf(alice)
	is.Produce[CropWheat] = 20
	v.setStamina(10, time.Now())
	eq(t, "ate", EatProduce(cross(cur), "wheat", 3), 3)
	_, protein := v.fedToday(time.Now())
	eq(t, "wheat protein", protein, 39)
	eq(t, "stamina from calories", int64(v.staminaNow(time.Now())), int64(10+3*340/40))
	// nobody eats more than FullKcal in a day
	eq(t, "full", EatProduce(cross(cur), "wheat", 10), (FullKcal-3*340)/340)
	mustAbort(t, "full for today", func() { EatProduce(cross(cur), "wheat", 1) })
}

func TestCraftAndWearGear(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	v := villagers[alice]
	mustAbort(t, "needs", func() { CraftGear(cross(cur), "iron mail") })
	mustAbort(t, "unknown gear", func() { CraftGear(cross(cur), "cape") })
	give(alice, Bundle{Food: 50, Gold: 100})
	v.Iron = 10
	CraftGear(cross(cur), "iron mail")
	eq(t, "iron spent", v.Iron, 2)
	eq(t, "worn at once", int64(v.Worn[SlotBody]), int64(gearByName("iron mail")+1))
	eq(t, "armour", int64(v.armor()), 4)
	mustAbort(t, "already have", func() { CraftGear(cross(cur), "iron mail") })
	CraftGear(cross(cur), "leather jerkin")
	eq(t, "the slot keeps what you wear", int64(v.Worn[SlotBody]), int64(gearByName("iron mail")+1))
	cap0 := v.staminaCap()
	Wear(cross(cur), "leather jerkin")
	eq(t, "jerkin adds stamina", int64(v.staminaCap()), int64(cap0+10))
	Wear(cross(cur), "leather jerkin")
	eq(t, "taken off", int64(v.Worn[SlotBody]), 0)
	mustAbort(t, "you have no", func() { Wear(cross(cur), "iron helm") })
	if !strings.Contains(renderAPILive("Alice", time.Now()), `"skills":[`) {
		t.Fatal("the body reaches the client")
	}
}

func TestSpar(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	place(bob, 30, 30)
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	place(alice, YardX, YardY)
	mustAbort(t, "you cannot spar yourself", func() { Spar(cross(cur), "Alice") })
	mustAbort(t, "Bob is not at the training yard", func() { Spar(cross(cur), "Bob") })
	place(bob, YardX+1, YardY+1)
	// a much stronger villager always wins
	villagers[alice].Skill = [numSkills]int64{3000, 3000, 3000}
	if !Spar(cross(cur), "Bob") {
		t.Fatal("the stronger villager should win")
	}
	eq(t, "winner learns", villagers[alice].Skill[SkillAgi], 3006)
	for i := 1; i < MaxSpars; i++ {
		Spar(cross(cur), "Bob")
	}
	mustAbort(t, "times today", func() { Spar(cross(cur), "Bob") })
}

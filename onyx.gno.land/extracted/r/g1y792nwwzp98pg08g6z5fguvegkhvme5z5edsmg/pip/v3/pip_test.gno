package pip

import (
	"chain"
	"strconv"
	"strings"
	"testing"
	"time"

	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetTestState() {
	pets = avl.Tree{}
	nextPet = 0
}

const testPkgPath = "gno.land/r/dev/pip"

// adoptPet creates a pet owned by owner with the given name.
func adoptPet(cur realm, t *testing.T, owner address, name string) int64 {
	testing.SetRealm(testing.NewUserRealm(owner))
	return AdoptPet(cross(cur), name)
}

// setPet applies fn to the stored pet and saves it back.
func setPet(id int64, fn func(p *Pet)) {
	key := strconv.FormatInt(id, 10)
	v := pets.Get(key)
	p := v.(*Pet)
	fn(p)
	pets.Set(key, p)
}

func TestAdoptPet(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner1")
	id := adoptPet(cur, t, owner, "Pip")
	uassert.Equal(t, int64(1), id)
	uassert.Equal(t, int64(1), PetCount())
	uassert.Equal(t, int64(1), MyPet(owner))

	p := GetPet(id)
	uassert.Equal(t, "Pip", p.Name)
	uassert.Equal(t, owner, p.Owner)
	uassert.Equal(t, int64(100), p.Hunger)
	uassert.Equal(t, int64(100), p.Happiness)
	uassert.Equal(t, int64(100), p.Energy)
	uassert.Equal(t, int64(0), p.CareCount)
	uassert.False(t, p.Abandoned)
	uassert.Equal(t, "Baby", p.Stage())
	uassert.Equal(t, "Happy", p.Status())
	uassert.True(t, p.BornAt.Equal(time.Now()))
	// Fun extras: no streak yet, diary opens with the hatch.
	uassert.Equal(t, int64(0), p.Streak)
	uassert.Equal(t, int64(0), p.LastCareDay)
	uassert.Equal(t, "Baby", p.LastStage)
	uassert.Equal(t, "Day 1: Pip hatched", p.Diary)
}

func TestAdoptPetGuards(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner2")

	// Empty name.
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "give your gnome a name", func() {
		AdoptPet(cross(cur), "")
	})

	// Name too long (25 chars).
	uassert.AbortsContains(t, cur, "too long", func() {
		AdoptPet(cross(cur), "abcdefghijklmnopqrstuvwxyz"[:25])
	})

	// A 24-char name is fine.
	id := AdoptPet(cross(cur), "abcdefghijklmnopqrstuvwxyz"[:24])
	uassert.Equal(t, int64(1), id)

	// A second live pet is refused.
	uassert.AbortsContains(t, cur, "already have a pet", func() {
		AdoptPet(cross(cur), "Second")
	})
	uassert.Equal(t, int64(1), PetCount())

	// But owning only an abandoned pet does NOT block a new adoption.
	setPet(id, func(p *Pet) {
		p.Hunger = 0
		p.Happiness = 0
		p.Energy = 0
		p.LastUpdate = time.Now().Add(-25 * time.Hour)
	})
	uassert.True(t, GetPet(id).Abandoned)
	id2 := AdoptPet(cross(cur), "Fresh")
	uassert.Equal(t, int64(2), id2)
	uassert.Equal(t, id2, MyPet(owner))
}

func TestCareEffects(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner3")
	id := adoptPet(cur, t, owner, "Pip")

	// Drop the stats, then care: each action restores exactly 20.
	setPet(id, func(p *Pet) {
		p.Hunger = 50
		p.Happiness = 40
		p.Energy = 30
		p.LastFed = time.Now().Add(-61 * time.Second)
		p.LastPlayed = time.Now().Add(-61 * time.Second)
		p.LastRested = time.Now().Add(-61 * time.Second)
	})
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.Equal(t, int64(70), Feed(cross(cur), id))
	// The Feed may also have found a mushroom (+5 Happiness) if the
	// treat rule fired at this block height — account for it.
	wantHappy := int64(40)
	if treatFound(runtime.ChainHeight(), id) {
		wantHappy = 45
	}
	uassert.Equal(t, wantHappy, GetPet(id).Happiness)
	uassert.Equal(t, wantHappy+20, Play(cross(cur), id))
	uassert.Equal(t, int64(50), Rest(cross(cur), id))
	uassert.Equal(t, int64(3), GetPet(id).CareCount)

	// Caps at 100: feed a nearly-full pet.
	setPet(id, func(p *Pet) {
		p.Hunger = 95
		p.LastFed = time.Now().Add(-61 * time.Second)
	})
	uassert.Equal(t, int64(100), Feed(cross(cur), id))
}

func TestCooldown(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner4")
	id := adoptPet(cur, t, owner, "Pip")

	testing.SetRealm(testing.NewUserRealm(owner))
	Feed(cross(cur), id)

	// An instant repeat of the SAME action is blocked.
	uassert.AbortsContains(t, cur, "cooling down", func() {
		Feed(cross(cur), id)
	})

	// A DIFFERENT action is not blocked by Feed's cooldown.
	uassert.Equal(t, int64(100), Play(cross(cur), id))

	// After 61s the cooldown has passed and Feed works again.
	setPet(id, func(p *Pet) {
		p.LastFed = time.Now().Add(-61 * time.Second)
	})
	Feed(cross(cur), id)

	// But 59s is still inside the cooldown.
	setPet(id, func(p *Pet) {
		p.LastFed = time.Now().Add(-59 * time.Second)
	})
	uassert.AbortsContains(t, cur, "cooling down", func() {
		Feed(cross(cur), id)
	})
}

func TestDecay(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner5")
	id := adoptPet(cur, t, owner, "Pip")

	// 3600s of neglect = 6 points off every stat.
	setPet(id, func(p *Pet) {
		p.LastUpdate = time.Now().Add(-3600 * time.Second)
	})
	p := GetPet(id)
	uassert.Equal(t, int64(94), p.Hunger)
	uassert.Equal(t, int64(94), p.Happiness)
	uassert.Equal(t, int64(94), p.Energy)

	// A read does not persist decay: LastUpdate is unchanged, so a
	// second read shows the same numbers.
	p2 := GetPet(id)
	uassert.Equal(t, int64(94), p2.Hunger)
	stored := pets.Get(strconv.FormatInt(id, 10)).(*Pet)
	uassert.True(t, stored.LastUpdate.Equal(time.Now().Add(-3600*time.Second)))

	// Decay floors at 0, never below.
	setPet(id, func(p *Pet) {
		p.LastUpdate = time.Now().Add(-200000 * time.Second)
	})
	p = GetPet(id)
	uassert.Equal(t, int64(0), p.Hunger)
	uassert.Equal(t, int64(0), p.Happiness)
	uassert.Equal(t, int64(0), p.Energy)

	// 599s is not a full interval: no decay yet.
	setPet(id, func(p *Pet) {
		p.Hunger = 80
		p.Happiness = 80
		p.Energy = 80
		p.LastUpdate = time.Now().Add(-599 * time.Second)
	})
	p = GetPet(id)
	uassert.Equal(t, int64(80), p.Hunger)
}

func TestEvolution(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner6")
	id := adoptPet(cur, t, owner, "Pip")

	// Newborn: Baby.
	uassert.Equal(t, "Baby", GetPet(id).Stage())

	// A day old but only 9 cares: still Baby.
	setPet(id, func(p *Pet) {
		p.BornAt = time.Now().Add(-25 * time.Hour)
		p.CareCount = 9
	})
	uassert.Equal(t, "Baby", GetPet(id).Stage())

	// A day old with 10 cares: Grown.
	setPet(id, func(p *Pet) {
		p.CareCount = 10
	})
	uassert.Equal(t, "Grown", GetPet(id).Stage())

	// A week old with 49 cares: still Grown.
	setPet(id, func(p *Pet) {
		p.BornAt = time.Now().Add(-8 * 24 * time.Hour)
		p.CareCount = 49
	})
	uassert.Equal(t, "Grown", GetPet(id).Stage())

	// A week old with 50 cares: Elder.
	setPet(id, func(p *Pet) {
		p.CareCount = 50
	})
	uassert.Equal(t, "Elder", GetPet(id).Stage())
}

func TestAbandonment(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner7")
	id := adoptPet(cur, t, owner, "Pip")

	// Stats at 0 but only 23h of neglect: not abandoned yet.
	setPet(id, func(p *Pet) {
		p.Hunger = 0
		p.Happiness = 0
		p.Energy = 0
		p.LastUpdate = time.Now().Add(-23 * time.Hour)
	})
	p := GetPet(id)
	uassert.False(t, p.Abandoned)
	uassert.Equal(t, "Lonely — needs care", p.Status())
	// Not abandoned yet, so it is still the owner's live pet.
	uassert.Equal(t, id, MyPet(owner))

	// 25h of neglect: abandoned.
	setPet(id, func(p *Pet) {
		p.LastUpdate = time.Now().Add(-25 * time.Hour)
	})
	p = GetPet(id)
	uassert.True(t, p.Abandoned)
	uassert.Equal(t, "Abandoned — adopt me!", p.Status())
	uassert.Equal(t, int64(-1), MyPet(owner))

	// High stats but 25h of neglect: stats decay to 0 first, so the
	// pet is abandoned too (100 points = ~16.7h to hit 0).
	setPet(id, func(p *Pet) {
		p.Hunger = 100
		p.Happiness = 100
		p.Energy = 100
		p.LastUpdate = time.Now().Add(-25 * time.Hour)
	})
	uassert.True(t, GetPet(id).Abandoned)
}

func TestAdoptAbandoned(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner8")
	stranger := testutils.TestAddress("stranger8")
	id := adoptPet(cur, t, owner, "Pip")

	// Not abandoned yet: a stranger cannot adopt.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "not abandoned", func() {
		AdoptAbandoned(cross(cur), id)
	})

	// Neglect the pet, then the stranger adopts.
	setPet(id, func(p *Pet) {
		p.Hunger = 0
		p.Happiness = 0
		p.Energy = 0
		p.LastUpdate = time.Now().Add(-25 * time.Hour)
		p.CareCount = 7
	})
	newID := AdoptAbandoned(cross(cur), id)
	uassert.Equal(t, id, newID)
	p := GetPet(id)
	uassert.Equal(t, stranger, p.Owner)
	uassert.Equal(t, "Pip", p.Name) // name kept
	uassert.Equal(t, int64(7), p.CareCount)
	uassert.Equal(t, int64(60), p.Hunger)
	uassert.Equal(t, int64(60), p.Happiness)
	uassert.Equal(t, int64(60), p.Energy)
	uassert.False(t, p.Abandoned)
	uassert.Equal(t, id, MyPet(stranger))
	uassert.Equal(t, int64(-1), MyPet(owner))

	// The old owner cannot adopt their own pet — even now that it
	// belongs to someone else, the guard is about ownership.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "cannot adopt their own pet", func() {
		AdoptAbandoned(cross(cur), id)
	})

	// A stranger who already owns a live pet cannot adopt.
	other := testutils.TestAddress("other8")
	id2 := adoptPet(cur, t, other, "Second")
	setPet(id2, func(p *Pet) {
		p.Hunger = 0
		p.Happiness = 0
		p.Energy = 0
		p.LastUpdate = time.Now().Add(-25 * time.Hour)
	})
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "already have a pet", func() {
		AdoptAbandoned(cross(cur), id2)
	})
}

func TestOwnerRevives(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner9")
	id := adoptPet(cur, t, owner, "Pip")

	setPet(id, func(p *Pet) {
		p.Hunger = 0
		p.Happiness = 0
		p.Energy = 0
		p.LastUpdate = time.Now().Add(-25 * time.Hour)
	})
	uassert.True(t, GetPet(id).Abandoned)

	// The owner cares: the pet revives, Hunger jumps to 20.
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.Equal(t, int64(20), Feed(cross(cur), id))
	p := GetPet(id)
	uassert.False(t, p.Abandoned)
	uassert.Equal(t, int64(20), p.Hunger)
	uassert.Equal(t, id, MyPet(owner))
}

func TestStrangerCannotCare(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner10")
	stranger := testutils.TestAddress("stranger10")
	id := adoptPet(cur, t, owner, "Pip")

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "only the pet's owner can care", func() {
		Feed(cross(cur), id)
	})
	uassert.AbortsContains(t, cur, "only the pet's owner can care", func() {
		Play(cross(cur), id)
	})
	uassert.AbortsContains(t, cur, "only the pet's owner can care", func() {
		Rest(cross(cur), id)
	})
	uassert.Equal(t, int64(100), GetPet(id).Hunger)
	uassert.Equal(t, int64(0), GetPet(id).CareCount)
}

func TestMyPet(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner11")
	uassert.Equal(t, int64(-1), MyPet(owner))
	id := adoptPet(cur, t, owner, "Pip")
	uassert.Equal(t, id, MyPet(owner))

	// Unknown pet IDs panic. GetPet takes no realm argument, so its
	// panic is a same-realm panic: PanicsContains, not AbortsContains.
	uassert.PanicsContains(t, cur, "unknown pet ID", func() {
		GetPet(999)
	})
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "unknown pet ID", func() {
		Feed(cross(cur), 999)
	})
}

func TestStreak(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner13")
	id := adoptPet(cur, t, owner, "Pip")
	today := time.Now().Unix() / 86400

	// No streak at birth.
	uassert.Equal(t, int64(0), GetPet(id).Streak)

	// First care starts the streak at 1.
	testing.SetRealm(testing.NewUserRealm(owner))
	Feed(cross(cur), id)
	uassert.Equal(t, int64(1), GetPet(id).Streak)
	uassert.Equal(t, today, GetPet(id).LastCareDay)

	// Same-day care (different action) does not double-count.
	setPet(id, func(p *Pet) {
		p.LastPlayed = time.Now().Add(-61 * time.Second)
	})
	Play(cross(cur), id)
	uassert.Equal(t, int64(1), GetPet(id).Streak)

	// Care "yesterday" (LastCareDay = today-1) extends the streak.
	setPet(id, func(p *Pet) {
		p.LastCareDay = today - 1
		p.LastRested = time.Now().Add(-61 * time.Second)
	})
	Rest(cross(cur), id)
	uassert.Equal(t, int64(2), GetPet(id).Streak)
	uassert.Equal(t, today, GetPet(id).LastCareDay)

	// A missed day (LastCareDay = today-3) resets the streak to 1.
	setPet(id, func(p *Pet) {
		p.LastCareDay = today - 3
		p.LastFed = time.Now().Add(-61 * time.Second)
	})
	Feed(cross(cur), id)
	uassert.Equal(t, int64(1), GetPet(id).Streak)
}

func TestTreat(cur realm, t *testing.T) {
	defer resetTestState()

	// The pure rule: (height + petID) % 4 == 0.
	uassert.True(t, treatFound(0, 4))
	uassert.True(t, treatFound(3, 1))
	uassert.True(t, treatFound(101, 3))
	uassert.False(t, treatFound(0, 1))
	uassert.False(t, treatFound(2, 1))
	uassert.False(t, treatFound(100, 3))

	// End to end: Feed fires the treat exactly when the rule says.
	owner := testutils.TestAddress("owner14")
	id := adoptPet(cur, t, owner, "Pip")
	height := runtime.ChainHeight()
	fires := treatFound(height, id)
	setPet(id, func(p *Pet) {
		p.Happiness = 50
		p.LastUpdate = time.Now()
		p.LastFed = time.Now().Add(-61 * time.Second)
	})
	testing.SetRealm(testing.NewUserRealm(owner))
	Feed(cross(cur), id)
	p := GetPet(id)
	if fires {
		uassert.Equal(t, int64(55), p.Happiness)
		uassert.True(t, strings.Contains(p.Diary, "found a mushroom!"))
	} else {
		uassert.Equal(t, int64(50), p.Happiness)
		uassert.False(t, strings.Contains(p.Diary, "found a mushroom!"))
	}
	// The treat is Feed-only: Play never adds the bonus or the line.
	setPet(id, func(p *Pet) {
		p.Happiness = 50
		p.LastUpdate = time.Now()
		p.LastPlayed = time.Now().Add(-61 * time.Second)
	})
	Play(cross(cur), id)
	uassert.Equal(t, int64(70), GetPet(id).Happiness) // 50 + 20, no +5
}

func TestDiary(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner15")
	id := adoptPet(cur, t, owner, "Pip")

	// The diary opens with the hatch.
	p0 := GetPet(id)
	entries := diaryList(&p0)
	uassert.Equal(t, 1, len(entries))
	uassert.Equal(t, "Day 1: Pip hatched", entries[0])

	// Five neglect → revive cycles. Each cycle adds two diary
	// entries (abandoned + revived), plus a mushroom line when the
	// treat rule fires on that Feed.
	height := runtime.ChainHeight()
	fires := treatFound(height, id)
	testing.SetRealm(testing.NewUserRealm(owner))
	for i := 0; i < 5; i++ {
		setPet(id, func(p *Pet) {
			p.Hunger = 0
			p.Happiness = 0
			p.Energy = 0
			p.LastUpdate = time.Now().Add(-25 * time.Hour)
			p.LastFed = time.Now().Add(-61 * time.Second)
		})
		Feed(cross(cur), id)
	}
	// 1 hatch + 5*(2 or 3) entries, capped at 8, newest first.
	p := GetPet(id)
	entries = diaryList(&p)
	uassert.Equal(t, 8, len(entries))
	if fires {
		uassert.True(t, strings.Contains(entries[0], "found a mushroom!"))
		uassert.True(t, strings.Contains(entries[1], "was revived"))
	} else {
		uassert.True(t, strings.Contains(entries[0], "was revived"))
		uassert.True(t, strings.Contains(entries[1], "was abandoned"))
	}
	// The hatch event has been pushed out by the cap.
	uassert.False(t, strings.Contains(p.Diary, "hatched"))
	// But abandonment and revival are both still recorded.
	uassert.True(t, strings.Contains(p.Diary, "was abandoned"))
	uassert.True(t, strings.Contains(p.Diary, "was revived"))
}

func TestStreakSurvivesAdoption(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner16")
	stranger := testutils.TestAddress("stranger16")
	id := adoptPet(cur, t, owner, "Pip")
	today := time.Now().Unix() / 86400

	// Give the pet a 5-day streak, then neglect it.
	setPet(id, func(p *Pet) {
		p.Streak = 5
		p.LastCareDay = today - 1
		p.Hunger = 0
		p.Happiness = 0
		p.Energy = 0
		p.LastUpdate = time.Now().Add(-25 * time.Hour)
	})
	testing.SetRealm(testing.NewUserRealm(stranger))
	AdoptAbandoned(cross(cur), id)
	p := GetPet(id)
	// Streak resets to 1 for the new owner...
	uassert.Equal(t, int64(1), p.Streak)
	uassert.Equal(t, today, p.LastCareDay)
	// ...but the diary keeps its history, plus the adoption.
	uassert.True(t, strings.Contains(p.Diary, "Day 1: Pip hatched"))
	uassert.True(t, strings.Contains(p.Diary, "was abandoned"))
	uassert.True(t, strings.Contains(p.Diary, "was adopted by"))
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("owner12")
	stranger := testutils.TestAddress("stranger12")

	home := Render("")
	uassert.True(t, strings.Contains(home, "# Pip"))
	uassert.True(t, strings.Contains(home, "No pets yet"))
	uassert.True(t, strings.Contains(home, "AdoptPet(name)"))

	id := adoptPet(cur, t, owner, "Pip")
	home = Render("")
	uassert.True(t, strings.Contains(home, "Pip - Baby"))
	uassert.True(t, strings.Contains(home, "Happy"))
	uassert.True(t, strings.Contains(home, "( o o )")) // Baby text art
	uassert.True(t, strings.Contains(home, "#"))       // block stat bars
	uassert.True(t, strings.Contains(home, "Hunger"))
	uassert.True(t, strings.Contains(home, "Leaderboard"))

	detail := Render("pet/1")
	uassert.True(t, strings.Contains(detail, "# Pip - Baby"))
	for i := 0; i < len(detail); i++ {
		uassert.True(t, detail[i] <= 127)
	}
	uassert.True(t, strings.Contains(detail, "( o o )"))
	uassert.True(t, strings.Contains(detail, "Feed Pip"))
	uassert.True(t, strings.Contains(detail, "100"))

	// An abandoned pet's page shows the adopt call to action.
	setPet(id, func(p *Pet) {
		p.Hunger = 0
		p.Happiness = 0
		p.Energy = 0
		p.LastUpdate = time.Now().Add(-25 * time.Hour)
	})
	detail = Render("pet/1")
	uassert.True(t, strings.Contains(detail, "Abandoned - adopt me!"))
	uassert.True(t, strings.Contains(detail, "Adopt Pip"))

	// Leaderboard route lists the happiest / most-cared pet.
	_ = stranger
	board := Render("leaderboard")
	uassert.True(t, strings.Contains(board, "Happiest"))
	uassert.True(t, strings.Contains(board, "Most cared for"))

	// Fun extras on the pet page and leaderboard: the diary opens
	// with the hatch line, and a streak shows up once care happens.
	detail = Render("pet/1")
	uassert.True(t, strings.Contains(detail, "Pip's diary"))
	uassert.True(t, strings.Contains(detail, "Day 1: Pip hatched"))
	uassert.True(t, strings.Contains(detail, "no streak yet"))
	testing.SetRealm(testing.NewUserRealm(owner))
	Feed(cross(cur), id)
	detail = Render("pet/1")
	uassert.True(t, strings.Contains(detail, "Care streak:"))
	uassert.True(t, strings.Contains(detail, "1 days"))
	board = Render("leaderboard")
	uassert.True(t, strings.Contains(board, "Longest streak"))

	uassert.Equal(t, "# Pip\n\nUnknown pet.", Render("pet/999"))
	uassert.Equal(t, "# Pip\n\nUnknown pet.", Render("pet/abc"))
}

func TestBuyGoldenMushroom(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("gm_owner")
	stranger := testutils.TestAddress("gm_stranger")
	id := adoptPet(cur, t, owner, "Pip")

	setPet(id, func(p *Pet) { p.Happiness = 50 })

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100)))
	got := BuyGoldenMushroom(cross(cur), id)
	uassert.Equal(t, int64(60), got)
	uassert.True(t, strings.Contains(GetPet(id).Diary, "Pip found a golden mushroom!"))

	// Cooldown blocks instant repeat.
	uassert.AbortsContains(t, cur, "golden mushroom is still cooling down", func() {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100)))
		BuyGoldenMushroom(cross(cur), id)
	})

	// Wrong amount aborts.
	uassert.AbortsContains(t, cur, "send exactly 100ugnot", func() {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 50)))
		BuyGoldenMushroom(cross(cur), id)
	})

	// Stranger aborts.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "only the pet's owner can care", func() {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100)))
		BuyGoldenMushroom(cross(cur), id)
	})

	// Unknown pet aborts.
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "unknown pet", func() {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100)))
		BuyGoldenMushroom(cross(cur), 999)
	})
}

func TestRepaintPixel(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("rp_owner")
	stranger := testutils.TestAddress("rp_stranger")

	// Deterministic default: same ID -> same hat; different IDs -> different hats.
	h1a := defaultHat(1)
	h1b := defaultHat(1)
	h2 := defaultHat(2)
	uassert.Equal(t, h1a, h1b)
	uassert.NotEqual(t, h1a, h2)

	id := adoptPet(cur, t, owner, "Pip")
	before := GetPet(id).Hat

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 10)))
	RepaintPixel(cross(cur), id, 2, 3, 5)
	after := GetPet(id).Hat
	uassert.Equal(t, uint8(5), after[3*HatSize+2])
	for i := 0; i < 64; i++ {
		if i != 3*HatSize+2 {
			uassert.Equal(t, before[i], after[i])
		}
	}

	// Wrong coordinates or color abort.
	uassert.AbortsContains(t, cur, "pixel coordinates must be 0-7", func() {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 10)))
		RepaintPixel(cross(cur), id, 8, 0, 1)
	})
	uassert.AbortsContains(t, cur, "color must be 0-7", func() {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 10)))
		RepaintPixel(cross(cur), id, 0, 0, 8)
	})

	// Wrong payment amount aborts.
	uassert.AbortsContains(t, cur, "send exactly 10ugnot", func() {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5)))
		RepaintPixel(cross(cur), id, 0, 0, 1)
	})

	// Stranger aborts.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "only the pet's owner can repaint", func() {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 10)))
		RepaintPixel(cross(cur), id, 0, 0, 1)
	})
}

func TestDailyAdventure(cur realm, t *testing.T) {
	defer resetTestState()
	owner := testutils.TestAddress("adv_owner")

	// Deterministic: same petID + day -> same line.
	uassert.Equal(t, dailyAdventure(1, 100), dailyAdventure(1, 100))

	// Different days -> different lines across 5+ days.
	seen := make(map[string]bool)
	for d := int64(1); d <= 8; d++ {
		seen[dailyAdventure(1, d)] = true
	}
	uassert.True(t, len(seen) >= 4)

	id := adoptPet(cur, t, owner, "Pip")
	testing.SetRealm(testing.NewUserRealm(owner))

	// First care on a new day adds one adventure entry; second care same day does not.
	Feed(cross(cur), id)
	d1 := GetPet(id).Diary
	Play(cross(cur), id)
	d2 := GetPet(id).Diary
	uassert.Equal(t, len(strings.Split(d1, "\n")), len(strings.Split(d2, "\n")))
	uassert.True(t, len(strings.Split(d2, "\n")) <= MaxDiaryEntries)
}

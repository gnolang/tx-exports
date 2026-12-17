package hearthstead

import (
	"strings"
	"testing"
	"time"
)

func TestRetroactiveFestivalFix(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	gx, gy := findTile(func(x, y int) bool { return isGrass(x, y) && !nearLandmark(x, y, 1, LFertileGlade) })
	place(alice, gx, gy)

	// Alice starts farming BEFORE any festival exists.
	StartJob(cross(cur), "farming")
	v0, _ := GetVillager(alice)
	expectedNoFest := jobs[Farming].Base * seasonPct(Farming, v0.JobStart) / 100

	// Bob starts a festival AFTER Alice began working.
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	give(bob, Bundle{Gold: 50})
	addRep(villagers[bob], 60)
	skip(2 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(bob))
	StartFestival(cross(cur))

	// When Alice collects, she must NOT retroactively get +25% festival bonus.
	skip(3 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	foodBefore := villagers[alice].Res[Food]
	Collect(cross(cur))
	eq(t, "no retroactive festival bonus", villagers[alice].Res[Food]-foodBefore, expectedNoFest)
}

func TestMidnightFeedRoom(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	give(alice, Bundle{Food: 100})
	Feed(cross(cur), feedRoom())
	eq(t, "full today", feedRoomAt(time.Now()), 0)

	// After UTC midnight (before rollDay runs), feedRoomAt must reflect the new day's room.
	tomorrow := time.Now().Add(24 * time.Hour)
	if feedRoomAt(tomorrow) != foodNeed() {
		t.Fatalf("expected tomorrow feed room %d, got %d", foodNeed(), feedRoomAt(tomorrow))
	}
}

func TestTownChatWhisperAndMotto(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")

	// Reject XSS / Markdown / JSON injection characters.
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, bad := range []string{"", "   ", "<b>hi</b>", `say "hello"`, "a|b", "[link](x)", "code`x`", "a\\b"} {
		mustAbort(t, "plain ASCII", func() { Say(cross(cur), bad) })
	}

	// Valid chat works, sets speech bubble, enforces 10s cooldown.
	Say(cross(cur), "Hello Hearthstead! Let us build a Well.")
	if !recentSpeaker(villagers[alice], time.Now()) {
		t.Fatal("alice should show as recent speaker for speech bubble")
	}
	mustAbort(t, "slow down", func() { Say(cross(cur), "spam") })
	skip(15 * time.Second)
	testing.SetRealm(testing.NewUserRealm(alice))
	Say(cross(cur), "Ready to farm!")
	if len(GetChat(10)) != 2 {
		t.Fatal("expected 2 chat messages")
	}

	// Direct mail (Whisper) works and rejects self-whisper.
	mustAbort(t, "to yourself", func() { Whisper(cross(cur), "Alice", "note") })
	Whisper(cross(cur), "Bob", "Thanks for watering my wheat!")
	if len(mailboxes[bob]) != 1 || mailboxes[bob][0].Text != "Thanks for watering my wheat!" {
		t.Fatal("whisper not delivered to bob")
	}

	// Motto requires Mason rank (200 rep).
	mustAbort(t, "rank Mason", func() { SetMotto(cross(cur), "United we build") })
	addRep(villagers[alice], 200)
	SetMotto(cross(cur), "United we build!")
	if GetTownMotto() != "United we build!" {
		t.Fatal("motto not saved")
	}
	noNegatives(t)
}

func TestFarmChatPagesAndAnimatedSVG(cur realm, t *testing.T) {
	reset()
	hx, hy := homeTile()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	place(alice, hx, hy)
	give(alice, Bundle{Food: 100, Gold: 50})
	settle(alice)
	ax, ay := farmTile(alice, 0)
	bx, by := farmTile(alice, 1)
	BuyPlot(cross(cur), ax, ay)
	BuyPlot(cross(cur), bx, by)
	Plant(cross(cur), "turnip", ax, ay)
	Plant(cross(cur), "wheat", bx, by)
	place(alice, hx, hy)
	Say(cross(cur), "Planting turnips in the valley!")
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	Whisper(cross(cur), "Alice", "On my way to water!")

	// Verify map SVG with crops, speech bubble, and flowing water is valid XML.
	svg := mapSVG(time.Now(), hx, hy)
	wellFormed(t, "map with speech bubble", svg)
	if !strings.Contains(svg, `patternTransform`) {
		t.Fatal("flowing water animation missing")
	}
	wellFormed(t, "blinking portrait", avatarSVG(villagers[alice].Look))

	// Verify :farm, :chat, :v/alice, Home, and api/world render cleanly.
	farmPage := Render("farm")
	mustHave(t, farmPage, "# 🌾 Hearthstead Farms", "Turnip", "Sunberry", `<gno-form exec="Plant">`, `<gno-form exec="BuyPlot">`, "HarvestAll", "1 farms settled, 2 crops growing")
	chatPage := Render("chat")
	mustHave(t, chatPage, "# 💬 Hearthstead Town Square & Mail", "Planting turnips in the valley!", `<gno-form exec="Say">`, `<gno-form exec="Whisper">`, `<gno-form exec="SetMotto">`)
	vPage := Render("v/alice")
	mustHave(t, vPage, "Farm (2/8 plots, 2 growing)", "Direct Mail (1)", "On my way to water!")
	wJSON := Render("api/world")
	mustHave(t, wJSON, `"plots":2`, `"chat":[`, `"Planting turnips in the valley!"`)
}

// Per-transaction write gas benchmarks for Farming & Chat.
func TestTxGas_Plant(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	settle(alice)
	px, py := farmTile(alice, 0)
	BuyPlot(cross(cur), px, py)
	Plant(cross(cur), "turnip", px, py)
}

func TestTxGas_Say(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	Say(cross(cur), "Hello Hearthstead!")
}

func TestTxGas_Whisper(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	Whisper(cross(cur), "Bob", "See you at the Market!")
}

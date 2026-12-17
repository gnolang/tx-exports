package hearthstead

import (
	"chain"
	"chain/banker"
	"testing"
	"time"
)

func TestAdminPowersAreLimitedAndLogged(cur realm, t *testing.T) {
	reset()
	admin = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	gold := villagers[bob].Res[Gold]

	// Only the admin, signing with their own wallet.
	mustAbort(t, "only the Hearthstead admin", func() { Announce(cross(cur), "hi") })
	testing.SetRealm(testing.NewUserRealm(alice))
	AuthorizeSession(cross(cur), sessKey, 24)
	testing.SetRealm(testing.NewUserRealm(sessKey))
	mustAbort(t, "only the Hearthstead admin", func() { SetPaused(cross(cur), true) })

	testing.SetRealm(testing.NewUserRealm(alice))
	Announce(cross(cur), "Harvest festival this weekend!")
	mustHave(t, Render(""), "Harvest festival this weekend!")
	mustHave(t, Render("api/live"), `"announce":"Harvest festival this weekend!"`, `"paused":false`)
	mustAbort(t, "plain ASCII", func() { Announce(cross(cur), "<script>") })

	// Pause stops play, not reading.
	SetPaused(cross(cur), true)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "paused", func() { Forage(cross(cur)) })
	mustAbort(t, "paused", func() { Join(cross(cur), "Carol") })
	mustHave(t, Render(""), "paused by its admin")
	testing.SetRealm(testing.NewUserRealm(alice))
	SetPaused(cross(cur), false)
	testing.SetRealm(testing.NewUserRealm(bob))
	Forage(cross(cur))

	// Moderation: rename and mute.
	Say(cross(cur), "something rude")
	testing.SetRealm(testing.NewUserRealm(alice))
	RenameVillager(cross(cur), "Bob", "Bobby")
	if _, ok := lookupVillager("Bob"); ok {
		t.Fatal("old name should be free")
	}
	mustAbort(t, "taken", func() { RenameVillager(cross(cur), "Bobby", "Alice") })
	Mute(cross(cur), "Bobby", 2)
	for _, m := range townChat {
		if m.From == bob {
			t.Fatal("muted villager's messages should be gone")
		}
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "muted", func() { Say(cross(cur), "hello again") })
	testing.SetRealm(testing.NewUserRealm(alice))
	Mute(cross(cur), "Bobby", 0)
	skip(time.Minute)
	testing.SetRealm(testing.NewUserRealm(bob))
	Say(cross(cur), "sorry")

	// Admin never touched Bob's gold; everything is on the log.
	if villagers[bob].Res[Gold] < gold {
		t.Fatal("admin actions must not take gold")
	}
	mustHave(t, Render("admin"), "Renamed Bob to Bobby", "Muted Bobby for 2h", "Village paused", "Announcement:")

	// Hand over, then renounce for good.
	testing.SetRealm(testing.NewUserRealm(alice))
	TransferAdmin(cross(cur), bob)
	mustAbort(t, "only the Hearthstead admin", func() { Announce(cross(cur), "still me?") })
	testing.SetRealm(testing.NewUserRealm(bob))
	RenounceAdmin(cross(cur))
	mustAbort(t, "only the Hearthstead admin", func() { SetPaused(cross(cur), true) })
	mustHave(t, Render("admin"), "renounced")
	noNegatives(t)
}

func TestAdminWithdrawsVault(cur realm, t *testing.T) {
	reset()
	admin = alice
	vault := chain.PackageAddress("gno.land/r/test/hearthstead")
	testing.IssueCoins(vault, chain.Coins{{"ugnot", 3000000}})
	ugnotIn = 3000000
	read := banker.NewReadonlyBanker()
	before := read.GetCoins(carol).AmountOf("ugnot")

	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "only the Hearthstead admin", func() { WithdrawVault(cross(cur), bob, 1000000) })

	testing.SetRealm(testing.NewUserRealm(alice))
	mustAbort(t, "more than 0", func() { WithdrawVault(cross(cur), carol, 0) })
	mustAbort(t, "only holds", func() { WithdrawVault(cross(cur), carol, 3000001) })
	WithdrawVault(cross(cur), carol, 1500000)
	eq(t, "treasury got it", read.GetCoins(carol).AmountOf("ugnot")-before, 1500000)
	eq(t, "vault left", read.GetCoins(vault).AmountOf("ugnot"), 1500000)
	eq(t, "counted", VaultOut(), 1500000)
	mustHave(t, Render("admin"), "Sent 1.5 GNOT from the vault to "+carol.String(), "3 GNOT paid in", "1.5 GNOT sent out")
	for _, c := range []struct {
		in   int64
		want string
	}{{20000, "0.02"}, {1000000, "1"}, {1234567, "1.234567"}} {
		if got := gnotText(c.in); got != c.want {
			t.Fatalf("gnotText(%d) = %s, want %s", c.in, got, c.want)
		}
	}
}

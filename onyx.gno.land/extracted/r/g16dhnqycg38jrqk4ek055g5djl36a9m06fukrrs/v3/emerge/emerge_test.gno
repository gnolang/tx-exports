package emerge

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	pAlice = testutils.TestAddress("alice")
	pBob   = testutils.TestAddress("bob")
)

func TestProfilesAndUniqueCallsigns(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(pAlice))
	SetProfile(cross(cur), "StrafeQueen", "#3ec1ff", "sniper", "hcannon")

	uassert.True(t, IsVerifiedPlayer(pAlice))
	uassert.Equal(t, pAlice.String(), ResolveCallsign("strafequeen"))

	// Bob cannot steal Alice's callsign (case-insensitive)
	testing.SetRealm(testing.NewUserRealm(pBob))
	uassert.AbortsWithMessage(t, cur, ErrCallsignTaken.Error(), func() {
		SetProfile(cross(cur), "STRAFEQUEEN", "#ff5a5f", "rifle", "pistol")
	})

	// Alice renames, releasing her old callsign for Bob
	testing.SetRealm(testing.NewUserRealm(pAlice))
	SetProfile(cross(cur), "ApexAlice", "#3ec1ff", "sniper", "hcannon")
	uassert.Equal(t, "", ResolveCallsign("strafequeen"))

	testing.SetRealm(testing.NewUserRealm(pBob))
	SetProfile(cross(cur), "StrafeQueen", "#ff5a5f", "rifle", "pistol")
	uassert.Equal(t, pBob.String(), ResolveCallsign("strafequeen"))
}

func TestRecordMatchLeaderboardAndGRC721Skins(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(pAlice))

	// Locked GRC721 skin (#ffb703 = Solar Gold / Rampage) cannot be equipped before unlocking
	uassert.AbortsWithMessage(t, cur, ErrSkinLocked.Error(), func() {
		SetProfile(cross(cur), "ApexAlice", "#ffb703", "rifle", "pistol")
	})

	res := RecordMatch(cross(cur), "saltworks", "plant", 16, 4, 6, 2150, true, "ROOM42")
	uassert.True(t, strings.Contains(res, `"first_blood"`))
	uassert.True(t, strings.Contains(res, `"rampage"`))
	uassert.True(t, strings.Contains(res, `"victor"`))
	uassert.True(t, strings.Contains(res, `"sharpshooter"`))
	uassert.True(t, strings.Contains(res, `"tactician"`))
	uassert.True(t, GetPlayerRating(pAlice) > 1000)

	// Verify GRC721 balance and unlocked skin selection
	bal, err := Teller().BalanceOf(pAlice)
	uassert.NoError(t, err)
	uassert.Equal(t, int64(5), bal)

	// Now Alice owns the Rampage GRC721 trophy and can equip Solar Gold (#ffb703)!
	SetProfile(cross(cur), "ApexAlice", "#ffb703", "sniper", "hcannon")
	profJSON := GetProfileJSON(pAlice.String())
	uassert.True(t, strings.Contains(profJSON, `"#ffb703"`))

	// Leaderboard & Render checks
	lb := GetLeaderboardJSON("mode:plant")
	uassert.True(t, strings.Contains(lb, "ApexAlice"))
	uassert.True(t, len(Render("")) > 100)
	uassert.True(t, strings.Contains(Render("player/"+pAlice.String()), "ApexAlice"))
	uassert.True(t, strings.Contains(Render("trophies"), "Solar Gold"))
}

func TestWagerRoomCreationAndJoining(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	testing.SetRealm(testing.NewUserRealm(pAlice))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	wid := CreateWagerRoom(cross(cur), "duel99", "drill", "ffa", 2)
	uassert.True(t, wid >= 1)

	// Bob joins with matching 1 GNOT stake
	testing.SetRealm(testing.NewUserRealm(pBob))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	JoinWagerRoom(cross(cur), wid)

	wJSON := GetWagerRoomsJSON("DUEL99")
	uassert.True(t, strings.Contains(wJSON, `"pool":2000000`))
	uassert.True(t, strings.Contains(Render("wagers"), "DUEL99"))
	uassert.True(t, len(GetOverviewJSON("")) > 100)

	// Fund realm escrow balance in test VM (SetOriginSend mocks header coins without moving bank state)
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 2_000_000)})
	testing.SetRealm(testing.NewUserRealm(pBob))
	ReportWagerWinner(cross(cur), wid, pAlice.String())
	wSettled := GetWagerRoomsJSON("DUEL99")
	uassert.True(t, strings.Contains(wSettled, `"status":"SETTLED"`))
	uassert.True(t, strings.Contains(wSettled, pAlice.String()))

	// Solo host cancel & refund before opponent joins
	testing.SetRealm(testing.NewUserRealm(pAlice))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 500_000)})
	wid2 := CreateWagerRoom(cross(cur), "solo77", "maple", "ffa", 4)
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 500_000)})
	CancelWagerRoom(cross(cur), wid2)
	wRefunded := GetWagerRoomsJSON("SOLO77")
	uassert.True(t, strings.Contains(wRefunded, `"status":"REFUNDED"`))
}

func TestClansDailyBountiesAndNewMaps(cur realm, t *testing.T) {
	pCara := testutils.TestAddress("cara")
	testing.SetRealm(testing.NewUserRealm(pCara))
	SetProfile(cross(cur), "GardenHop", "#7bdb6a", "smg", "pistol")

	// Create clan [TOYS] and verify cross-realm clan & reputation helpers
	CreateClan(cross(cur), "toys", "Toybox Raiders")
	uassert.Equal(t, "TOYS", GetClanOf(pCara))
	uassert.Equal(t, 1, ClanCount())

	// Duplicate clan tag is rejected
	testing.SetRealm(testing.NewUserRealm(pBob))
	uassert.AbortsWithMessage(t, cur, ErrClanTaken.Error(), func() {
		CreateClan(cross(cur), "TOYS", "Copycats")
	})

	// Bob joins [TOYS]
	JoinClan(cross(cur), "toys")
	uassert.Equal(t, "TOYS", GetClanOf(pBob))
	clansJSON := GetClansJSON()
	uassert.True(t, strings.Contains(clansJSON, `"tag":"TOYS"`))
	uassert.True(t, strings.Contains(clansJSON, `"members":2`))

	// Record a match on new map "garden" + new mode "zones" (Takeover) with stats that satisfy any rotating daily bounty
	testing.SetRealm(testing.NewUserRealm(pCara))
	res := RecordMatch(cross(cur), "garden", "zones", 12, 2, 5, 1800, true, "GARDEN1")
	uassert.True(t, strings.Contains(res, `"tactician"`))
	uassert.True(t, HasTrophy(pCara, "tactician"))
	uassert.True(t, len(GetPlayerTier(pCara)) >= 4)

	// Record a second match on "desk" + "ffa" to ensure both new maps and all bounty branches work
	res2 := RecordMatch(cross(cur), "desk", "ffa", 10, 1, 4, 1500, true, "DESK1")
	uassert.True(t, strings.Contains(res2, `"match_id":`))

	// Record a Battle Royale match on "sandpit" + "br"
	res3 := RecordMatch(cross(cur), "sandpit", "br", 8, 0, 8, 1200, true, "ROYALE1")
	uassert.True(t, strings.Contains(res3, `"match_id":`))
	uassert.True(t, strings.Contains(Render("map/sandpit"), "GardenHop"))
	uassert.True(t, strings.Contains(Render("mode/br"), "GardenHop"))
	uassert.True(t, GetBountyStreak(pCara) >= 1)

	bountyJSON := GetDailyBountyJSON(pCara.String())
	uassert.True(t, strings.Contains(bountyJSON, `"completed":true`))

	// Verify new gnoweb routes
	uassert.True(t, strings.Contains(Render("clans"), "Toybox Raiders"))
	uassert.True(t, strings.Contains(Render("bounty"), "Daily Arena Bounty"))
	uassert.True(t, strings.Contains(Render("map/garden"), "GardenHop"))
	uassert.True(t, strings.Contains(Render("mode/zones"), "GardenHop"))

	// Bob leaves clan
	testing.SetRealm(testing.NewUserRealm(pBob))
	LeaveClan(cross(cur))
	uassert.Equal(t, "", GetClanOf(pBob))
}

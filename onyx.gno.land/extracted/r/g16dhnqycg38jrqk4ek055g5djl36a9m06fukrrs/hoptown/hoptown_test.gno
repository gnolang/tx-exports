package hoptown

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

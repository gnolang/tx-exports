package game

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-kingofthemine042/packed/v1"
	"gno.land/r/nym-kingofthemine042/players"
)

// In gno test, r/players has no admin (its init has no deployer), so no
// test can name a server key there: setup names serverAddr through
// serverKey, and adminAddr through adminKey. testing.SetRealm applies to
// the frame that calls it, so each test that records a match calls it to
// act as the server. The chain's time is testNow, through clock.

var (
	serverAddr = testutils.TestAddress("server")
	adminAddr  = testutils.TestAddress("admin")
	testNow    int64
)

// testStart is the time every test starts at: 15 Jan 2027 08:00 UTC.
const testStart int64 = 1_800_000_000

func setup() {
	recent = nil
	recentNext = 0
	recorded = packed.Map{}
	resultCount = 0
	profiles = packed.Map{}
	boards = [numBoards]packed.Map{}
	seasonsPlayed = packed.Map{}
	seasonNumber, seasonStart, nextStart, seasonLength = 0, 0, 0, 0
	testNow = testStart
	clock = func() int64 { return testNow }
	serverKey = func() address { return serverAddr }
	adminKey = func() address { return adminAddr }
}

// reach sets the experience of the player holding addr, who must have
// played, and their place in the level ranking.
func reach(addr address, xp int64) {
	id, _ := players.PlayerIDOf(addr)
	playerProfile := profileOf(id)
	from := playerProfile.xp
	playerProfile.xp = xp
	moveLevel(&playerProfile, id, from, xp)
	saveProfile(id, playerProfile)
}

// seat is a seat of RecordMatch that gains no experience.
func seat(addr address, team, race int, score, produced int64) string {
	return seatXP(addr, team, race, score, produced, 0)
}

// seatXP is a seat of RecordMatch that gains xp, as the game server counted it.
func seatXP(addr address, team, race int, score, produced, xp int64) string {
	return seatOf(addr.String(), team, race, score, produced, xp)
}

// offSeat is the seat of a guest or a bot, kind "guest" or "bot".
func offSeat(kind string, team, race int, score, produced, xp int64) string {
	return seatOf(kind, team, race, score, produced, xp)
}

func seatOf(player string, team, race int, score, produced, xp int64) string {
	return fld(player) + fld(strconv.Itoa(team)) + fld(strconv.Itoa(race)) +
		fld(strconv.FormatInt(score, 10)) + fld(strconv.FormatInt(produced, 10)) + fld(strconv.FormatInt(xp, 10))
}

// fld writes a field of the seats: its length as '0' plus the length, then the value.
func fld(value string) string {
	return string([]byte{byte('0' + len(value))}) + value
}

func has(t *testing.T, text, fragment string) {
	if !strings.Contains(text, fragment) {
		t.Errorf("missing %q in %s", fragment, text)
	}
}

func TestRecordRankedDuel(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	alice := testutils.TestAddress("res_alice") // wallets: unmarked, so ranked
	bob := testutils.TestAddress("res_bob")

	// A first match, a draw: both players are new, at level 1, so it is not ranked.
	RecordMatch(cross(cur), 6, 0, 0, -1, -1, 1_000_000, 1_000_180, seat(alice, 0, 0, 1, 1)+seat(bob, 1, 1, 1, 1), "")
	has(t, ResultJSON(6), `"ranked":false`)
	reach(alice, 500) // level 5: ranked matches open
	reach(bob, 500)

	RecordMatch(cross(cur), 7, 0, 0, 0, -1, 1_000_060, 1_000_240, seatXP(alice, 0, 0, 670_000, 670_000, 160)+seatXP(bob, 1, 1, 355_000, 355_000, 40), "")

	js := ResultJSON(7)
	has(t, js, `{"id":7,"format":0,"length":0,"startAt":1000060,"endedAt":1000240,`)
	has(t, js, `"winner":0,"surrenderTeam":-1,"ranked":true`)
	// The experience is the game server's count, as it came with the seat.
	has(t, js, `"kind":"player","name":"","team":0,"race":0,"score":670000,"produced":670000,"eloDelta":16,"xp":160}`)
	has(t, js, `"eloDelta":-16,"xp":40}`)

	aliceID, _ := players.PlayerIDOf(alice)
	bobID, _ := players.PlayerIDOf(bob)
	uassert.Equal(t, int64(1016), players.Elo(aliceID, 0))
	uassert.Equal(t, int64(984), players.Elo(bobID, 0))
	uassert.Equal(t, int64(2), ResultCount())

	uassert.AbortsWithMessage(t, cur, "game: match already recorded", func() {
		RecordMatch(cross(cur), 7, 0, 0, 0, -1, 1_000_060, 1_000_240, seat(alice, 0, 0, 1, 1)+seat(bob, 1, 1, 0, 0), "")
	})
	uassert.Equal(t, int64(1016), players.Elo(aliceID, 0), "a second record changes nothing")

	home := Render("")
	has(t, home, "[Match #7](:match/7) 1v1 · 3 min — Player #"+strconv.FormatUint(aliceID, 10)+" won")
	page := Render("match/7")
	has(t, page, "1v1 · 3 min · ranked")
	has(t, page, "| 670.0 | 670.0 | +16 | +160 |")
	has(t, page, "Gem Slimes")
	bobPage := Render("player/" + strconv.FormatUint(bobID, 10))
	has(t, bobPage, "Preseason rating: 984 in 1v1 (#2), 1000 in 2v2\n\nAll-time rating: 984 in 1v1, 1000 in 2v2")
	has(t, bobPage, "**Level 5** — 40 / 250 XP to the next level\n\n▰▱▱▱▱▱▱▱▱▱\n\n")
	has(t, bobPage, "<gno-columns>\n\n![](data:image/svg+xml;base64,")
	has(t, page, "**Team 1 · winner**\n\n![](data:image/svg+xml;base64,")
	has(t, home, `<gno-button href="/r/nym-kingofthemine042/game/v2$help&func=SetName" label="Choose your name" />`)
	has(t, home, "[Silver Golem](/r/nym-kingofthemine042/game/v2$help&func=SetAvatar&avatar=11) (25)")
	has(t, home, "2 matches on record · 2 ranked players")
	has(t, PlayerResultsJSON(bobID), `[{"id":7,"format":0,"length":0,"won":false,"draw":false,"ranked":true,"eloDelta":-16,"xp":40},{"id":6,`)
	has(t, ProfileJSON(aliceID), `"xp":660,"level":5,"levelXp":160,"nextLevelXp":250,"title":"","frame":""}`)
}

func TestOnlyTheServerRecords(cur realm, t *testing.T) {
	setup()
	alice := testutils.TestAddress("only_alice")
	bob := testutils.TestAddress("only_bob")
	duel := seat(alice, 0, 0, 1, 1) + seat(bob, 1, 0, 0, 0)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "game: only the game server records results", func() {
		RecordMatch(cross(cur), 1, 0, 0, 0, -1, 1, 10, duel, "")
	})
	// A realm the server's transaction passes through is not the server.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/relay"))
	uassert.AbortsWithMessage(t, cur, "game: only the game server records results", func() {
		RecordMatch(cross(cur), 1, 0, 0, 0, -1, 1, 10, duel, "")
	})
	uassert.Equal(t, int64(0), ResultCount())

	testing.SetRealm(testing.NewUserRealm(serverAddr))
	RecordMatch(cross(cur), 1, 0, 0, 0, -1, 1, 10, duel, "")
	has(t, ResultJSON(1), `"winner":0,"surrenderTeam":-1,"ranked":false,`)
	uassert.Equal(t, int64(1), ResultCount())
	uassert.AbortsWithMessage(t, cur, "game: match already recorded", func() {
		RecordMatch(cross(cur), 1, 0, 0, 0, -1, 1, 10, duel, "")
	})

	// While r/players names no server key, nobody records.
	serverKey = func() address { return players.Server() }
	uassert.Equal(t, address(""), players.Server())
	uassert.AbortsWithMessage(t, cur, "game: only the game server records results", func() {
		RecordMatch(cross(cur), 2, 0, 0, 0, -1, 1, 10, duel, "")
	})
	uassert.Equal(t, int64(1), ResultCount())
}

func TestDraw(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	alice := testutils.TestAddress("draw_alice")
	bob := testutils.TestAddress("draw_bob")
	RecordMatch(cross(cur), 2, 0, 1, -1, -1, 10, 50, seatXP(alice, 0, 2, 100_000, 90_000, 6)+seatXP(bob, 1, 3, 100_000, 90_000, 6), "")
	has(t, ResultJSON(2), `"length":1,`)
	has(t, ResultJSON(2), `"eloDelta":0,"xp":6}`)
	has(t, Render("match/2"), "**Draw**")
	has(t, Render("match/2"), "1v1 · 5 min\n") // level 1 players: not ranked
}

func TestSurrenderAndTeams(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	a1, a2 := testutils.TestAddress("team_a1"), testutils.TestAddress("team_a2")
	b1, b2 := testutils.TestAddress("team_b1"), testutils.TestAddress("team_b2")
	seats := seat(a1, 0, 0, 10, 10) + seat(a2, 0, 0, 10, 10) + seat(b1, 1, 0, 99, 99) + seat(b2, 1, 0, 99, 99)

	uassert.AbortsWithMessage(t, cur, "game: the team that surrendered loses", func() {
		RecordMatch(cross(cur), 3, 1, 0, 1, 1, 10, 50, seats, "")
	})
	RecordMatch(cross(cur), 3, 1, 0, 0, 1, 10, 50, seats, "") // team 2 led, but gave up
	has(t, Render("match/3"), "won: team 2 surrendered")
	has(t, ResultJSON(3), `"format":1,`)
}

func TestProof(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	alice := testutils.TestAddress("proof_alice")
	bob := testutils.TestAddress("proof_bob")
	duel := seat(alice, 0, 0, 2, 2) + seat(bob, 1, 0, 1, 1)
	proof := "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
	RecordMatch(cross(cur), 40, 0, 0, 0, -1, 10, 50, duel, proof)
	has(t, ResultJSON(40), `"proof":"`+proof+`"`)
	has(t, Render("match/40"), "Proof: `"+proof+"`")
	uassert.AbortsWithMessage(t, cur, "game: a proof is 64 hexadecimal digits", func() {
		RecordMatch(cross(cur), 41, 0, 0, 0, -1, 10, 50, duel, "not-a-proof")
	})
}

func TestInvalidResults(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	alice := testutils.TestAddress("bad_alice")
	bob := testutils.TestAddress("bad_bob")
	duel := seat(alice, 0, 0, 1, 1) + seat(bob, 1, 0, 0, 0)
	cases := []struct {
		message string
		call    func()
	}{
		{"game: a match id is from 1 to 999999999999", func() { RecordMatch(cross(cur), 0, 0, 0, 0, -1, 10, 50, duel, "") }},
		{"game: a match id is from 1 to 999999999999", func() { RecordMatch(cross(cur), maxMatchID+1, 0, 0, 0, -1, 10, 50, duel, "") }},
		{"game: a match id is from 1 to 999999999999", func() { RecordMatch(cross(cur), 1<<63, 0, 0, 0, -1, 10, 50, duel, "") }},
		{"game: unknown format", func() { RecordMatch(cross(cur), 4, 2, 0, 0, -1, 10, 50, duel, "") }},
		{"game: unknown length", func() { RecordMatch(cross(cur), 4, 0, 3, 0, -1, 10, 50, duel, "") }},
		{"game: a team is 0, 1 or -1", func() { RecordMatch(cross(cur), 4, 0, 0, 2, -1, 10, 50, duel, "") }},
		{"game: invalid start or end time", func() { RecordMatch(cross(cur), 4, 0, 0, 0, -1, 10, 0, duel, "") }},
		{"game: invalid start or end time", func() { RecordMatch(cross(cur), 4, 0, 0, 0, -1, 0, 50, duel, "") }},
		{"game: invalid start or end time", func() { RecordMatch(cross(cur), 4, 0, 0, 0, -1, 10, 191, duel, "") }}, // 181 s in 3 minutes
		{"game: wrong number of seats for this format", func() { RecordMatch(cross(cur), 4, 1, 0, 0, -1, 10, 50, duel, "") }},
		{"game: the teams must have the same size", func() {
			RecordMatch(cross(cur), 4, 0, 0, 0, -1, 10, 50, seat(alice, 0, 0, 1, 1)+seat(bob, 0, 0, 0, 0), "")
		}},
		{"game: a field of the seats is cut short", func() { RecordMatch(cross(cur), 4, 0, 0, 0, -1, 10, 50, "x;y", "") }},
		{"game: wrong number of seats for this format", func() {
			RecordMatch(cross(cur), 4, 0, 0, 0, -1, 10, 50, seat(alice, 0, 0, 1, 1), "")
		}},
		{"game: wrong number of seats for this format", func() {
			RecordMatch(cross(cur), 4, 0, 0, 0, -1, 10, 50, duel+fld("x"), "")
		}},
		{`game: invalid seat value "-5"`, func() {
			RecordMatch(cross(cur), 4, 0, 0, 0, -1, 10, 50, seatXP(alice, 0, 0, 1, 1, -5)+seat(bob, 1, 0, 0, 0), "")
		}},
		{`game: invalid seat value "1000000001"`, func() {
			RecordMatch(cross(cur), 4, 0, 0, 0, -1, 10, 50, seatXP(alice, 0, 0, 1, 1, maxSeatXP+1)+seat(bob, 1, 0, 0, 0), "")
		}},
		{"game: invalid address", func() {
			RecordMatch(cross(cur), 4, 0, 0, 0, -1, 10, 50, offSeat("nope", 0, 0, 1, 1, 0)+seat(bob, 1, 0, 0, 0), "")
		}},
		{"game: a result needs a player on chain", func() {
			RecordMatch(cross(cur), 4, 0, 0, 0, -1, 10, 50, offSeat("guest", 0, 0, 1, 1, 0)+offSeat("bot", 1, 0, 0, 0, 0), "")
		}},
		{`game: invalid seat value "9"`, func() {
			RecordMatch(cross(cur), 4, 0, 0, 0, -1, 10, 50, seat(alice, 0, 9, 1, 1)+seat(bob, 1, 0, 0, 0), "")
		}},
		{`game: invalid seat value "-1"`, func() {
			RecordMatch(cross(cur), 4, 0, 0, 0, -1, 10, 50, seat(alice, 0, 0, -1, 1)+seat(bob, 1, 0, 0, 0), "")
		}},
		{"game: a player holds two seats", func() {
			RecordMatch(cross(cur), 4, 0, 0, 0, -1, 10, 50, seat(alice, 0, 0, 1, 1)+seat(alice, 1, 0, 0, 0), "")
		}},
	}
	for _, testCase := range cases {
		uassert.AbortsWithMessage(t, cur, testCase.message, testCase.call)
	}
	uassert.Equal(t, int64(0), ResultCount())
}

// The game server counts the experience of each seat; the realm adds it up.
func TestExperience(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	alice := testutils.TestAddress("xp_alice")
	bob := testutils.TestAddress("xp_bob")
	RecordMatch(cross(cur), 10, 0, 0, 0, -1, 1_000_000, 1_000_180, seatXP(alice, 0, 0, 2, 2, 160)+seatXP(bob, 1, 0, 1, 1, 40), "")
	has(t, ResultJSON(10), `"xp":160}`)
	has(t, ResultJSON(10), `"xp":40}`)
	// Carried experience, from a guest who signed in, comes with a seat too.
	RecordMatch(cross(cur), 11, 0, 2, 0, -1, 1_001_000, 1_001_900, seatXP(alice, 0, 0, 2, 2, 761)+seatXP(bob, 1, 0, 1, 1, 0), "")

	aliceID, _ := players.PlayerIDOf(alice)
	has(t, ProfileJSON(aliceID), `"xp":921,"level":6,"levelXp":171,"nextLevelXp":300,`)
	has(t, Render("player/"+strconv.FormatUint(aliceID, 10)), "**Level 6** — 171 / 300 XP to the next level")
	has(t, ProfileJSON(999_999), `"xp":0,"level":1,"levelXp":0,"nextLevelXp":50,"title":"","frame":""}`)
}

// A guest or a bot stays off chain: its seat names its kind, and it gains
// nothing here; the match is never ranked.
func TestGuestsAndBotsStayOffChain(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	alice := testutils.TestAddress("off_alice")
	before := players.PlayerCount()
	RecordMatch(cross(cur), 60, 0, 0, 1, -1, 1_000_000, 1_000_180, seatXP(alice, 0, 0, 2, 2, 600)+offSeat("bot", 1, 2, 9, 9, 500), "")
	uassert.Equal(t, before+1, players.PlayerCount(), "only alice is on chain")
	js := ResultJSON(60)
	has(t, js, `"ranked":false`)
	has(t, js, `{"playerId":0,"kind":"bot","name":"","team":1,"race":2,"score":9,"produced":9,"eloDelta":0,"xp":0}`)
	has(t, Render("match/60"), "**a bot won**")
	has(t, Render("match/60"), "| a bot | 2 | Rock Golems |")

	// Alice is at level 5 now, but a guest is never ranked.
	RecordMatch(cross(cur), 61, 0, 0, 0, -1, 1_001_000, 1_001_180, seatXP(alice, 0, 0, 2, 2, 60)+offSeat("guest", 1, 1, 1, 1, 0), "")
	has(t, ResultJSON(61), `"ranked":false`)
	has(t, ResultJSON(61), `"kind":"guest"`)
	aliceID, _ := players.PlayerIDOf(alice)
	has(t, ProfileJSON(aliceID), `"xp":660,`)
	has(t, PlayerResultsJSON(aliceID), `[{"id":61,"format":0,"length":0,"won":true,`)
	uassert.Equal(t, int64(1000), players.Elo(aliceID, 0))
}

// A loser who detaches their key during the match does not escape: the
// game server names the player it noted when the lobby filled.
func TestSeatOfANotedPlayer(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	alice := testutils.TestAddress("noted_alice")
	bob := testutils.TestAddress("noted_bob")
	RecordMatch(cross(cur), 80, 0, 0, 0, -1, 1_000_000, 1_000_180, seatXP(alice, 0, 0, 2, 2, 600)+seatXP(bob, 1, 0, 1, 1, 600), "")
	bobID, _ := players.PlayerIDOf(bob)
	// Bob's key left his player; the server names the player.
	RecordMatch(cross(cur), 81, 0, 0, 0, -1, 1_001_000, 1_001_180, seatXP(alice, 0, 0, 2, 2, 60)+offSeat("#"+strconv.FormatUint(bobID, 10), 1, 0, 1, 1, 40), "")
	has(t, ResultJSON(81), `"ranked":true`)
	has(t, ResultJSON(81), `{"playerId":`+strconv.FormatUint(bobID, 10)+`,"kind":"player",`)
	uassert.Equal(t, int64(984), players.Elo(bobID, 0))
	has(t, ProfileJSON(bobID), `"xp":640,`)
	uassert.AbortsWithMessage(t, cur, "game: unknown player", func() {
		RecordMatch(cross(cur), 82, 0, 0, 0, -1, 1_002_000, 1_002_180, seat(alice, 0, 0, 2, 2)+offSeat("#999999", 1, 0, 1, 1, 0), "")
	})
	uassert.AbortsWithMessage(t, cur, `game: invalid seat value "x"`, func() {
		RecordMatch(cross(cur), 82, 0, 0, 0, -1, 1_002_000, 1_002_180, seat(alice, 0, 0, 2, 2)+offSeat("#x", 1, 0, 1, 1, 0), "")
	})
}

func TestCarryXP(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	ana := testutils.TestAddress("carry_ana") // a wallet: ranked
	CarryXP(cross(cur), ana, 620)
	anaID, _ := players.PlayerIDOf(ana)
	has(t, ProfileJSON(anaID), `"xp":620,"level":5,`)
	has(t, RankingJSON(2, 0, 10), `"total":1,"players":[{"rank":1,"value":620,"playerId":`+strconv.FormatUint(anaID, 10)+`,`)
	RecordMatch(cross(cur), 70, 0, 0, 0, -1, 1_000_000, 1_000_180, seatXP(ana, 0, 0, 2, 2, 60)+offSeat("bot", 1, 0, 1, 1, 0), "")
	has(t, ProfileJSON(anaID), `"xp":680,`)
	has(t, RankingJSON(2, 0, 10), `"total":1,`)
	uassert.AbortsWithMessage(t, cur, "game: invalid experience", func() { CarryXP(cross(cur), ana, 0) })
	uassert.AbortsWithMessage(t, cur, "game: invalid experience", func() { CarryXP(cross(cur), ana, maxSeatXP+1) })
	uassert.AbortsWithMessage(t, cur, "game: invalid address", func() { CarryXP(cross(cur), "nope", 10) })
	CarryXP(cross(cur), ana, 10)
	has(t, ProfileJSON(anaID), `"xp":690,`)
	testing.SetRealm(testing.NewUserRealm(ana))
	uassert.AbortsWithMessage(t, cur, "game: only the game server carries experience", func() { CarryXP(cross(cur), ana, 10) })
}

// A player who can no longer stand in the rankings, as when the admin
// detached their wallet, leaves them when the server carries experience to
// them, and leaves no key behind at their old experience.
func TestCarryXPToAnUnrankedPlayer(cur realm, t *testing.T) {
	setup()
	wallet := testutils.TestAddress("unranked_wallet")
	key := testutils.TestAddress("unranked_key")
	// A key the wallet authorized, then revoked, stays a game key: the
	// player the chain makes for it is not ranked.
	testing.SetRealm(testing.NewUserRealm(wallet))
	players.AuthorizeKey(cross(cur), key)
	walletPlayer, _ := players.PlayerIDOf(wallet)
	testing.SetRealm(testing.NewUserRealm(key))
	players.AcceptKey(cross(cur), walletPlayer)
	testing.SetRealm(testing.NewUserRealm(wallet))
	players.RevokeKey(cross(cur), key)

	testing.SetRealm(testing.NewUserRealm(serverAddr))
	CarryXP(cross(cur), key, 20)
	keyPlayer, _ := players.PlayerIDOf(key)
	uassert.False(t, players.IsRanked(keyPlayer))
	uassert.Equal(t, `{"board":2,"season":0,"total":0,"players":[]}`, RankingJSON(2, 0, 10))

	reach(key, 500) // in the level ranking, as they were before the admin detached their wallet
	has(t, RankingJSON(2, 0, 10), `"total":1,`)
	CarryXP(cross(cur), key, 10)
	uassert.Equal(t, `{"board":2,"season":0,"total":0,"players":[]}`, RankingJSON(2, 0, 10))
	has(t, CardJSON(keyPlayer), `{"season":0,"ranks":[0,0,0],"ranked":false,`)

	// Their next match finds nothing to remove, and leaves the ranking empty.
	RecordMatch(cross(cur), 90, 0, 0, 0, -1, 1_000_000, 1_000_180, seatXP(key, 0, 0, 2, 2, 30)+offSeat("bot", 1, 0, 1, 1, 0), "")
	uassert.Equal(t, `{"board":2,"season":0,"total":0,"players":[]}`, RankingJSON(2, 0, 10))
	has(t, ProfileJSON(keyPlayer), `"xp":540,`)
}

// The experience stops at the most a profile holds: a server key that
// carried too much could otherwise make every later result of the player
// fail.
func TestExperienceStopsAtTheMost(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	ana := testutils.TestAddress("most_ana")
	bob := testutils.TestAddress("most_bob")
	CarryXP(cross(cur), ana, 10)
	reach(ana, maxXP-5)
	CarryXP(cross(cur), ana, maxSeatXP)
	anaID, _ := players.PlayerIDOf(ana)
	has(t, ProfileJSON(anaID), `"xp":999999999999,`)
	has(t, RankingJSON(2, 0, 10), `"total":1,"players":[{"rank":1,"value":999999999999,"playerId":`+strconv.FormatUint(anaID, 10)+`,`)

	RecordMatch(cross(cur), 95, 0, 0, 0, -1, 1_000_000, 1_000_180, seatXP(ana, 0, 0, 2, 2, maxSeatXP)+seatXP(bob, 1, 0, 1, 1, 10), "")
	has(t, ProfileJSON(anaID), `"xp":999999999999,`)
	has(t, PlayerResultsJSON(anaID), `[{"id":95,"format":0,"length":0,"won":true,"draw":false,"ranked":false,"eloDelta":0,"xp":1000000000}`)
	has(t, RankingJSON(2, 0, 10), `"total":2,"players":[{"rank":1,"value":999999999999,"playerId":`+strconv.FormatUint(anaID, 10)+`,`)

	full := profile{xp: maxXP, matches: maxCount, wins: maxCount}
	full.gain(maxSeatXP, true)
	uassert.Equal(t, maxXP, full.xp)
	uassert.Equal(t, maxCount, full.matches)
	uassert.Equal(t, maxCount, full.wins)
	uassert.Equal(t, encodeProfile(full), encodeProfile(decodeProfile(encodeProfile(full))))
}

// The largest match id fits a profile's last matches; a larger one is
// refused before anything is written.
func TestMatchIDBounds(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	ana := testutils.TestAddress("bounds_ana")
	bob := testutils.TestAddress("bounds_bob")
	RecordMatch(cross(cur), maxMatchID, 0, 0, 0, -1, 1_000_000, 1_000_180, seat(ana, 0, 0, 2, 2)+seat(bob, 1, 0, 1, 1), "")
	anaID, _ := players.PlayerIDOf(ana)
	has(t, PlayerResultsJSON(anaID), `[{"id":999999999999,`)
	has(t, ResultJSON(maxMatchID), `{"id":999999999999,`)
	uassert.Equal(t, int64(1), ResultCount())
}

// The team columns of a match page name a guest or a bot by its kind, as
// the table below them does, not as player #0.
func TestMatchPageNamesGuestsAndBots(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	ana := testutils.TestAddress("columns_ana")
	RecordMatch(cross(cur), 50, 1, 0, 0, -1, 1_000_000, 1_000_180,
		seat(ana, 0, 0, 2_000, 2_000)+offSeat("guest", 0, 1, 1_500, 1_500, 0)+offSeat("bot", 1, 2, 1_000, 1_000, 0)+offSeat("bot", 1, 3, 500, 500, 0), "")
	page := Render("match/50")
	has(t, page, "a guest — 1.5 gems")
	has(t, page, "a bot — 1.0 gems")
	uassert.False(t, strings.Contains(page, "Player #0"), "no guest or bot shows as player #0")
}

func TestLevels(t *testing.T) {
	cases := []struct{ xp, level, into, next int64 }{
		{0, 1, 0, 50}, {49, 1, 49, 50}, {50, 2, 0, 100}, {150, 3, 0, 150}, {500, 5, 0, 250},
		{2249, 9, 449, 450}, {2250, 10, 0, 500}, {2749, 10, 499, 500}, {2750, 11, 0, 500},
		{2250 + 500*90, 100, 0, 500}, {2250 + 500*990 + 7, 1000, 7, 500},
	}
	for _, testCase := range cases {
		level, into, next := progress(testCase.xp)
		uassert.Equal(t, testCase.level, level, "level for "+strconv.FormatInt(testCase.xp, 10))
		uassert.Equal(t, testCase.into, into, "into for "+strconv.FormatInt(testCase.xp, 10))
		uassert.Equal(t, testCase.next, next, "next for "+strconv.FormatInt(testCase.xp, 10))
	}
	uassert.Equal(t, "", titleOf(9))
	uassert.Equal(t, "Tunneler", titleOf(10))
	uassert.Equal(t, "Gem Hunter", titleOf(25))
	uassert.Equal(t, "Gem Baron", titleOf(50))
	uassert.Equal(t, "Mountain King", titleOf(1000))
	uassert.Equal(t, "", frameOf(9))
	uassert.Equal(t, "bronze", frameOf(10))
	uassert.Equal(t, "silver", frameOf(25))
	uassert.Equal(t, "gold", frameOf(50))
	uassert.Equal(t, "crystal", frameOf(100))
}

func TestRanking(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	alice, bob, carol := testutils.TestAddress("rank_alice"), testutils.TestAddress("rank_bob"), testutils.TestAddress("rank_carol")
	duel := func(id uint64, winner, loser address, at, winXP, loseXP int64) {
		RecordMatch(cross(cur), id, 0, 0, 0, -1, at, at+180, seatXP(winner, 0, 1, 2, 2, winXP)+seatXP(loser, 1, 2, 1, 1, loseXP), "")
	}
	idOf := func(wallet address) uint64 {
		id, _ := players.PlayerIDOf(wallet)
		return id
	}
	str := func(wallet address) string { return strconv.FormatUint(idOf(wallet), 10) }

	// At level 1 the match is not ranked: the level ranking takes both players, the ratings nobody.
	duel(20, alice, bob, 1_000_000, 160, 40)
	uassert.Equal(t, `{"board":0,"season":0,"total":0,"players":[]}`, RankingJSON(0, 0, 10))
	has(t, RankingJSON(2, 0, 10), `"total":2,"players":[{"rank":1,"value":160,"playerId":`+str(alice)+`,`)
	has(t, RankingJSON(2, 0, 10), `"xp":160,"level":3,"levelXp":10,"nextLevelXp":150,"title":"","frame":"","avatar":-1,"race":1,"matches":1,"wins":1},{"rank":2,"value":40,"playerId":`+str(bob)+`,`)
	has(t, RankingJSON(2, 0, 10), `"ratings":[1000,1000],"allTimeRatings":[1000,1000],"xp":40,"level":1,"levelXp":40,"nextLevelXp":50,"title":"","frame":"","avatar":-1,"race":2,"matches":1,"wins":0}]}`)

	duel(21, carol, bob, 1_001_000, 160, 40)
	reach(alice, 500)
	reach(bob, 500)
	reach(carol, 500)
	// Level 5 for everyone: ranked matches.
	duel(22, alice, bob, 1_002_000, 60, 40)   // alice 560 XP, bob 540
	duel(23, carol, alice, 1_003_000, 60, 40) // carol 560 XP, alice 600
	uassert.Equal(t, int64(984), players.Elo(idOf(bob), 0))

	// 1v1 rating: carol won her only ranked match, alice won one and lost one, bob lost.
	has(t, CardJSON(idOf(carol)), `{"season":0,"ranks":[1,0,2],"ranked":true,"since":`)
	has(t, CardJSON(idOf(carol)), `,"playerId":`+str(carol)+`,`)
	has(t, CardJSON(idOf(alice)), `{"season":0,"ranks":[2,0,1],`)
	has(t, CardJSON(idOf(bob)), `{"season":0,"ranks":[3,0,3],`)
	has(t, RankingJSON(0, 1, 1), `{"board":0,"season":0,"total":3,"players":[{"rank":2,"value":999,"playerId":`+str(alice)+`,`)
	uassert.Equal(t, `{"board":1,"season":0,"total":0,"players":[]}`, RankingJSON(1, 0, 10))
	uassert.Equal(t, `{"season":0,"ranks":[0,0,0],"ranked":false,"since":0,"playerId":999999,"name":"","ratings":[1000,1000],"allTimeRatings":[1000,1000],"xp":0,"level":1,"levelXp":0,"nextLevelXp":50,"title":"","frame":"","avatar":-1,"race":-1,"matches":0,"wins":0}`, CardJSON(999_999))
	uassert.PanicsWithMessage(t, cur, "game: unknown ranking", func() { RankingJSON(3, 0, 1) })

	page := Render("ranking")
	has(t, page, "## 1v1 rating\n\n<gno-columns>\n\n![](data:image/svg+xml;base64,")
	has(t, page, "**1.** [Player #"+str(carol)+"](:player/"+str(carol)+")\n\n1017 rating\n\n<gno-columns-sep>")
	has(t, page, "| # | Player | Rating | Level |\n|---|---|---|---|\n| 1 | [Player #"+str(carol)+"](:player/"+str(carol)+") | ")
	has(t, page, "## 2v2 rating\n\nNobody yet.")
	has(t, page, "| 1 | [Player #"+str(alice)+"](:player/"+str(alice)+") | 5 | 600 |")
	has(t, Render(""), `<gno-button href="/r/nym-kingofthemine042/game/v2:ranking" label="See the ranking" />`)
}

func TestAvatars(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	ana := testutils.TestAddress("avatar_ana")
	ben := testutils.TestAddress("avatar_ben")
	RecordMatch(cross(cur), 30, 0, 0, 0, -1, 1_000_000, 1_000_180, seatXP(ana, 0, 3, 2, 2, 160)+seat(ben, 1, 0, 1, 1), "")
	anaID, _ := players.PlayerIDOf(ana)
	has(t, CardJSON(anaID), `"level":3,`)
	has(t, CardJSON(anaID), `"avatar":-1,"race":3,"matches":1,"wins":1}`)

	testing.SetRealm(testing.NewUserRealm(ana))
	SetAvatar(cross(cur), 5) // the Engineer needs level 2; ana is at level 3
	has(t, CardJSON(anaID), `"avatar":5,`)
	uassert.AbortsWithMessage(t, cur, "game: reach level 5 for this avatar", func() { SetAvatar(cross(cur), 3) })
	uassert.AbortsWithMessage(t, cur, "game: unknown avatar", func() { SetAvatar(cross(cur), numAvatars) })
	has(t, Render("player/"+strconv.FormatUint(anaID, 10)), "Avatar: Engineer\n\nMatches: 1, wins: 1\n\n")

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("avatar_nobody")))
	uassert.AbortsWithMessage(t, cur, "game: sign in to choose an avatar", func() { SetAvatar(cross(cur), 0) })

	// The game server saves the card of a player who chose in the app, with the same checks.
	uassert.AbortsWithMessage(t, cur, "game: only the game server saves a card", func() { SetAvatarFor(cross(cur), ana, 0) })
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	SetAvatarFor(cross(cur), ana, 4)
	has(t, CardJSON(anaID), `"avatar":4,`)
	uassert.AbortsWithMessage(t, cur, "game: reach level 5 for this avatar", func() { SetAvatarFor(cross(cur), ana, 3) })
	uassert.AbortsWithMessage(t, cur, "game: sign in to choose an avatar", func() {
		SetAvatarFor(cross(cur), testutils.TestAddress("avatar_nobody"), 0)
	})
}

func TestRenderPaths(cur realm, t *testing.T) {
	setup()
	has(t, Render(""), "No match yet.")
	uassert.Equal(t, "# Match not found\n", Render("match/42"))
	uassert.Equal(t, "# Match not found\n", Render("match/[x](y)"))
	uassert.Equal(t, "# Player not found\n", Render("player/999999"))
	uassert.Equal(t, "[]", PlayerResultsJSON(999_999))
	uassert.PanicsWithMessage(t, cur, "game: unknown match", func() { ResultJSON(42) })
}

// The realm keeps the last results, one bit per match recorded, and the last
// matches of each player: a match adds nothing once those are full.
func TestKeptResults(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	alice := testutils.TestAddress("kept_alice")
	bob := testutils.TestAddress("kept_bob")
	for id := uint64(1); id <= recentKept+5; id++ {
		start := int64(2_000_000 + id*1000)
		RecordMatch(cross(cur), id, 0, 0, int(id%2), -1, start, start+180, seat(alice, 0, 0, 10, 10)+seat(bob, 1, 1, 9, 9), strings.Repeat("a", 64))
	}
	uassert.Equal(t, int64(recentKept+5), ResultCount())
	uassert.Equal(t, recentKept, len(recent))
	has(t, ResultJSON(recentKept+5), `"id":25,`)
	has(t, ResultJSON(6), `"id":6,`)
	uassert.PanicsWithMessage(t, cur, "game: only the last 20 results are kept; see the MatchRecorded event of this match", func() {
		ResultJSON(5)
	})
	uassert.PanicsWithMessage(t, cur, "game: unknown match", func() {
		ResultJSON(999)
	})
	// A match that left the last results is still known: never recorded twice.
	uassert.AbortsWithMessage(t, cur, "game: match already recorded", func() {
		RecordMatch(cross(cur), 5, 0, 0, 0, -1, 2_005_000, 2_005_180, seat(alice, 0, 0, 1, 1)+seat(bob, 1, 1, 0, 0), "")
	})
	has(t, Render("match/5"), "is in the MatchRecorded event")
	has(t, Render("match/25"), "# Match #25")
	home := Render("")
	uassert.True(t, strings.Index(home, "Match #25") < strings.Index(home, "Match #24"), "the newest first")
	uassert.False(t, strings.Contains(home, "[Match #5]"), "only the kept results on the home page")

	aliceID, _ := players.PlayerIDOf(alice)
	last := profileOf(aliceID).lastMatches()
	uassert.Equal(t, lastKept, len(last))
	uassert.Equal(t, uint64(25), last[0].id)
	uassert.Equal(t, -1, last[0].outcome) // match 25: team 25 % 2 = 1 won, alice is in team 0
	has(t, Render("player/"+strconv.FormatUint(aliceID, 10)), "[Match #25](:match/25) 1v1 · 3 min — ")
	uassert.Equal(t, 0, profileOf(aliceID).race-1)
}

func TestEncodeResult(t *testing.T) {
	matchResult := &result{id: 9, format: 1, length: 2, startAt: 10, endedAt: 900, recordedAt: 950, winner: -1, surrenderTeam: -1, ranked: true, proof: strings.Repeat("b", 64),
		players: []resultPlayer{{playerID: 3, team: 0, race: 2, score: 1_500, produced: 2_000, eloDelta: -4, xp: 210}, {kind: botSeat, team: 1, race: 3, score: 1_500, produced: 1_900}}}
	enc := encodeResult(matchResult)
	uassert.Equal(t, "9|1|2|10|900|950|-1|-1|1|"+strings.Repeat("b", 64)+"|3,0,2,1500,2000,-4,210;bot,1,3,1500,1900,0,0", enc)
	uassert.Equal(t, enc, encodeResult(decodeResult(enc)))
}

// A profile and its last matches are read at the offsets their widths give.
func TestProfileWidths(t *testing.T) {
	matchResult := &result{id: 123_456_789_012, format: 1, length: 2, winner: 0, ranked: true}
	playerProfile := profile{xp: 999_999_999_999, matches: 12_345_678, wins: 7, avatar: numAvatars, race: numRaces, season: maxSeason + 1}
	playerProfile.ratings = [numFormats]int64{-5, 2_345}
	playerProfile.in[levelBoard] = true
	playerProfile.remember(matchResult, resultPlayer{team: 1, race: 2, eloDelta: -4_999, xp: 9_999_999_999})
	playerProfile.remember(&result{id: 5, winner: -1}, resultPlayer{eloDelta: 4_999})
	enc := encodeProfile(playerProfile)
	uassert.Equal(t, profileHead+2*lastWidth, len(enc))
	uassert.Equal(t, enc, encodeProfile(decodeProfile(enc)))
	back := decodeProfile(enc)
	uassert.Equal(t, playerProfile.xp, back.xp)
	uassert.Equal(t, playerProfile.matches, back.matches)
	uassert.Equal(t, playerProfile.wins, back.wins)
	uassert.Equal(t, 1, back.race, "the race of the last match, plus one")
	uassert.Equal(t, numAvatars, back.avatar)
	uassert.Equal(t, maxSeason+1, back.season)
	uassert.Equal(t, int64(-5), back.ratings[0])
	uassert.Equal(t, int64(2_345), back.ratings[1])
	uassert.Equal(t, int64(2_345), back.seasonRating(1, maxSeason))
	uassert.Equal(t, seasonStartRating, back.seasonRating(1, 3), "another season starts again")
	uassert.True(t, back.in[levelBoard])
	uassert.False(t, back.in[0])
	last := back.lastMatches()
	uassert.Equal(t, 2, len(last))
	uassert.Equal(t, uint64(5), last[0].id)
	uassert.Equal(t, 0, last[0].outcome)
	uassert.Equal(t, int64(4_999), last[0].eloDelta)
	uassert.Equal(t, uint64(123_456_789_012), last[1].id)
	uassert.Equal(t, 1, last[1].format)
	uassert.Equal(t, 2, last[1].length)
	uassert.Equal(t, -1, last[1].outcome)
	uassert.True(t, last[1].ranked)
	uassert.Equal(t, int64(-4_999), last[1].eloDelta)
	uassert.Equal(t, int64(9_999_999_999), last[1].xp)
}

// A key of a ranking ends with its value, the separator and the player; a
// rating ranking starts it with the season, the newest first.
func TestRankKey(t *testing.T) {
	for _, rank := range []int64{-5, 0, 1016, 999_999_999_999} {
		uassert.Equal(t, uint64(42), rankedID(rankKey(rank, 42)))
		uassert.Equal(t, rank, rankedValue(rankKey(rank, 42)))
		uassert.Equal(t, uint64(42), rankedID(ratingKey(7, rank, 42)))
		uassert.Equal(t, rank, rankedValue(ratingKey(7, rank, 42)))
	}
	uassert.Equal(t, uint64(42), rankedID(rankKey(rankTop+1, 42)))
	uassert.True(t, rankKey(1100, 9) < rankKey(1000, 1), "the highest value first")
	uassert.True(t, rankKey(1000, 1) < rankKey(1000, 2), "then the oldest player")
	uassert.True(t, ratingKey(2, 900, 9) < ratingKey(1, 1100, 1), "the newest season first")
	uassert.True(t, seasonKey(1) < ratingKey(1, rankTop, 1), "a season's own key before its players")
	uassert.True(t, ratingKey(0, 1000, 1)[:seasonWidth] == seasonKey(0))
	uassert.Equal(t, seasonWidth, len(seasonKey(0)))
	uassert.Equal(t, seasonWidth, len(seasonKey(maxSeason)))
}

// Each kind of seat has one name, in the seats, the results and ResultJSON.
func TestSeatKinds(t *testing.T) {
	for seatKindID := onChain; seatKindID < numSeatKinds; seatKindID++ {
		kind, ok := offChainKind(seatKindID.String())
		uassert.Equal(t, seatKindID != onChain, ok, seatKindID.String())
		if ok {
			uassert.True(t, seatKindID == kind, seatKindID.String())
			uassert.Equal(t, seatKindID.String(), seatToken(resultPlayer{kind: seatKindID}))
		}
	}
	uassert.Equal(t, "7", seatToken(resultPlayer{playerID: 7}))
	_, ok := offChainKind("7")
	uassert.False(t, ok)
}

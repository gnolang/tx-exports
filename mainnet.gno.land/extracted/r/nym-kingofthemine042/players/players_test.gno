package players

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-kingofthemine042/packed/v1"
)

const (
	testGameRealm = "gno.land/r/nym-kingofthemine042/game/v2"
	testShopRealm = "gno.land/r/nym-kingofthemine042/shop/v1"
)

var (
	adminAddr  = testutils.TestAddress("admin")
	serverAddr = testutils.TestAddress("server")
	alice      = testutils.TestAddress("alice") // a wallet
	bob        = testutils.TestAddress("bob")   // a wallet
	guest      = testutils.TestAddress("guest")
	bot        = testutils.TestAddress("bot")
	aliceKey   = testutils.TestAddress("alicekey")
	stranger   = testutils.TestAddress("stranger")
)

// reset puts the realm in a known state: admin, server and game realm set,
// no player.
func reset() {
	admin = adminAddr
	pendingAdmin = ""
	server = serverAddr
	gameRealm = testGameRealm
	shopRealm = testShopRealm
	nextID = 0
	records = packed.Map{}
	ratings = packed.Map{}
	addressBook = packed.Map{}
	nameOwners = packed.Map{}
	pendingKeys = packed.Map{}
}

// testing.SetRealm applies to the frame that calls it, so each test calls
// it directly rather than through a helper.

func TestAdminHandover(cur realm, t *testing.T) {
	reset()

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "players: only the admin can do this", func() {
		ProposeAdmin(cross(cur), stranger)
	})

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	ProposeAdmin(cross(cur), bob)
	uassert.Equal(t, adminAddr, Admin(), "admin unchanged until accepted")

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "players: no admin handover pending for this address", func() {
		AcceptAdmin(cross(cur))
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptAdmin(cross(cur))
	uassert.Equal(t, bob, Admin())
	uassert.Equal(t, address(""), PendingAdmin())
}

func TestServerAndGameRealmAreAdminOnly(cur realm, t *testing.T) {
	reset()

	testing.SetRealm(testing.NewUserRealm(serverAddr))
	uassert.AbortsWithMessage(t, cur, "players: only the admin can do this", func() {
		SetServer(cross(cur), serverAddr)
	})
	uassert.AbortsWithMessage(t, cur, "players: only the admin can do this", func() {
		SetGameRealm(cross(cur), "gno.land/r/evil/game")
	})

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	SetServer(cross(cur), "")
	uassert.Equal(t, address(""), Server())

	// With the server key revoked, nobody can mark addresses.
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	uassert.AbortsWithMessage(t, cur, "players: only the server can do this", func() {
		MarkGuest(cross(cur), guest)
	})
}

func TestMarks(cur realm, t *testing.T) {
	reset()

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "players: only the server can do this", func() {
		MarkGuest(cross(cur), guest)
	})

	testing.SetRealm(testing.NewUserRealm(serverAddr))
	MarkGuest(cross(cur), guest)
	MarkBot(cross(cur), bot)
	uassert.Equal(t, int(Guest), int(MarkOf(guest)))
	uassert.Equal(t, int(Bot), int(MarkOf(bot)))
	uassert.Equal(t, int(Unmarked), int(MarkOf(alice)))

	// An address that already has a player cannot be marked, so a leaked
	// server key cannot unrank an existing wallet.
	testing.SetRealm(testing.NewCodeRealm(testGameRealm))
	PlayerOf(cross(cur), alice)
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	uassert.AbortsWithMessage(t, cur, "players: only a fresh address can be marked", func() {
		MarkGuest(cross(cur), alice)
	})

	// The admin can repair a mark.
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	ClearMark(cross(cur), guest)
	uassert.Equal(t, int(Unmarked), int(MarkOf(guest)))
}

func TestPlayerOfCreatesOnce(cur realm, t *testing.T) {
	reset()

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "players: only the authorized game realm can do this", func() {
		PlayerOf(cross(cur), alice)
	})

	testing.SetRealm(testing.NewCodeRealm(testGameRealm))
	id := PlayerOf(cross(cur), alice)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, id, PlayerOf(cross(cur), alice), "same player on the next action")
	uassert.Equal(t, uint64(2), PlayerOf(cross(cur), bob))
	uassert.Equal(t, 2, PlayerCount())

	got, ok := PlayerIDOf(alice)
	uassert.True(t, ok)
	uassert.Equal(t, id, got)

	// A different game realm is refused.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/game"))
	uassert.AbortsWithMessage(t, cur, "players: only the authorized game realm can do this", func() {
		PlayerOf(cross(cur), stranger)
	})
}

func TestRanking(cur realm, t *testing.T) {
	reset()

	testing.SetRealm(testing.NewUserRealm(serverAddr))
	MarkGuest(cross(cur), guest)
	MarkBot(cross(cur), bot)

	testing.SetRealm(testing.NewCodeRealm(testGameRealm))
	walletID := PlayerOf(cross(cur), alice)
	guestID := PlayerOf(cross(cur), guest)
	botID := PlayerOf(cross(cur), bot)

	uassert.True(t, IsRanked(walletID), "a wallet is ranked")
	uassert.False(t, IsRanked(guestID), "a guest is not ranked")
	uassert.False(t, IsRanked(botID), "a bot is not ranked")
	uassert.False(t, IsRanked(999), "an unknown player is not ranked")

	// An email sign-in verifies the guest's player, which becomes ranked.
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	MarkGuest(cross(cur), testutils.TestAddress("guestphone"))
	BindAddress(cross(cur), guestID, testutils.TestAddress("guestphone"))
	uassert.True(t, IsRanked(guestID), "a verified player is ranked")
}

func TestElo(cur realm, t *testing.T) {
	reset()

	testing.SetRealm(testing.NewUserRealm(serverAddr))
	MarkGuest(cross(cur), guest)

	testing.SetRealm(testing.NewCodeRealm(testGameRealm))
	aliceID := PlayerOf(cross(cur), alice)
	bobID := PlayerOf(cross(cur), bob)
	guestID := PlayerOf(cross(cur), guest)

	uassert.Equal(t, DefaultElo, Elo(aliceID, 0))
	ApplyElo(cross(cur), 0, []uint64{aliceID, bobID}, []int64{16, -16})
	uassert.Equal(t, int64(1016), Elo(aliceID, 0))
	uassert.Equal(t, int64(984), Elo(bobID, 0))
	uassert.Equal(t, DefaultElo, Elo(aliceID, 1), "other formats are untouched")

	ApplyElo(cross(cur), 1, []uint64{aliceID}, []int64{-5})
	uassert.Equal(t, int64(995), Elo(aliceID, 1))

	uassert.AbortsWithMessage(t, cur, "players: only ranked players have a rating", func() {
		ApplyElo(cross(cur), 0, []uint64{guestID}, []int64{10})
	})
	uassert.AbortsWithMessage(t, cur, "players: one delta per player", func() {
		ApplyElo(cross(cur), 0, []uint64{aliceID, bobID}, []int64{1})
	})
	uassert.AbortsWithMessage(t, cur, "players: unknown format", func() {
		ApplyElo(cross(cur), MaxFormats, []uint64{aliceID}, []int64{1})
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "players: only the authorized game realm can do this", func() {
		ApplyElo(cross(cur), 0, []uint64{aliceID}, []int64{500})
	})
}

func TestNames(cur realm, t *testing.T) {
	reset()

	uassert.Equal(t, "", ValidateName("alice_42"))
	uassert.Equal(t, "players: a name has 3 to 16 characters", ValidateName("al"), "too short")
	uassert.NotEqual(t, "", ValidateName("a_name_far_too_long"), "too long")
	uassert.NotEqual(t, "", ValidateName("Alice"), "uppercase")
	uassert.NotEqual(t, "", ValidateName("ali ce"), "space")
	uassert.NotEqual(t, "", ValidateName("al[i](x)"), "markdown")

	testing.SetRealm(testing.NewCodeRealm(testGameRealm))
	id := PlayerOf(cross(cur), alice)
	bobID := PlayerOf(cross(cur), bob)
	SetFirstName(cross(cur), id, "alice")
	owner, ok := NameOwner("alice")
	uassert.True(t, ok)
	uassert.Equal(t, id, owner)
	info, _ := Player(id)
	uassert.Equal(t, "alice", info.Name)

	uassert.AbortsWithMessage(t, cur, "players: a name only uses a-z, 0-9 and _", func() {
		SetFirstName(cross(cur), bobID, "Bob!")
	})
	uassert.AbortsWithMessage(t, cur, "players: this name is taken", func() {
		SetFirstName(cross(cur), bobID, "alice")
	})
	// A first name is given once: a new one is bought in the shop.
	uassert.AbortsWithMessage(t, cur, "players: this player has a name already; a new one is bought in the shop", func() {
		SetFirstName(cross(cur), id, "queen")
	})
	uassert.AbortsWithMessage(t, cur, "players: only the authorized shop realm can do this", func() {
		Rename(cross(cur), id, "queen")
	})

	// Neither a player nor the server names a player directly.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "players: only the authorized game realm can do this", func() {
		SetFirstName(cross(cur), id, "queen")
	})
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	uassert.AbortsWithMessage(t, cur, "players: only the authorized shop realm can do this", func() {
		Rename(cross(cur), id, "queen")
	})

	// The shop renames a player who has a name, and the old name is released.
	testing.SetRealm(testing.NewCodeRealm(testShopRealm))
	uassert.AbortsWithMessage(t, cur, "players: this player has no name yet", func() {
		Rename(cross(cur), bobID, "bob")
	})
	uassert.AbortsWithMessage(t, cur, "players: this is the player's name already", func() {
		Rename(cross(cur), id, "alice")
	})
	Rename(cross(cur), id, "queen")
	_, taken := NameOwner("alice")
	uassert.False(t, taken)
	testing.SetRealm(testing.NewCodeRealm(testGameRealm))
	SetFirstName(cross(cur), bobID, "alice")

	// The admin can reset an offensive name.
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	ResetName(cross(cur), id)
	info, _ = Player(id)
	uassert.Equal(t, "", info.Name)
	_, taken = NameOwner("queen")
	uassert.False(t, taken)
	// A player whose name was reset chooses a new one for free.
	testing.SetRealm(testing.NewCodeRealm(testGameRealm))
	SetFirstName(cross(cur), id, "miner")
	info, _ = Player(id)
	uassert.Equal(t, "miner", info.Name)

	// Only the admin authorizes another shop realm.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "players: only the admin can do this", func() {
		SetShopRealm(cross(cur), "gno.land/r/nym-kingofthemine042/shop/v2")
	})
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	SetShopRealm(cross(cur), "gno.land/r/nym-kingofthemine042/shop/v2")
	uassert.Equal(t, "gno.land/r/nym-kingofthemine042/shop/v2", ShopRealm())
	testing.SetRealm(testing.NewCodeRealm(testShopRealm))
	uassert.AbortsWithMessage(t, cur, "players: only the authorized shop realm can do this", func() {
		Rename(cross(cur), id, "digger")
	})
}

func TestDelegatedKey(cur realm, t *testing.T) {
	reset()

	pkgAddr := chain.PackageAddress("gno.land/r/nym-kingofthemine042/players")
	gas := chain.Coins{{Denom: "ugnot", Amount: 2_000_000}}
	testing.IssueCoins(pkgAddr, gas)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(gas)
	AuthorizeKey(cross(cur), aliceKey)
	testing.SetOriginSend(nil)

	aliceID, ok := PlayerIDOf(alice)
	uassert.True(t, ok, "the wallet got a player")
	uassert.True(t, IsPendingKey(aliceKey, aliceID))
	_, owned := PlayerIDOf(aliceKey)
	uassert.False(t, owned, "the key joins only after AcceptKey")

	bk := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(2_000_000), bk.GetCoins(aliceKey).AmountOf("ugnot"), "gas forwarded to the key")

	// Another wallet authorizing the same key cannot capture it: the key
	// names the player it accepts.
	testing.SetRealm(testing.NewUserRealm(bob))
	AuthorizeKey(cross(cur), aliceKey)
	testing.SetRealm(testing.NewUserRealm(aliceKey))
	AcceptKey(cross(cur), aliceID)
	got, _ := PlayerIDOf(aliceKey)
	uassert.Equal(t, aliceID, got)
	uassert.False(t, IsPendingKey(aliceKey, aliceID))

	uassert.AbortsWithMessage(t, cur, "players: no pending authorization for this key", func() {
		AcceptKey(cross(cur), aliceID)
	})

	// The key plays for alice's player, which stays ranked. It is marked as
	// a game key, not a wallet.
	uassert.True(t, IsRanked(aliceID))
	uassert.Equal(t, int(Key), int(MarkOf(aliceKey)))

	// Only the wallet revokes: not the key, not even itself; the wallet
	// cannot revoke itself.
	uassert.AbortsWithMessage(t, cur, "players: only a wallet can revoke an address", func() {
		RevokeKey(cross(cur), aliceKey)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "players: an address cannot revoke itself", func() {
		RevokeKey(cross(cur), alice)
	})
	RevokeKey(cross(cur), aliceKey)
	_, owned = PlayerIDOf(aliceKey)
	uassert.False(t, owned)
	uassert.Equal(t, int(Key), int(MarkOf(aliceKey)), "a revoked key keeps its mark")

	// A guest cannot authorize keys.
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	MarkGuest(cross(cur), guest)
	testing.SetRealm(testing.NewUserRealm(guest))
	uassert.AbortsWithMessage(t, cur, "players: only a wallet can authorize a game key", func() {
		AuthorizeKey(cross(cur), stranger)
	})

	// A key already owned by a player cannot be authorized.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "players: this key already belongs to a player", func() {
		AuthorizeKey(cross(cur), alice)
	})

	// Only a direct wallet call is accepted, so a script cannot fake the
	// coins it forwards.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/wrapper"))
	uassert.AbortsWithMessage(t, cur, "players: AuthorizeKey must be called directly by a wallet", func() {
		AuthorizeKey(cross(cur), stranger)
	})
}

// The attack of the review of 1 December: a game key stolen with its device
// authorized a key of its own, then detached the wallet, and kept the
// player, its rating and its purchases.
func TestAStolenKeyCannotTakeThePlayer(cur realm, t *testing.T) {
	reset()
	thief := testutils.TestAddress("thief")

	testing.SetRealm(testing.NewUserRealm(alice))
	AuthorizeKey(cross(cur), aliceKey)
	aliceID, _ := PlayerIDOf(alice)
	testing.SetRealm(testing.NewUserRealm(aliceKey))
	AcceptKey(cross(cur), aliceID)

	// The thief holds aliceKey.
	uassert.AbortsWithMessage(t, cur, "players: only a wallet can authorize a game key", func() {
		AuthorizeKey(cross(cur), thief)
	})
	uassert.AbortsWithMessage(t, cur, "players: only a wallet can revoke an address", func() {
		RevokeKey(cross(cur), alice)
	})
	owner, _ := PlayerIDOf(alice)
	uassert.Equal(t, aliceID, owner, "the wallet keeps its player")

	// The wallet detaches the stolen key.
	testing.SetRealm(testing.NewUserRealm(alice))
	RevokeKey(cross(cur), aliceKey)
	_, owned := PlayerIDOf(aliceKey)
	uassert.False(t, owned)
}

// A leaked server key could bind a key of its own to a wallet's player, or
// detach the wallet: it no longer can. The admin repairs what a key did.
func TestALeakedServerKeyCannotTakeAWallet(cur realm, t *testing.T) {
	reset()
	evil := testutils.TestAddress("evil")
	fresh := testutils.TestAddress("fresh")

	testing.SetRealm(testing.NewUserRealm(alice))
	AuthorizeKey(cross(cur), aliceKey)
	aliceID, _ := PlayerIDOf(alice)
	testing.SetRealm(testing.NewUserRealm(aliceKey))
	AcceptKey(cross(cur), aliceID)

	testing.SetRealm(testing.NewUserRealm(serverAddr))
	MarkGuest(cross(cur), evil)
	uassert.AbortsWithMessage(t, cur, "players: the server cannot change a wallet's player", func() {
		BindAddress(cross(cur), aliceID, evil)
	})
	uassert.AbortsWithMessage(t, cur, "players: the server cannot change a wallet's player", func() {
		UnbindAddress(cross(cur), aliceID, alice)
	})
	// An unmarked address would count as a wallet: the server binds only guest keys.
	uassert.AbortsWithMessage(t, cur, "players: the server binds only guest keys", func() {
		BindAddress(cross(cur), 0, fresh)
	})

	// The admin, and only the admin, detaches any address.
	uassert.AbortsWithMessage(t, cur, "players: only the admin can do this", func() {
		DetachAddress(cross(cur), aliceID, aliceKey)
	})
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	DetachAddress(cross(cur), aliceID, aliceKey)
	_, owned := PlayerIDOf(aliceKey)
	uassert.False(t, owned)
	uassert.True(t, IsRanked(aliceID), "the wallet stays")
}

func TestWithdraw(cur realm, t *testing.T) {
	reset()
	pkgAddr := chain.PackageAddress("gno.land/r/nym-kingofthemine042/players")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 500_000}})

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "players: only the admin can do this", func() {
		Withdraw(cross(cur), stranger, 1)
	})
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	uassert.AbortsWithMessage(t, cur, "players: the realm holds less than that", func() {
		Withdraw(cross(cur), adminAddr, 500_001)
	})
	uassert.AbortsWithMessage(t, cur, "players: withdraw a positive amount", func() {
		Withdraw(cross(cur), adminAddr, 0)
	})
	Withdraw(cross(cur), bob, 500_000)
	uassert.Equal(t, int64(500_000), banker.NewReadonlyBanker().GetCoin(bob, "ugnot"))
}

func TestEmailBinding(cur realm, t *testing.T) {
	reset()

	laptop := testutils.TestAddress("laptop")
	phone := testutils.TestAddress("phone")

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "players: only the server can do this", func() {
		BindAddress(cross(cur), 0, laptop)
	})

	testing.SetRealm(testing.NewUserRealm(serverAddr))
	MarkGuest(cross(cur), laptop)
	MarkGuest(cross(cur), phone)
	id := BindAddress(cross(cur), 0, laptop)
	uassert.Equal(t, uint64(1), id, "a new verified player")
	uassert.Equal(t, id, BindAddress(cross(cur), id, phone), "a second device")

	info, _ := Player(id)
	uassert.True(t, info.Verified)
	uassert.Equal(t, 2, len(info.Addresses))

	uassert.AbortsWithMessage(t, cur, "players: address already belongs to a player", func() {
		BindAddress(cross(cur), 0, phone)
	})

	UnbindAddress(cross(cur), id, laptop)
	_, owned := PlayerIDOf(laptop)
	uassert.False(t, owned)
	uassert.AbortsWithMessage(t, cur, "players: address does not belong to this player", func() {
		UnbindAddress(cross(cur), id, laptop)
	})
}

func TestMaxAddresses(cur realm, t *testing.T) {
	reset()

	testing.SetRealm(testing.NewUserRealm(serverAddr))
	device := func(name string) address {
		wallet := testutils.TestAddress(name)
		MarkGuest(cross(cur), wallet)
		return wallet
	}
	id := BindAddress(cross(cur), 0, device("device0"))
	for i := 1; i < MaxAddresses; i++ {
		BindAddress(cross(cur), id, device("device"+string(rune('a'+i))))
	}
	uassert.AbortsWithMessage(t, cur, "players: too many addresses for one player", func() {
		BindAddress(cross(cur), id, device("onemore"))
	})
}

func TestReturnedInfoIsACopy(cur realm, t *testing.T) {
	reset()

	testing.SetRealm(testing.NewCodeRealm(testGameRealm))
	id := PlayerOf(cross(cur), alice)
	info, _ := Player(id)
	info.Addresses[0] = bob
	again, _ := Player(id)
	uassert.Equal(t, alice, again.Addresses[0], "callers cannot change the registry")
}

func TestRender(cur realm, t *testing.T) {
	reset()

	uassert.True(t, strings.Contains(Render(""), "No player yet."))

	testing.SetRealm(testing.NewCodeRealm(testGameRealm))
	SetFirstName(cross(cur), PlayerOf(cross(cur), alice), "alice")
	PlayerOf(cross(cur), bob)
	ApplyElo(cross(cur), 0, []uint64{1}, []int64{8})

	home := Render("")
	uassert.True(t, strings.Contains(home, "- Players: 2"))
	uassert.True(t, strings.Contains(home, "[alice](:player/1)"))
	uassert.True(t, strings.Contains(home, "[Player #2](:player/2)"))

	page := Render("player/1")
	uassert.True(t, strings.Contains(page, "# alice"))
	uassert.True(t, strings.Contains(page, "- Rating in 1v1: 1008\n"))
	uassert.False(t, strings.Contains(page, "2v2"), "no rating shown in a format never played")
	ApplyElo(cross(cur), 1, []uint64{1}, []int64{-8})
	uassert.True(t, strings.Contains(Render("player/1"), "- Rating in 1v1: 1008\n- Rating in 2v2: 992\n"))
	ApplyElo(cross(cur), 2, []uint64{1}, []int64{5}) // a format a later game realm adds
	uassert.True(t, strings.Contains(Render("player/1"), "- Rating in 2v2: 992\n- Rating in format 2: 1005\n"))

	uassert.True(t, strings.Contains(Render("player/42"), "Player not found"))
	uassert.True(t, strings.Contains(Render("player/[x](y)"), "Player not found"))
}

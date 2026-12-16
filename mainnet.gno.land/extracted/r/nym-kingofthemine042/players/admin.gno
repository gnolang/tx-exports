package players

import (
	"chain"
	"chain/banker"
	"strconv"
)

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("players: only the admin can do this")
	}
}

// ProposeAdmin starts handing the admin role to addr. The handover completes
// only when addr calls AcceptAdmin, so a typo cannot lock the realm.
func ProposeAdmin(cur realm, addr address) {
	assertAdmin(cur)
	assertValid(addr)
	pendingAdmin = addr
}

// AcceptAdmin completes a handover started by ProposeAdmin.
func AcceptAdmin(cur realm) {
	caller := cur.Previous().Address()
	if pendingAdmin == "" || caller != pendingAdmin {
		panic("players: no admin handover pending for this address")
	}
	admin = caller
	pendingAdmin = ""
	chain.Emit("AdminChanged", "admin", caller.String())
}

// SetServer designates the server key. An empty address revokes it.
func SetServer(cur realm, addr address) {
	assertAdmin(cur)
	if addr != "" {
		assertValid(addr)
	}
	server = addr
	chain.Emit("ServerChanged", "server", addr.String())
}

// SetGameRealm authorizes the game realm at pkgPath to create players and
// update ratings. An empty path revokes the authorization.
func SetGameRealm(cur realm, pkgPath string) {
	assertAdmin(cur)
	gameRealm = pkgPath
	chain.Emit("GameRealmChanged", "path", pkgPath)
}

// SetShopRealm authorizes the shop realm at pkgPath to change the names of
// players who paid for it. An empty path revokes the authorization.
func SetShopRealm(cur realm, pkgPath string) {
	assertAdmin(cur)
	shopRealm = pkgPath
	chain.Emit("ShopRealmChanged", "path", pkgPath)
}

// ResetName clears an offensive name: the player can then choose a new one
// for free, as a first name.
func ResetName(cur realm, playerID uint64) {
	assertAdmin(cur)
	player := mustPlayer(playerID)
	clearName(&player)
	save(player)
}

// ClearMark removes the guest or bot mark of an address, to repair marks set
// by mistake or by a leaked server key.
func ClearMark(cur realm, addr address) {
	assertAdmin(cur)
	id, _ := addressEntry(addr)
	setAddressEntry(addr, id, Unmarked)
	if id != 0 {
		save(mustPlayer(id)) // the player may be ranked now
	}
	chain.Emit("MarkCleared", "address", addr.String())
}

// DetachAddress detaches addr from a player, to repair what a stolen key or
// a leaked server key did; the admin then revokes the server key with
// SetServer if it leaked.
func DetachAddress(cur realm, playerID uint64, addr address) {
	assertAdmin(cur)
	player := mustPlayer(playerID)
	unbindAddress(&player, addr)
	save(player)
}

// Withdraw sends GNOT that reached this realm by mistake: AuthorizeKey
// forwards what it receives, so the realm holds none otherwise.
func Withdraw(cur realm, to address, ugnot int64) {
	assertAdmin(cur)
	assertValid(to)
	if ugnot <= 0 {
		panic("players: withdraw a positive amount")
	}
	realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if realmBanker.GetCoin(cur.Address(), "ugnot") < ugnot {
		panic("players: the realm holds less than that")
	}
	realmBanker.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: ugnot}})
	chain.Emit(
		"Withdrawn",
		"to", to.String(),
		"ugnot", strconv.FormatInt(ugnot, 10),
	)
}

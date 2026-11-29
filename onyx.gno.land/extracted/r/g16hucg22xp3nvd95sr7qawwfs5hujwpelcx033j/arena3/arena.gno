package arena3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// ARENA FANTASY. Collectible card battle, anime fantasy, on Gno.land
// Onyx testnet. Players register for 5 free starter cards, build a
// 5-card deck, battle AI teams in turn-based PvE or fight another
// player in 1v1 PvP through Quick Match or a direct challenge, earn
// XP, buy premium cards, upgrade stats, unlock skills, lock GNOT for
// progression bonuses, and climb the leaderboard. Winning a battle
// pays XP once; losing costs 10 XP (never below 0, level never drops).
//
// Testnet only. No gambling, no loot boxes, no yield promises. The
// Arcane Lock is a game progression mechanic, not staking or an
// investment: it only boosts XP and energy while locked, and the exact
// locked amount is returned after the unlock height.
//
// Caller identity: every tx function reads the caller from
// cur.Previous().Address(), never from a frontend-supplied address.
// Payments are verified with unsafe.OriginSend() paired with
// cur.Previous().IsUserCall(), per the stdlib security guidance:
// IsUserCall is true only for a direct EOA call, where the -send coins
// are guaranteed to have landed at this realm. IsUser() would also
// accept maketx-run ephemeral realms, which can pre-consume the
// envelope, so it is never used for payment checks.
//
// Randomness: the enemy team and AI choices are derived from block
// height plus the caller address. Height is public, so all of it is
// predictable. Demo only, never for real money.
//
// Time is block height. The Arcane Lock lasts 700 blocks.

const (
	maxLevel      = 10
	skillPrice    = 3_000_000 // 3 GNOT, in ugnot
	lockDuration  = 700       // blocks
	lockBonusXP   = 25        // percent
	lockBonusEner = 10        // max energy
	skillCost     = 1         // energy per skill use
)

var (
	players   avl.Tree // address string -> *playerState
	instances avl.Tree // instance id string -> *cardInstance
	battles   avl.Tree // address string -> *battleState
	nextInst  int
)

// Character skill kinds.
const (
	skillDamage     = 0 // damage with a multiplier
	skillHeal       = 1 // restore HP, no damage
	skillShield     = 2 // block the next 15 damage, no damage
	skillDebuff     = 3 // damage, enemy -2 ATK next turn
	skillDamageHeal = 4 // damage, plus heal the attacker
)

type charDef struct {
	id       int
	name     string
	rarity   string
	hp       int
	atk      int
	def      int
	energy   int
	skill    string
	skillK   int
	mult10   int // damage multiplier x10, e.g. 15 = 1.5x
	healAmt  int
	shield   int
	debuff   int
}

// charDefByID returns the static definition of one of the 10 original
// characters. Unknown ids panic.
func charDefByID(id int) charDef {
	switch id {
	case 1:
		return charDef{1, "Akira Flameblade", "Common", 80, 14, 4, 3, "Flame Slash", skillDamage, 15, 0, 0, 0}
	case 2:
		return charDef{2, "Luna Moonwhisper", "Common", 65, 12, 3, 4, "Moon Heal", skillHeal, 10, 25, 0, 0}
	case 3:
		return charDef{3, "Kaito Stormfist", "Common", 90, 13, 5, 3, "Thunder Punch", skillDamage, 15, 0, 0, 0}
	case 4:
		return charDef{4, "Yuki Frostbloom", "Rare", 75, 16, 5, 4, "Frost Arrow", skillDebuff, 15, 0, 0, 2}
	case 5:
		return charDef{5, "Ren Shadowdancer", "Rare", 70, 18, 3, 4, "Shadow Strike", skillDamage, 18, 0, 0, 0}
	case 6:
		return charDef{6, "Sakura Petalguard", "Rare", 95, 12, 8, 4, "Petal Shield", skillShield, 10, 0, 15, 0}
	case 7:
		return charDef{7, "Daichi Stoneheart", "Epic", 120, 16, 10, 3, "Stone Slam", skillDamage, 16, 0, 0, 0}
	case 8:
		return charDef{8, "Hikari Starforge", "Epic", 100, 20, 6, 5, "Holy Blade", skillDamage, 17, 0, 0, 0}
	case 9:
		return charDef{9, "Kuro Voidreaper", "Epic", 85, 24, 4, 5, "Void Slash", skillDamage, 20, 0, 0, 0}
	case 10:
		return charDef{10, "Celestia Dawnqueen", "Legendary", 110, 22, 8, 6, "Dawn Judgment", skillDamageHeal, 20, 15, 0, 0}
	}
	panic("unknown character")
}

// shopPrice returns the shop price in ugnot for a character, and
// whether it is listed. Commons 1-3 are never sold.
func shopPrice(charID int) (int64, bool) {
	switch charID {
	case 4, 5, 6:
		return 5_000_000, true
	case 7, 8, 9:
		return 15_000_000, true
	case 10:
		return 50_000_000, true
	}
	return 0, false
}

type playerState struct {
	user         address
	level        int
	xp           int64
	wins         int
	losses       int
	locked       int64
	unlockHeight int64
	deck         [5]int
	deckSet      bool
}

type cardInstance struct {
	id      int
	charID  int
	owner   address
	level   int
	skill   bool // skill unlocked
}

// PlayerInfo is the read view of one player.
type PlayerInfo struct {
	User         address
	Level        int
	XP           int64
	Wins         int
	Losses       int
	Locked       int64
	UnlockHeight int64
	DeckSet      bool
}

// CardInfo is the read view of one card instance.
type CardInfo struct {
	InstanceID int
	CharID     int
	Owner      address
	Level      int
	HP         int
	ATK        int
	DEF        int
	Energy     int
	Skill      bool
}

// Register creates a player and grants the 5 free starter cards,
// character ids 1-5. Errors if already registered.
func Register(cur realm) {
	runtime.AssertOriginCall()
	register(cur.Previous().Address())
}

func register(user address) {
	if findPlayer(user) != nil {
		panic("already registered")
	}
	ps := &playerState{user: user, level: 1}
	players.Set(user.String(), ps)
	for charID := 1; charID <= 5; charID++ {
		mintCard(user, charID)
	}
}

func mintCard(user address, charID int) int {
	id := nextInst
	nextInst++
	inst := &cardInstance{id: id, charID: charID, owner: user, level: 1}
	instances.Set(strconv.Itoa(id), inst)
	return id
}

// SetDeck sets the player's 5-card battle deck. Exactly 5, all owned
// by the caller, no duplicates. Errors otherwise. Five scalar params,
// not a [5]int array: MsgCall cannot pass array args at all (the
// keeper rejects the arg count, and convertArgToGno only supports
// [N]byte), so an array param would make this function uncallable
// from a tx. The app sends 5 separate args.
func SetDeck(cur realm, c1, c2, c3, c4, c5 int) {
	runtime.AssertOriginCall()
	setDeck(cur.Previous().Address(), [5]int{c1, c2, c3, c4, c5})
}

func setDeck(user address, cardIDs [5]int) {
	ps := mustPlayer(user)
	seen := map[int]bool{}
	for _, id := range cardIDs {
		if seen[id] {
			panic("duplicate card in deck")
		}
		seen[id] = true
		inst := mustInstance(id)
		if inst.owner != user {
			panic("card not owned by caller")
		}
	}
	ps.deck = cardIDs
	ps.deckSet = true
}

// BuyCard mints a shop-listed character as a new instance for the
// caller. The sent coins must be exactly the price, in ugnot only.
func BuyCard(cur realm, charID int) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	buyCard(cur.Previous().Address(), charID, unsafe.OriginSend())
}

func buyCard(user address, charID int, sent chain.Coins) int {
	mustPlayer(user)
	price, listed := shopPrice(charID)
	if !listed {
		panic("character not for sale")
	}
	mustExactPayment(sent, price)
	return mintCard(user, charID)
}

// UpgradeCard raises one owned card one level. Cost is level *
// 1,000,000 ugnot, sent with the call. Per level: +5 HP, +2 ATK,
// +1 DEF. Max level 10, and stats cap at base+50 HP, base+20 ATK,
// base+10 DEF, so no card can become unbeatable.
func UpgradeCard(cur realm, instanceID int) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	upgradeCard(cur.Previous().Address(), instanceID, unsafe.OriginSend())
}

func upgradeCard(user address, instanceID int, sent chain.Coins) {
	inst := mustInstance(instanceID)
	if inst.owner != user {
		panic("card not owned by caller")
	}
	if inst.level >= maxLevel {
		panic("card already at max level")
	}
	mustExactPayment(sent, int64(inst.level)*1_000_000)
	inst.level++
}

// UnlockSkill unlocks the skill of one owned card instance, once.
// Costs exactly 3,000,000 ugnot, sent with the call.
func UnlockSkill(cur realm, instanceID int) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	unlockSkill(cur.Previous().Address(), instanceID, unsafe.OriginSend())
}

func unlockSkill(user address, instanceID int, sent chain.Coins) {
	inst := mustInstance(instanceID)
	if inst.owner != user {
		panic("card not owned by caller")
	}
	if inst.skill {
		panic("skill already unlocked")
	}
	mustExactPayment(sent, skillPrice)
	inst.skill = true
}

// LockGNOT locks GNOT for game progression. Any amount over 0, sent
// with the call. One active lock at a time. Unlock height is the
// current height plus 700 blocks. While locked the player earns +25%
// XP and +10 max energy. This is not staking or an investment: the
// exact locked amount is returned, nothing is earned on the lock.
func LockGNOT(cur realm, amount int64) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	lockGNOT(cur.Previous().Address(), amount, unsafe.OriginSend(), runtime.ChainHeight())
}

func lockGNOT(user address, amount int64, sent chain.Coins, height int64) {
	ps := mustPlayer(user)
	if amount <= 0 {
		panic("lock amount must be positive")
	}
	if ps.locked > 0 {
		panic("lock already active")
	}
	mustExactPayment(sent, amount)
	ps.locked = amount
	ps.unlockHeight = height + lockDuration
}

// UnlockGNOT returns the locked GNOT to its owner, after the unlock
// height only. The lock is zeroed before the payout, so there is no
// double withdraw, no early withdraw, and no over-withdraw.
func UnlockGNOT(cur realm) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	user := cur.Previous().Address()
	amt := unlockGNOT(user, runtime.ChainHeight())
	if amt > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
			cur.Address(), user, chain.Coins{{"ugnot", amt}})
	}
}

func unlockGNOT(user address, height int64) int64 {
	ps := mustPlayer(user)
	if ps.locked <= 0 {
		panic("no active lock")
	}
	if height < ps.unlockHeight {
		panic("lock not yet unlocked")
	}
	amt := ps.locked
	ps.locked = 0
	ps.unlockHeight = 0
	return amt
}

// GetPlayer returns one player's read view. Zero stats if never
// registered.
func GetPlayer(user address) PlayerInfo {
	ps := findPlayer(user)
	if ps == nil {
		return PlayerInfo{User: user, Level: 0}
	}
	return toPlayerInfo(ps)
}

// GetCards returns all card instances owned by one address.
func GetCards(user address) []CardInfo {
	out := []CardInfo{}
	instances.Iterate("", "", func(key string, value any) bool {
		inst := value.(*cardInstance)
		if inst.owner == user {
			out = append(out, toCardInfo(inst))
		}
		return false
	})
	return out
}

// Leaderboard returns the top 20 players by wins, then XP.
func Leaderboard() []PlayerInfo {
	list := []PlayerInfo{}
	players.Iterate("", "", func(key string, value any) bool {
		list = append(list, toPlayerInfo(value.(*playerState)))
		return false
	})
	for i := 1; i < len(list); i++ {
		for j := i; j > 0; j-- {
			better := list[j].Wins > list[j-1].Wins ||
				(list[j].Wins == list[j-1].Wins && list[j].XP > list[j-1].XP)
			if !better {
				break
			}
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
	if len(list) > 20 {
		list = list[:20]
	}
	return list
}

func Render(path string) string {
	// Render has no tx caller, so player-specific views take the
	// address as a path suffix: "<addr>", "cards/<addr>",
	// "deck/<addr>", "battle/<addr>", "lock/<addr>". The bare forms
	// below return every player's data in the same line formats.
	// "shop" and "leaderboard" are global.
	if path == "shop" {
		out := ""
		for id := 4; id <= 10; id++ {
			price, _ := shopPrice(id)
			d := charDefByID(id)
			out += ufmt.Sprintf("SHOP %d %d %s\n", id, price, d.rarity)
		}
		return out
	}
	if path == "leaderboard" {
		out := ""
		for _, p := range Leaderboard() {
			out += ufmt.Sprintf("LEADER %s %d %d %d\n", p.User.String(), p.Wins, p.Level, p.XP)
		}
		return out
	}
	if path == "queue" {
		return renderQueue()
	}
	if path == "" {
		return "# ARENA FANTASY\n\nCollectible card battle. Register, build a 5-card deck, battle the AI or fight another player in PvP, earn XP, buy cards, upgrade, unlock skills, lock GNOT for +25% XP and +10 energy. Losing a battle costs 10 XP.\n\nPlayer summary: Render(\"<your address>\"). Cards: Render(\"cards/<your address>\"). Deck, battle and lock take the same address suffix. Shop: Render(\"shop\"). Leaderboard: Render(\"leaderboard\"). Quick Match line: Render(\"queue\"). Challenges: Render(\"pvp/<your address>\"). PvP battle: Render(\"pvpbattle/<challenge id>\").\n"
	}
	parts := strings.Split(path, "/")
	kind := parts[0]
	addrStr := ""
	if len(parts) > 1 {
		addrStr = parts[1]
	} else if kind != "cards" && kind != "deck" && kind != "battle" && kind != "lock" && kind != "pvp" && kind != "pvpbattle" && kind != "queue" {
		// A bare address is a player summary request.
		addrStr = kind
		kind = ""
	}
	if kind == "" {
		return renderPlayer(address(addrStr))
	}
	if kind == "cards" {
		out := ""
		if addrStr == "" {
			instances.Iterate("", "", func(key string, value any) bool {
				out += cardLine(value.(*cardInstance))
				return false
			})
		} else {
			for _, c := range GetCards(address(addrStr)) {
				out += ufmt.Sprintf("CARD %d %d %d %d %d %d %d %d\n",
					c.InstanceID, c.CharID, c.Level, c.HP, c.ATK, c.DEF, c.Energy, boolToInt(c.Skill))
			}
		}
		return out
	}
	if kind == "deck" {
		if addrStr == "" {
			out := ""
			players.Iterate("", "", func(key string, value any) bool {
				ps := value.(*playerState)
				if ps.deckSet {
					out += deckLine(ps)
				}
				return false
			})
			return out
		}
		ps := findPlayer(address(addrStr))
		if ps == nil || !ps.deckSet {
			return "DECK none\n"
		}
		return deckLine(ps)
	}
	if kind == "battle" {
		if addrStr == "" {
			out := ""
			battles.Iterate("", "", func(key string, value any) bool {
				out += battleLine(value.(*battleState))
				return false
			})
			if out == "" {
				return "BATTLE none\n"
			}
			return out
		}
		return battleLineFor(address(addrStr))
	}
	if kind == "lock" {
		if addrStr == "" {
			out := ""
			players.Iterate("", "", func(key string, value any) bool {
				ps := value.(*playerState)
				out += lockLine(ps)
				return false
			})
			return out
		}
		ps := findPlayer(address(addrStr))
		if ps == nil {
			return "LOCK 0 0 0 0\n"
		}
		return lockLine(ps)
	}
	if kind == "pvp" {
		if addrStr == "" {
			return "PVPCH none\n"
		}
		return renderPvPChallenges(address(addrStr))
	}
	if kind == "pvpbattle" {
		if addrStr == "" {
			return "PVPBATTLE none\n"
		}
		id, err := strconv.Atoi(addrStr)
		if err != nil {
			return "PVPBATTLE none\n"
		}
		return renderPvPBattle(id)
	}
	return "unknown path\n"
}

func renderPlayer(user address) string {
	p := GetPlayer(user)
	out := ufmt.Sprintf("PLAYER %s\n", p.User.String())
	out += ufmt.Sprintf("LEVEL %d\n", p.Level)
	out += ufmt.Sprintf("XP %d\n", p.XP)
	out += ufmt.Sprintf("WINS %d\n", p.Wins)
	out += ufmt.Sprintf("LOSSES %d\n", p.Losses)
	out += ufmt.Sprintf("LOCKED %d\n", p.Locked)
	out += ufmt.Sprintf("LOCK_UNTIL %d\n", p.UnlockHeight)
	return out
}

func cardLine(inst *cardInstance) string {
	hp, atk, def, energy := instStats(inst)
	return ufmt.Sprintf("CARD %d %d %d %d %d %d %d %d\n",
		inst.id, inst.charID, inst.level, hp, atk, def, energy, boolToInt(inst.skill))
}

func deckLine(ps *playerState) string {
	return ufmt.Sprintf("DECK %d %d %d %d %d\n",
		ps.deck[0], ps.deck[1], ps.deck[2], ps.deck[3], ps.deck[4])
}

func battleLineFor(user address) string {
	v := battles.Get(user.String())
	if v == nil {
		return "BATTLE none\n"
	}
	return battleLine(v.(*battleState))
}

func lockLine(ps *playerState) string {
	if ps.locked <= 0 {
		return "LOCK 0 0 0 0\n"
	}
	return ufmt.Sprintf("LOCK %d %d %d %d\n", ps.locked, ps.unlockHeight, lockBonusXP, lockBonusEner)
}

func boolToInt(b bool) int {
	if b {
		return 1
	}
	return 0
}

// instStats returns the current max stats of a card instance: base
// plus per-level gains, capped at base+50 HP, base+20 ATK, base+10 DEF.
func instStats(inst *cardInstance) (hp, atk, def, energy int) {
	d := charDefByID(inst.charID)
	hp = d.hp + (inst.level-1)*5
	if hp > d.hp+50 {
		hp = d.hp + 50
	}
	atk = d.atk + (inst.level-1)*2
	if atk > d.atk+20 {
		atk = d.atk + 20
	}
	def = d.def + (inst.level-1)*1
	if def > d.def+10 {
		def = d.def + 10
	}
	energy = d.energy
	return hp, atk, def, energy
}

// mustExactPayment panics unless the sent coins are exactly one coin
// entry, the wanted amount, in ugnot only. A wrong amount, a wrong
// denom, extra denoms, or no payment all panic.
func mustExactPayment(sent chain.Coins, want int64) {
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != want {
		panic(ufmt.Sprintf("payment must be exactly %d ugnot", want))
	}
}

func mustPlayer(user address) *playerState {
	ps := findPlayer(user)
	if ps == nil {
		panic("not registered")
	}
	return ps
}

func findPlayer(user address) *playerState {
	v := players.Get(user.String())
	if v == nil {
		return nil
	}
	return v.(*playerState)
}

func mustInstance(id int) *cardInstance {
	v := instances.Get(strconv.Itoa(id))
	if v == nil {
		panic("unknown card instance")
	}
	return v.(*cardInstance)
}

func toPlayerInfo(ps *playerState) PlayerInfo {
	return PlayerInfo{
		User:         ps.user,
		Level:        ps.level,
		XP:           ps.xp,
		Wins:         ps.wins,
		Losses:       ps.losses,
		Locked:       ps.locked,
		UnlockHeight: ps.unlockHeight,
		DeckSet:      ps.deckSet,
	}
}

func toCardInfo(inst *cardInstance) CardInfo {
	hp, atk, def, energy := instStats(inst)
	return CardInfo{
		InstanceID: inst.id,
		CharID:     inst.charID,
		Owner:      inst.owner,
		Level:      inst.level,
		HP:         hp,
		ATK:        atk,
		DEF:        def,
		Energy:     energy,
		Skill:      inst.skill,
	}
}

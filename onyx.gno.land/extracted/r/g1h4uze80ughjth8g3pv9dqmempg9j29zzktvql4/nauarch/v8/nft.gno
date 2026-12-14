package nauarch

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	MedalBountyHunter = "bounty-hunter"
	MedalCleanWater   = "clean-water"
	MedalSniper       = "sniper"
	MedalDouser       = "lighthouse-douser"
	MedalStreak       = "streak"
	MedalSmuggler     = "smuggler"

	CleanWaterHits = 4
	SniperPercent  = 50
	DouserWins     = 3
	StreakWins     = 3
	CabinMax       = 40
)

var (
	ErrNoSkin         = errors.New("nauarch: no such skin")
	ErrSkinOwned      = errors.New("nauarch: you have already claimed this skin")
	ErrSkinRank       = errors.New("nauarch: your rank is too low for this skin")
	ErrSkinPrice      = errors.New("nauarch: send exactly the skin's price in ugnot")
	ErrSkinFree       = errors.New("nauarch: this skin is free, send nothing")
	ErrUserCall       = errors.New("nauarch: call this directly from your wallet")
	ErrFlagship       = errors.New("nauarch: your flagship is already afloat")
	ErrNoMedal        = errors.New("nauarch: you have not earned that medal")
	ErrMedalMinted    = errors.New("nauarch: that medal is already in your cabin")
	ErrNotYours       = errors.New("nauarch: you do not hold that relic")
	ErrBound          = errors.New("nauarch: flagships and medals are bound to their captain")
	ErrNoCaptain      = errors.New("nauarch: no captain has enlisted at that address")
	ErrNotSkin        = errors.New("nauarch: only a skin can be flown")
	ErrCabinFull      = errors.New("nauarch: that captain's cabin is full")
	ErrInvalidHarbour = errors.New("nauarch: harbour purse must be a valid address")
	ErrNoHarbour      = errors.New("nauarch: the shop opens once the harbour purse is set")
)

type Skin struct {
	Name  string
	Title string
	Rank  int
	Price int64
	Sail  string
	Flag  string
	Hull  string
}

var Skins = []Skin{
	{"brine", "Brine", 0, 0, "#e8f3f2", "#3fb6c9", "#6b4a32"},
	{"coral", "Coral", 0, 0, "#f2a58e", "#ff6a3d", "#ffc2ae"},
	{"ghost", "Ghost", 0, 0, "#c9d6dc", "#f4f7f8", "#9fb0b8"},
	{"night-watch", "Night watch", 1, 0, "#2d4673", "#ffb347", "#9a6a48"},
	{"gilded", "Gilded", 2, 0, "#fff4d8", "#b3123f", "#f4d77a"},
	{"storm", "Storm", 3, 0, "#3e5566", "#7fe0d0", "#8aa0ad"},
	{"admiral", "Admiral", 4, 0, "#9b1636", "#ffcf5a", "#8a4630"},
	{"kraken", "Kraken", 0, 1_000_000, "#3b2a4d", "#9be15d", "#2c3d3a"},
	{"ember", "Ember", 0, 2_000_000, "#ffd2a1", "#ff3d2e", "#5a2216"},
	{"abyss", "Abyss", 0, 5_000_000, "#0f2a3d", "#56f0ff", "#0b1720"},
	{"season-gold", "Season gold", 0, -1, "#ffe9a8", "#d4a017", "#8a5a1a"},
	{"season-silver", "Season silver", 0, -1, "#eef2f5", "#9fb3c8", "#5c6b78"},
	{"season-bronze", "Season bronze", 0, -1, "#f3c9a0", "#b8733a", "#5a3a22"},
}

type MedalKind struct {
	Kind  string
	Title string
	Note  string
	Color string
}

var Medals = []MedalKind{
	{MedalBountyHunter, "Bounty hunter", "Sank the fleet of the Nauarch himself", "#c9a86a"},
	{MedalCleanWater, "Clean water", "Sank a fleet taking at most " + strconv.Itoa(CleanWaterHits) + " hits", "#3fb6c9"},
	{MedalSniper, "Sniper", "Sank a fleet with at least " + strconv.Itoa(SniperPercent) + "% of shots on target", "#ff6a3d"},
	{MedalDouser, "Lighthouse douser", "Sank the Nauarch's own fleet " + strconv.Itoa(DouserWins) + " times", "#ffd36b"},
	{MedalStreak, "Unbroken line", "Sank " + strconv.Itoa(StreakWins) + " fleets with no scored loss between", "#9be15d"},
	{MedalSmuggler, "Smuggler", "Found the smugglers' cove hidden in the fog", "#8a7cff"},
}

type Earned struct {
	Kind   string
	Battle int
	Minted bool
}

var (
	Relics     *grc721.Token
	relics     *grc721.PrivateLedger
	holdings   avl.Tree
	earned     avl.Tree
	skinClaims avl.Tree
	skinMinted avl.Tree
	harbour    address
)

func initRelics(cur realm) {
	Relics, relics = grc721.NewToken("Nauarch Relics", "RELIC", seqid.ID(1), cur)
}

func skinOf(name string) (Skin, bool) {
	for _, s := range Skins {
		if s.Name == name {
			return s, true
		}
	}
	return Skin{}, false
}

func medalOf(kind string) (MedalKind, bool) {
	for _, m := range Medals {
		if m.Kind == kind {
			return m, true
		}
	}
	return MedalKind{}, false
}

func holdKey(addr address, tid string) string { return addr.String() + "/" + tid }

func hold(addr address, tid string) { holdings.Set(holdKey(addr, tid), true) }

func release(addr address, tid string) { holdings.Remove(holdKey(addr, tid)) }

func mint(to address, tid string) {
	must(relics.Mint(to, grc721.TokenID(tid)))
	hold(to, tid)
}

func held(addr address) []string {
	out := []string{}
	prefix := addr.String() + "/"
	holdings.Iterate(prefix, addr.String()+"0", func(k string, _ any) bool {
		out = append(out, strings.TrimPrefix(k, prefix))
		return len(out) >= CabinMax
	})
	return out
}

func cabinSize(addr address) int {
	n := 0
	prefix := addr.String() + "/"
	holdings.Iterate(prefix, addr.String()+"0", func(_ string, _ any) bool {
		n++
		return n >= CabinMax
	})
	return n
}

func owns(addr address, tid string) bool {
	owner, err := Relics.OwnerOf(grc721.TokenID(tid))
	return err == nil && owner == addr
}

func flagshipID(addr address) string { return "flagship/" + addr.String() }

func medalID(addr address, kind string) string { return "medal/" + kind + "/" + addr.String() }

func skinName(tid string) string {
	parts := strings.Split(tid, "/")
	if len(parts) != 3 || parts[0] != "skin" {
		return ""
	}
	return parts[1]
}

func earnedKey(addr address, kind string) string { return addr.String() + "/" + kind }

func earn(addr address, kind string, battle int) {
	k := earnedKey(addr, kind)
	if earned.Has(k) {
		return
	}
	earned.Set(k, &Earned{Kind: kind, Battle: battle})
	chain.Emit("MedalEarned", "captain", addr.String(), "medal", kind, "battle", strconv.Itoa(battle))
}

func shotsBy(b *Battle, seat int) int {
	n := 0
	for _, m := range b.Sides[1-seat].Marks {
		if m != Unknown {
			n++
		}
	}
	return n
}

func decorate(b *Battle, c *Captain, seat int, won bool) {
	if c.Addr == nauarch {
		return
	}
	if !won {
		c.Streak = 0
		return
	}
	if b.Reason != FleetSunk {
		return
	}
	c.Streak++
	if b.VsNauarch && b.Tier == TopTier {
		c.NauarchWins++
		earn(c.Addr, MedalBountyHunter, b.ID)
		if c.NauarchWins >= DouserWins {
			earn(c.Addr, MedalDouser, b.ID)
		}
	}
	if b.Sides[seat].Hits <= CleanWaterHits {
		earn(c.Addr, MedalCleanWater, b.ID)
	}
	if shots := shotsBy(b, seat); shots > 0 && b.Sides[1-seat].Hits*100 >= shots*SniperPercent {
		earn(c.Addr, MedalSniper, b.ID)
	}
	if c.Streak >= StreakWins {
		earn(c.Addr, MedalStreak, b.ID)
	}
	hunt(b, c, seat)
}

func paid(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCall)
	}
	var total int64
	for _, coin := range unsafe.OriginSend() {
		if coin.Denom != "ugnot" {
			panic(ErrOnlyUgnot)
		}
		total += coin.Amount
	}
	return total
}

func ClaimSkin(cur realm, name string) string {
	s, ok := skinOf(name)
	if !ok {
		panic(ErrNoSkin)
	}
	if s.Price < 0 {
		panic(ErrSeasonOnly)
	}
	sent := paid(cur)
	addr := cur.Previous().Address()
	c := enlist(addr, now())
	claim := addr.String() + "/" + name
	if skinClaims.Has(claim) {
		panic(ErrSkinOwned)
	}
	switch {
	case s.Price == 0 && sent != 0:
		panic(ErrSkinFree)
	case s.Price > 0 && !harbour.IsValid():
		panic(ErrNoHarbour)
	case s.Price > 0 && sent != s.Price:
		panic(ErrSkinPrice)
	case rankOf(c.XP) < s.Rank:
		panic(ErrSkinRank)
	}
	serial := 1
	if n, ok := skinMinted.Get(name).(int); ok {
		serial = n + 1
	}
	skinMinted.Set(name, serial)
	skinClaims.Set(claim, true)
	tid := "skin/" + name + "/" + strconv.Itoa(serial)
	mint(addr, tid)
	if s.Price > 0 {
		toFund := s.Price * SkinFundPct / 100
		prizeFund += toFund
		bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bank.SendCoins(cur.Address(), harbour, chain.Coins{chain.NewCoin("ugnot", s.Price-toFund)})
	}
	chain.Emit("SkinClaimed", "captain", addr.String(), "skin", name, "token", tid, "paid", strconv.FormatInt(s.Price, 10))
	return tid
}

func ClaimFlagship(cur realm) string {
	addr := cur.Previous().Address()
	if _, ok := captainOf(addr); !ok {
		panic(ErrNoCaptain)
	}
	tid := flagshipID(addr)
	if owns(addr, tid) {
		panic(ErrFlagship)
	}
	mint(addr, tid)
	chain.Emit("FlagshipLaunched", "captain", addr.String(), "token", tid)
	return tid
}

func ClaimMedal(cur realm, kind string) string {
	addr := cur.Previous().Address()
	e, ok := earned.Get(earnedKey(addr, kind)).(*Earned)
	if !ok {
		panic(ErrNoMedal)
	}
	if e.Minted {
		panic(ErrMedalMinted)
	}
	e.Minted = true
	tid := medalID(addr, kind)
	mint(addr, tid)
	chain.Emit("MedalAwarded", "captain", addr.String(), "medal", kind, "token", tid)
	return tid
}

var coveFinders int

func CoveFinders() int {
	return coveFinders
}

func FindCove(cur realm) string {
	addr := cur.Previous().Address()
	enlist(addr, now())
	k := earnedKey(addr, MedalSmuggler)
	if earned.Has(k) {
		panic(ErrMedalMinted)
	}
	coveFinders++
	earned.Set(k, &Earned{Kind: MedalSmuggler, Minted: true})
	tid := medalID(addr, MedalSmuggler)
	mint(addr, tid)
	chain.Emit("CoveFound", "captain", addr.String(), "order", strconv.Itoa(coveFinders), "token", tid)
	return tid
}

func GiveRelic(cur realm, to address, tid string) {
	from := cur.Previous().Address()
	if skinName(tid) == "" {
		panic(ErrBound)
	}
	if !owns(from, tid) {
		panic(ErrNotYours)
	}
	if _, ok := captainOf(to); !ok {
		panic(ErrNoCaptain)
	}
	if cabinSize(to) >= CabinMax {
		panic(ErrCabinFull)
	}
	must(relics.TransferFrom(from, from, to, grc721.TokenID(tid)))
	release(from, tid)
	hold(to, tid)
	if c, ok := captainOf(from); ok && c.Skin == tid {
		c.Skin = ""
	}
}

func EquipSkin(cur realm, tid string) {
	addr := cur.Previous().Address()
	c, ok := captainOf(addr)
	if !ok {
		panic(ErrNoCaptain)
	}
	if tid != "" && skinName(tid) == "" {
		panic(ErrNotSkin)
	}
	if tid != "" && !owns(addr, tid) {
		panic(ErrNotYours)
	}
	c.Skin = tid
	chain.Emit("SkinEquipped", "captain", addr.String(), "token", tid)
}

func SetHarbour(cur realm, addr address) {
	admin.AssertOwnedBy(cur.Previous().Address())
	if !addr.IsValid() {
		panic(ErrInvalidHarbour)
	}
	harbour = addr
}

func equipped(c *Captain) string {
	if c.Skin == "" || !owns(c.Addr, c.Skin) {
		return ""
	}
	return skinName(c.Skin)
}

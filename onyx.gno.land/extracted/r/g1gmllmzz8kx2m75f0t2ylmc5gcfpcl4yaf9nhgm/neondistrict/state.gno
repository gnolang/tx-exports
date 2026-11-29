// Package neondistrict is a GTA-style on-chain city crime game for gno.land.
//
// Players run heists for NEON (a GRC20 token), steal or craft cars
// (GRC721 NFTs) that boost their odds, claim districts of a 6x6 city as
// turf that yields NEON over time, contest rival turf and team up in crews.
// Crimes raise a wanted level that decays with block time; a high wanted
// level makes jobs harder, slower, and can get you BUSTED.
//
// Everything is playable straight from gnoweb: Render() emits markdown with
// links that pre-fill the transaction for each action.
package neondistrict

import (
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/grc721/v0"

	nl "gno.land/p/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/neonlib"
)

const (
	// PkgPath is this realm's package path (used to build gnoweb links).
	PkgPath  = "gno.land/r/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/neondistrict"
	webPath  = "/r/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/neondistrict"
	deployer = address("g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm")

	StarterCash    int64 = 500
	CrewCost       int64 = 1000
	MaxCrewMembers       = 5
	MaxInvites           = 5
	MaxGarage            = 8
	MaxEvents            = 20
	TopSize              = 10
	BribeRate      int64 = 3 // NEON per wanted point removed
)

// District is one block of the city.
type District struct {
	ID          int
	Owner       address
	ClaimedAt   int64
	LastCollect int64
	Defense     int
}

// Player is a registered street racer / criminal.
type Player struct {
	Addr          address
	Name          string
	Heat          int
	HeatAt        int64
	CooldownUntil int64
	StealUntil    int64
	JailUntil     int64
	CrewID        int
	Rep           int64
	Wins          int
	Fails         int
	Car           string // equipped car token id, "" for none
	Turf          int
	Cars          []string // garage, len <= MaxGarage
	Invites       []int    // pending crew invites, len <= MaxInvites
	Joined        int64
}

// CarInfo is the on-chain metadata of a car NFT.
type CarInfo struct {
	ID     string
	Model  string
	Speed  int
	Armor  int
	Rarity string
}

// Crew is a small player group sharing turf.
type Crew struct {
	ID      int
	Name    string
	Tag     string
	Boss    address
	Members []address // len <= MaxCrewMembers
	Created int64
}

type event struct {
	T   int64
	Msg string
}

var (
	admin  address = deployer
	paused bool

	districts [nl.NumDistricts]*District
	players   = avl.NewTree() // address -> *Player
	crews     = avl.NewTree() // padded id -> *Crew
	carInfos  = avl.NewTree() // padded token id -> *CarInfo
	crewSeq   int
	carSeq    int
	nonce     uint64
	top       []address // leaderboard by rep, len <= TopSize
	events    []event   // ring of recent events, len <= MaxEvents

	// NEON is the in-game cash token (GRC20, 0 decimals). Testnet only, no value.
	NEON       *grc20.Token
	neonLedger *grc20.PrivateLedger

	// Cars is the GRC721 collection of stolen and crafted cars.
	Cars      *grc721.Token
	carLedger *grc721.PrivateLedger
)

func init(cur realm) {
	NEON, neonLedger = grc20.NewToken("Neon District Cash", "NEON", 0, 0, cur)
	Cars, carLedger = grc721.NewToken("Neon District Cars", "NDCAR", 0, cur)
	for i := 0; i < nl.NumDistricts; i++ {
		districts[i] = &District{ID: i}
	}
}

// ---------------------------------------------------------------------------
// internal helpers
// ---------------------------------------------------------------------------

func now() int64 { return time.Now().Unix() }

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func getPlayer(addr address) *Player {
	v := players.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Player)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 10 {
		return s
	}
	return s[:6] + ".." + s[len(s)-4:]
}

// ensurePlayer returns the caller's player, creating it (with starter cash) on first use.
func ensurePlayer(addr address) *Player {
	if p := getPlayer(addr); p != nil {
		return p
	}
	t := now()
	s := addr.String()
	p := &Player{Addr: addr, Name: "anon-" + s[len(s)-4:], HeatAt: t, Joined: t}
	players.Set(s, p)
	mustOK(neonLedger.Mint(addr, StarterCash))
	pushEvent(p.Name + " hit the streets")
	return p
}

func (p *Player) heatAt(t int64) int {
	return nl.DecayHeat(p.Heat, t-p.HeatAt)
}

func (p *Player) stars(t int64) int { return nl.Stars(p.heatAt(t)) }

func (p *Player) addHeat(t int64, n int) {
	p.Heat = nl.AddHeat(p.heatAt(t), n)
	p.HeatAt = t
}

func (p *Player) equipped() *CarInfo {
	if p.Car == "" {
		return nil
	}
	owner, err := carLedger.ReadToken().OwnerOf(grc721.TokenID(p.Car))
	if err != nil || owner != p.Addr {
		return nil
	}
	return getCar(p.Car)
}

func (p *Player) carStats() (int, int) {
	if c := p.equipped(); c != nil {
		return c.Speed, c.Armor
	}
	return 0, 0
}

func getCar(id string) *CarInfo {
	n, err := strconv.Atoi(id)
	if err != nil {
		return nil
	}
	v := carInfos.Get(pad(n))
	if v == nil {
		return nil
	}
	return v.(*CarInfo)
}

func getCrew(id int) *Crew {
	if id <= 0 {
		return nil
	}
	v := crews.Get(pad(id))
	if v == nil {
		return nil
	}
	return v.(*Crew)
}

// crewTurf counts districts held by the player's crew (or just the player).
func crewTurf(p *Player) int {
	c := getCrew(p.CrewID)
	if c == nil {
		return p.Turf
	}
	total := 0
	for _, m := range c.Members {
		if mp := getPlayer(m); mp != nil {
			total += mp.Turf
		}
	}
	return total
}

func crewRep(c *Crew) int64 {
	var total int64
	for _, m := range c.Members {
		if mp := getPlayer(m); mp != nil {
			total += mp.Rep
		}
	}
	return total
}

// friendly reports whether two addresses are the same player or crewmates.
func friendly(a, b address) bool {
	if a == b {
		return true
	}
	pa, pb := getPlayer(a), getPlayer(b)
	return pa != nil && pb != nil && pa.CrewID != 0 && pa.CrewID == pb.CrewID
}

func ownerCrew(owner address) int {
	if p := getPlayer(owner); p != nil {
		return p.CrewID
	}
	return 0
}

func pending(d *District, t int64) int64 {
	if d.Owner == "" {
		return 0
	}
	return nl.Yield(nl.Tier(d.ID), t-d.LastCollect)
}

func spend(addr address, amount int64, what string) {
	if amount <= 0 {
		return
	}
	if NEON.BalanceOf(addr) < amount {
		panic("not enough NEON for " + what + ": need " + strconv.FormatInt(amount, 10))
	}
	mustOK(neonLedger.Burn(addr, amount))
}

func pay(addr address, amount int64) {
	if amount > 0 {
		mustOK(neonLedger.Mint(addr, amount))
	}
}

func addRep(p *Player, n int64) {
	p.Rep += n
	updateTop(p.Addr)
}

// updateTop keeps a bounded, sorted leaderboard (insertion into <= TopSize entries).
func updateTop(addr address) {
	p := getPlayer(addr)
	if p == nil {
		return
	}
	next := make([]address, 0, TopSize+1)
	inserted := false
	for _, a := range top {
		if a == addr {
			continue
		}
		q := getPlayer(a)
		if !inserted && q != nil && p.Rep > q.Rep {
			next = append(next, addr)
			inserted = true
		}
		next = append(next, a)
	}
	if !inserted {
		next = append(next, addr)
	}
	if len(next) > TopSize {
		next = next[:TopSize]
	}
	top = next
}

func pushEvent(msg string) {
	events = append(events, event{T: now(), Msg: msg})
	if len(events) > MaxEvents {
		events = events[len(events)-MaxEvents:]
	}
}

func rng(caller address) *nl.Rand {
	nonce++
	t := time.Now()
	return nl.NewRand(nl.Seed(runtime.ChainID(), runtime.ChainHeight(), t.UnixNano(), caller.String(), nonce))
}

func mustOK(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func assertNotPaused() {
	if paused {
		panic("the city is in lockdown (game paused by admin)")
	}
}

func assertFree(p *Player, t int64) {
	if p.JailUntil > t {
		panic("you are in jail for another " + strconv.FormatInt(p.JailUntil-t, 10) + "s")
	}
}

func removeAddr(list []address, a address) []address {
	out := make([]address, 0, len(list))
	for _, x := range list {
		if x != a {
			out = append(out, x)
		}
	}
	return out
}

func removeStr(list []string, s string) []string {
	out := make([]string, 0, len(list))
	for _, x := range list {
		if x != s {
			out = append(out, x)
		}
	}
	return out
}

// Package tavernbrawl is an on-chain, turn-based PvP game for gno.land.
//
// Players mint one hero NFT (GRC721) with pseudo-random stats, then challenge
// other heroes. Fights are resolved deterministically on-chain and stored
// with their seed, so anyone can replay and verify them. Win/loss records and
// an Elo-style rating feed the leaderboard shown by Render.
package tavernbrawl

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
)

const (
	StartRating       = 1000
	ChallengeCooldown = 3 // blocks a hero must wait between its own challenges
	MaxNameLen        = 20
)

var classes = []string{"Warrior", "Rogue", "Mage", "Brewer"}

// State. Package-level variables of a realm are persisted automatically at the
// end of every transaction.
var (
	nft    *grc721.Token
	ledger *grc721.PrivateLedger

	heroes  avl.Tree // padID(heroID) -> *Hero
	byOwner avl.Tree // owner address string -> heroID (int)
	battles avl.Tree // padID(battleID) -> *Battle

	heroCount   int
	battleCount int

	// realmPath is this realm's path without the chain domain, e.g.
	// "/r/tavern/tavernbrawl"; used to build gnoweb links like ".../tavernbrawl:hero/1".
	realmPath string
)

// init runs once, when the package is deployed. NewToken requires the
// realm's own `cur`, which init receives because it is declared init(cur realm).
func init(cur realm) {
	nft, ledger = grc721.NewToken("Tavern Brawl Heroes", "BRAWL", 0, cur)
	realmPath = strings.TrimPrefix(cur.PkgPath(), runtime.ChainDomain())
}

// MintHero mints the caller's hero NFT. One hero per address.
// name: 1-20 chars of letters, digits, space, '-' or '_'.
//
// Callable as a transaction:
//
//	gnokey maketx call -pkgpath <realm> -func MintHero -args "Grimbold" ...
func MintHero(cur realm, name string) int {
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("invalid caller")
	}
	if byOwner.Has(caller.String()) {
		panic("you already own a hero")
	}
	if !validName(name) {
		panic("invalid name: use 1-20 letters, digits, spaces, '-' or '_'")
	}

	heroCount++
	id := heroCount

	rng := newRNG(nextSeed(caller, "mint:"+name))
	h := &Hero{
		ID:    id,
		Name:  name,
		Class: classes[rng.IntN(len(classes))],
		Owner: caller,
		Stats: Stats{
			HP:      80 + rng.IntN(41), // 80..120
			Attack:  10 + rng.IntN(11), // 10..20
			Defense: 5 + rng.IntN(11),  // 5..15
			Speed:   1 + rng.IntN(10),  // 1..10
		},
		Rating:    StartRating,
		MintedAt:  runtime.ChainHeight(),
		LastFight: -ChallengeCooldown,
	}

	if err := ledger.Mint(caller, grc721.TokenID(strconv.Itoa(id))); err != nil {
		panic(err.Error())
	}
	heroes.Set(padID(id), h)
	byOwner.Set(caller.String(), id)

	chain.Emit("HeroMinted", "id", strconv.Itoa(id), "owner", caller.String(), "name", name)
	return id
}

// Challenge makes the caller's hero fight the hero with ID opponentID.
// Returns the new battle ID. The result (all rounds) is stored on-chain.
func Challenge(cur realm, opponentID int) int {
	caller := cur.Previous().Address()
	mine := heroOf(caller)
	if mine == nil {
		panic("mint a hero first")
	}
	opp := getHero(opponentID)
	if opp == nil {
		panic("opponent hero not found")
	}
	if opp.ID == mine.ID || opp.Owner == caller {
		panic("you cannot fight yourself")
	}
	// Ownership source of truth is the GRC721 ledger.
	if owner, err := nft.OwnerOf(grc721.TokenID(strconv.Itoa(mine.ID))); err != nil || owner != caller {
		panic("you do not own your hero NFT")
	}
	now := runtime.ChainHeight()
	if now-mine.LastFight < ChallengeCooldown {
		panic("your hero is catching their breath, wait a few blocks")
	}

	battleCount++
	seed := nextSeed(caller, "battle:"+strconv.Itoa(battleCount))
	rounds, w := Simulate(mine.Stats, opp.Stats, seed)

	winner, loser := mine, opp
	if w == 1 {
		winner, loser = opp, mine
	}
	delta := ratingDelta(winner.Rating, loser.Rating)
	winner.Wins++
	winner.Rating += delta
	loser.Losses++
	loser.Rating -= delta
	mine.LastFight = now

	b := &Battle{
		ID:           battleCount,
		Height:       now,
		Seed:         seed,
		ChallengerID: mine.ID,
		DefenderID:   opp.ID,
		Snapshot:     [2]Stats{mine.Stats, opp.Stats},
		Rounds:       rounds,
		WinnerID:     winner.ID,
		RatingDelta:  delta,
	}
	battles.Set(padID(b.ID), b)

	chain.Emit("BattleResolved",
		"id", strconv.Itoa(b.ID),
		"challenger", strconv.Itoa(mine.ID),
		"defender", strconv.Itoa(opp.ID),
		"winner", strconv.Itoa(winner.ID),
	)
	return b.ID
}

// --- Read-only helpers (non-crossing: usable from other realms / Render) ---

// NFT exposes the hero collection as a read-only GRC721 teller.
func NFT() grc721.Teller { return nft.ReadonlyTeller() }

// HeroCount returns the number of minted heroes.
func HeroCount() int { return heroCount }

// BattleCount returns the number of resolved battles.
func BattleCount() int { return battleCount }

// HeroIDOf returns the hero ID owned by addr, or 0 if none.
func HeroIDOf(addr address) int {
	v := byOwner.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int)
}

// VerifyBattle re-runs a stored battle from its seed and stat snapshots and
// reports whether the replay matches the recorded winner and rounds.
func VerifyBattle(id int) bool {
	b := getBattle(id)
	if b == nil {
		return false
	}
	rounds, w := Simulate(b.Snapshot[0], b.Snapshot[1], b.Seed)
	winnerID := b.ChallengerID
	if w == 1 {
		winnerID = b.DefenderID
	}
	if winnerID != b.WinnerID || len(rounds) != len(b.Rounds) {
		return false
	}
	for i := range rounds {
		if rounds[i] != b.Rounds[i] {
			return false
		}
	}
	return true
}

// --- internal ---

func getHero(id int) *Hero {
	v := heroes.Get(padID(id))
	if v == nil {
		return nil
	}
	return v.(*Hero)
}

func heroOf(addr address) *Hero {
	id := HeroIDOf(addr)
	if id == 0 {
		return nil
	}
	return getHero(id)
}

func getBattle(id int) *Battle {
	v := battles.Get(padID(id))
	if v == nil {
		return nil
	}
	return v.(*Battle)
}

// padID zero-pads IDs so avl.Tree's lexical order equals numeric order.
func padID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func validName(name string) bool {
	if len(name) == 0 || len(name) > MaxNameLen {
		return false
	}
	if name[0] == ' ' || name[len(name)-1] == ' ' {
		return false
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == ' ' || c == '-' || c == '_'
		if !ok {
			return false
		}
	}
	return true
}

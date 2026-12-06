// Package tactics is Tavern Tactics: an auto-battler where squads of five tavern
// gnomes fight on-chain. Every battle is decided by deterministic code in this realm,
// stored as just its inputs, and replayed as an animated SVG straight from gnoweb.
package tactics

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"math"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Player is a ladder entry: a wallet's squad, or one of the house squads.
type Player struct {
	ID      string // wallet address, or "house/<slug>" for house squads
	Name    string
	Squad   []int
	Elo     int
	Wins    int
	Losses  int
	House   bool
	Battles []int // battle IDs, newest last
}

// Battle is stored as its inputs only. Fight() replays it deterministically.
type Battle struct {
	ID        int
	A, B      string // player IDs: challenger (left) and defender (right)
	NameA     string
	NameB     string
	SquadA    []int
	SquadB    []int
	Seed      string
	Height    int64
	Winner    int // 0 = challenger, 1 = defender
	Rounds    int
	EloBefore [2]int
	EloDelta  [2]int
}

const (
	startElo        = 1000
	eloK            = 32
	cooldownBlocks  = 30 // the same challenger cannot hit the same opponent more often
	maxNameLen      = 24
	recentBattles   = 10
	leaderboardSize = 15
)

var (
	players   = avl.NewTree() // ID -> *Player
	battles   []*Battle
	lastFight = avl.NewTree() // "challenger|opponent" -> int64 block height
)

// House squads are always available, so a newcomer can fight right away.
func init() {
	house := []struct{ slug, name, squad string }{
		{"cellar-rats", "The Cellar Rats", "pickpocket,brawler,pickpocket,dartsman,brewer"},
		{"iron-kegs", "The Iron Kegs", "bouncer,bouncer,brewer,brewer,dartsman"},
		{"merry-minstrels", "The Merry Minstrels", "brawler,brawler,bard,bard,dartsman"},
		{"night-shift", "The Night Shift", "bouncer,brawler,dartsman,bard,brewer"},
	}
	for _, h := range house {
		sq, err := parseSquad(h.squad)
		if err != "" {
			panic("bad house squad " + h.slug + ": " + err)
		}
		id := "house/" + h.slug
		players.Set(id, &Player{ID: id, Name: h.name, Squad: sq, Elo: startElo, House: true})
	}
}

// SetSquad registers or updates your squad. List five gnomes, front first,
// e.g. "bouncer, brawler, dartsman, brewer, bard". Classes: bouncer, brawler,
// dartsman, brewer, bard, pickpocket (at most two of each).
func SetSquad(_ realm, name, squad string) {
	caller := unsafe.PreviousRealm().Address()
	name = strings.TrimSpace(name)
	if name == "" {
		panic("give your squad a name")
	}
	if len([]rune(name)) > maxNameLen {
		panic("squad name too long (max 24 characters)")
	}
	if strings.ContainsAny(name, "<>[]()`|\\\n\r") {
		panic("squad name has characters that are not allowed")
	}
	sq, err := parseSquad(squad)
	if err != "" {
		panic(err)
	}
	id := caller.String()
	if v := players.Get(id); v != nil {
		p := v.(*Player)
		p.Name = name
		p.Squad = sq
		return
	}
	players.Set(id, &Player{ID: id, Name: name, Squad: sq, Elo: startElo})
}

// Challenge fights your squad against an opponent: a wallet address with a squad,
// or a house squad such as "house/cellar-rats". Returns the battle ID.
func Challenge(_ realm, opponent string) int {
	caller := unsafe.PreviousRealm().Address().String()
	me := getPlayer(caller)
	if me == nil {
		panic("set your squad first (SetSquad)")
	}
	opponent = strings.TrimSpace(opponent)
	if opponent == caller {
		panic("you cannot challenge yourself")
	}
	them := getPlayer(opponent)
	if them == nil {
		panic("no squad found for " + opponent)
	}
	h := runtime.ChainHeight()
	pairKey := caller + "|" + opponent
	if v := lastFight.Get(pairKey); v != nil {
		if since := h - v.(int64); since < cooldownBlocks {
			panic("your gnomes need a breather: challenge this opponent again in " + strconv.Itoa(int(cooldownBlocks-since)) + " blocks")
		}
	}
	lastFight.Set(pairKey, h)

	id := len(battles) + 1
	seed := strconv.Itoa(id) + "|" + strconv.FormatInt(h, 10) + "|" + squadString(me.Squad) + "|" + squadString(them.Squad)
	res := Fight(me.Squad, them.Squad, []byte(seed))

	b := &Battle{
		ID: id, A: me.ID, B: them.ID, NameA: me.Name, NameB: them.Name,
		SquadA: append([]int{}, me.Squad...), SquadB: append([]int{}, them.Squad...),
		Seed: seed, Height: h, Winner: res.Winner, Rounds: res.Rounds,
		EloBefore: [2]int{me.Elo, them.Elo},
	}
	da, db := eloDelta(me.Elo, them.Elo, res.Winner == 0)
	b.EloDelta = [2]int{da, db}
	me.Elo += da
	them.Elo += db
	if res.Winner == 0 {
		me.Wins++
		them.Losses++
	} else {
		me.Losses++
		them.Wins++
	}
	me.Battles = append(me.Battles, id)
	them.Battles = append(them.Battles, id)
	battles = append(battles, b)
	return id
}

func getPlayer(id string) *Player {
	if v := players.Get(id); v != nil {
		return v.(*Player)
	}
	return nil
}

// eloDelta returns the rating change for challenger and defender.
func eloDelta(ra, rb int, aWon bool) (int, int) {
	expA := 1 / (1 + math.Pow(10, float64(rb-ra)/400))
	score := 0.0
	if aWon {
		score = 1
	}
	d := int(math.Round(eloK * (score - expA)))
	if d == 0 {
		if aWon {
			d = 1
		} else {
			d = -1
		}
	}
	return d, -d
}

// replay recomputes a stored battle's full result.
func replay(b *Battle) Result {
	return Fight(b.SquadA, b.SquadB, []byte(b.Seed))
}

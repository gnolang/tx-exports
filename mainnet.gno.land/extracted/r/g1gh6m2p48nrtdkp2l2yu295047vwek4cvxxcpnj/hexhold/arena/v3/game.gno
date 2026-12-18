package arena

import (
	"crypto/sha256"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/bot/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
)

const (
	you     = 1 // the person is player 1; house bots are 2 and up
	bots    = 3
	turns   = 12
	maxSeed = 24
)

// config is the arena map: small, so armies meet in the first turns, and no
// newcomer shield, since everyone starts together.
var config = engine.Config{Radius: 4, MaxPlayers: 1 + bots, FreeHexes: 12, Upkeep: 32}

var (
	rules   = engine.NewRuleset()
	loadout = [engine.NumClasses]int{0, 1, 2}
)

// game is a battle rebuilt from its inputs: a seed and the person's orders
// for each turn so far. Bots decide each turn from the same world the person
// saw, so nobody moves with more knowledge than the other.
type game struct {
	seed   string
	moves  []string // the person's orders, one entry per turn
	world  *engine.World
	before *engine.World  // the world before the last turn, nil before turn 1
	events []engine.Event // of the last turn
}

// newGame draws the map for a seed and seats everyone.
func newGame(seed string) (*game, error) {
	if !validSeed(seed) {
		return nil, errors.New("a seed is 1 to " + strconv.Itoa(maxSeed) + " lowercase letters, digits or dashes")
	}
	cfg := config
	cfg.Seed = []byte("hexhold arena\x00" + seed)
	w, err := engine.New(cfg, rules)
	if err != nil {
		return nil, err
	}
	for p := 0; p <= bots; p++ {
		if _, err := w.AddPlayer(loadout); err != nil {
			return nil, err
		}
	}
	return &game{seed: seed, world: w}, nil
}

// replay plays a whole history.
func replay(seed string, moves []string) (*game, error) {
	g, err := newGame(seed)
	if err != nil {
		return nil, err
	}
	for _, m := range moves {
		if err := g.step(m); err != nil {
			return nil, err
		}
	}
	return g, nil
}

// step plays the next turn with the person's orders.
func (g *game) step(orders string) error {
	t := len(g.moves) + 1
	if g.over() {
		return errors.New("the battle ended before turn " + strconv.Itoa(t))
	}
	mine, err := engine.ParseOrders(orders)
	if err != nil {
		return errors.New("the orders for turn " + strconv.Itoa(t) + " cannot be read") // never quote them back
	}
	turn := engine.Turn{Epoch: t, Seed: turnSeed(g.seed, t)}
	if len(mine) > 0 {
		turn.Orders = append(turn.Orders, engine.PlayerOrders{Player: you, Orders: mine})
	}
	for p := you + 1; p <= 1+bots; p++ {
		if theirs := bot.Orders(g.world, p, bot.Styles(p)); len(theirs) > 0 {
			turn.Orders = append(turn.Orders, engine.PlayerOrders{Player: p, Orders: theirs})
		}
	}
	g.before, _ = engine.Load(g.world.Bytes(), rules)
	events, err := g.world.Resolve(turn)
	if err != nil {
		return err
	}
	g.events = events
	g.moves = append(g.moves, engine.FormatOrders(mine))
	return nil
}

// suggest is what a bot would order in the person's place.
func (g *game) suggest() string {
	return engine.FormatOrders(bot.Orders(g.world, you, bot.Styles(you)))
}

// over reports whether the battle has ended: all turns played, the person
// beaten, or every bot beaten.
func (g *game) over() bool {
	if len(g.moves) >= turns || g.world.Player(you).Tiles == 0 {
		return true
	}
	for p := you + 1; p <= 1+bots; p++ {
		if g.world.Player(p).Tiles > 0 {
			return false
		}
	}
	return true
}

// rank is the person's place by score, 1 to 1+bots. A tie goes to the person.
func (g *game) rank() int {
	r := 1
	mine := g.world.Player(you).Score
	for p := you + 1; p <= 1+bots; p++ {
		if g.world.Player(p).Score > mine {
			r++
		}
	}
	return r
}

// path is the game's address in the arena's pages.
func (g *game) path() string {
	if len(g.moves) == 0 {
		return "play/" + g.seed
	}
	return "play/" + g.seed + "/" + joinMoves(g.moves)
}

// Moves are written in a path as one entry per turn, separated by "_", with
// "-" for a turn without orders.
func joinMoves(moves []string) string {
	out := make([]string, len(moves))
	for i, m := range moves {
		out[i] = m
		if m == "" {
			out[i] = "-"
		}
	}
	return strings.Join(out, "_")
}

func splitMoves(s string) []string {
	if s == "" {
		return nil
	}
	moves := strings.Split(s, "_")
	for i, m := range moves {
		if m == "-" {
			moves[i] = ""
		}
	}
	return moves
}

// turnSeed is the luck of one turn. The arena is a puzzle: anyone can work out
// every turn in advance, which is why the season world hides its orders and
// this mode does not need to.
func turnSeed(seed string, t int) []byte {
	sum := sha256.Sum256([]byte("hexhold arena\x00" + seed + "\x00" + strconv.Itoa(t)))
	return sum[:]
}

func validSeed(seed string) bool {
	if len(seed) < 1 || len(seed) > maxSeed {
		return false
	}
	for _, c := range seed {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}

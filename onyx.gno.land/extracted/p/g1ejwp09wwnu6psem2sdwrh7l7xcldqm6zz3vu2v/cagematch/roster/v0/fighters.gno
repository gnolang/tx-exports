// Package roster is the versioned fighter set for Cage Match. v0 ships
// three house fighters. Community fighters join in later versions: Gno
// realms cannot call code by path or persist function values, so new
// fighters enter through a new roster package version.
package roster

import (
	"gno.land/p/g1ejwp09wwnu6psem2sdwrh7l7xcldqm6zz3vu2v/cagematch/engine"
)

func toward(a, b engine.Pos) engine.Dir {
	dx, dy := b.X-a.X, b.Y-a.Y
	if abs(dx) >= abs(dy) {
		if dx > 0 {
			return engine.East
		}
		return engine.West
	}
	if dy > 0 {
		return engine.South
	}
	return engine.North
}

func away(a, b engine.Pos) engine.Dir {
	d := toward(a, b)
	switch d {
	case engine.North:
		return engine.South
	case engine.South:
		return engine.North
	case engine.East:
		return engine.West
	default:
		return engine.East
	}
}

func adjacent(a, b engine.Pos) bool {
	return abs(a.X-b.X)+abs(a.Y-b.Y) == 1
}

func abs(x int) int {
	if x < 0 {
		return -x
	}
	return x
}

// Brawler walks straight at the enemy and swings.
type Brawler struct{}

func (Brawler) Name() string { return "Brawler" }
func (Brawler) Step(v engine.View) engine.Action {
	if adjacent(v.Self.P, v.Enemy.P) {
		return engine.Action{Kind: engine.Attack, Dir: toward(v.Self.P, v.Enemy.P)}
	}
	return engine.Action{Kind: engine.Move, Dir: toward(v.Self.P, v.Enemy.P)}
}

// Fencer charges on approach, then delivers one heavy poke. It backs off
// while recharging when the enemy is charged.
type Fencer struct{}

func (Fencer) Name() string { return "Fencer" }
func (Fencer) Step(v engine.View) engine.Action {
	if adjacent(v.Self.P, v.Enemy.P) {
		if v.Self.Charged {
			return engine.Action{Kind: engine.Attack, Dir: toward(v.Self.P, v.Enemy.P)}
		}
		if v.Enemy.Charged {
			return engine.Action{Kind: engine.Defend}
		}
		return engine.Action{Kind: engine.Charge}
	}
	if v.Self.Charged {
		return engine.Action{Kind: engine.Move, Dir: toward(v.Self.P, v.Enemy.P)}
	}
	if v.Round%2 == 0 {
		return engine.Action{Kind: engine.Charge}
	}
	return engine.Action{Kind: engine.Move, Dir: toward(v.Self.P, v.Enemy.P)}
}

// Zigzag weaves toward the enemy on a staggered line and counterpunches:
// it defends when the enemy is charged, attacks when adjacent.
type Zigzag struct{}

func (Zigzag) Name() string { return "Zigzag" }
func (Zigzag) Step(v engine.View) engine.Action {
	if v.Enemy.Charged && adjacent(v.Self.P, v.Enemy.P) {
		return engine.Action{Kind: engine.Defend}
	}
	if adjacent(v.Self.P, v.Enemy.P) {
		return engine.Action{Kind: engine.Attack, Dir: toward(v.Self.P, v.Enemy.P)}
	}
	// weave: every third round, step sideways instead of closing in
	if v.Round%3 == 0 {
		if v.Self.P.Y < engine.GridSize/2 {
			return engine.Action{Kind: engine.Move, Dir: engine.South}
		}
		return engine.Action{Kind: engine.Move, Dir: engine.North}
	}
	return engine.Action{Kind: engine.Move, Dir: toward(v.Self.P, v.Enemy.P)}
}

// All returns the v0 roster in stable order.
func All() []engine.Fighter {
	return []engine.Fighter{Brawler{}, Fencer{}, Zigzag{}}
}

// ByName finds a fighter by exact name.
func ByName(name string) (engine.Fighter, bool) {
	for _, f := range All() {
		if f.Name() == name {
			return f, true
		}
	}
	return nil, false
}

// Names lists the roster.
func Names() []string {
	out := []string{}
	for _, f := range All() {
		out = append(out, f.Name())
	}
	return out
}

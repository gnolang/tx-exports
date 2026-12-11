// Package badges holds detective badges and clearance levels.
//
// Only the casefile realm can award a badge, and badges checks that itself:
// it asks the chain who is calling. A wallet, or any other realm, is refused.
package badges

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Detective is one player's record.
type Detective struct {
	Addr   address
	Solved int
	Cases  []string
}

var (
	detectives avl.Tree // address string -> *Detective
	awarded    int
)

// Clearance levels unlock harder cases.
const (
	LevelVisitor   = 1 // anyone
	LevelAnalyst   = 2 // 1 solved case
	LevelInspector = 3 // 3 solved cases
)

// Award gives a badge for a solved case. Only casefile may call it.
func Award(cur realm, player address, caseID string) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	prev := cur.Previous()
	if prev.PkgPath() != sibling(cur.PkgPath(), "casefile") {
		panic("badges: only the case office awards badges; caller " + prev.String())
	}
	d := get(player)
	for _, c := range d.Cases {
		if c == caseID {
			return // already awarded
		}
	}
	d.Solved++
	d.Cases = append(d.Cases, caseID)
	detectives.Set(player.String(), d)
	awarded++
	chain.Emit("BadgeAwarded", "player", player.String(), "case", caseID, "solved", strconv.Itoa(d.Solved))
}

// Solved returns how many cases a player has solved.
func Solved(player address) int {
	if v := detectives.Get(player.String()); v != nil {
		return v.(*Detective).Solved
	}
	return 0
}

// Clearance returns a player's clearance level.
func Clearance(player address) int {
	return LevelFor(Solved(player))
}

// LevelFor maps a solved-case count to a clearance level.
func LevelFor(solved int) int {
	switch {
	case solved >= 3:
		return LevelInspector
	case solved >= 1:
		return LevelAnalyst
	default:
		return LevelVisitor
	}
}

// LevelName returns the display name of a level.
func LevelName(level int) string {
	switch level {
	case LevelInspector:
		return "Inspector"
	case LevelAnalyst:
		return "Analyst"
	default:
		return "Visitor"
	}
}

// Render shows the detective leaderboard.
func Render(path string) string {
	var list []*Detective
	detectives.Iterate("", "", func(_ string, v any) bool {
		list = append(list, v.(*Detective))
		return false
	})
	// insertion sort, most solved first (stable: earlier detectives keep their place on ties)
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && list[j].Solved > list[j-1].Solved; j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}

	var b strings.Builder
	b.WriteString("# Detective Badges\n\n")
	b.WriteString("Badges awarded: " + strconv.Itoa(awarded) + "\n\n")
	b.WriteString("Clearance: Visitor (start), Analyst (1 solved), Inspector (3 solved). ")
	b.WriteString("Only the case office realm can award a badge. This realm checks the caller itself.\n\n")
	if len(list) == 0 {
		b.WriteString("No badges yet. Be the first detective on the board.\n")
		return b.String()
	}
	b.WriteString("| Rank | Detective | Solved | Clearance |\n|---|---|---|---|\n")
	for i, d := range list {
		if i == 25 {
			break
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | `" + d.Addr.String() + "` | " + strconv.Itoa(d.Solved) +
			" | " + LevelName(LevelFor(d.Solved)) + " |\n")
	}
	return b.String()
}

func get(player address) *Detective {
	if v := detectives.Get(player.String()); v != nil {
		return v.(*Detective)
	}
	return &Detective{Addr: player}
}

func sibling(self, name string) string {
	i := strings.LastIndex(self, "/")
	return self[:i+1] + name
}

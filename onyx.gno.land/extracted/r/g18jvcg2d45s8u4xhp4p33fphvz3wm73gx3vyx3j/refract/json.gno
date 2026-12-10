package refract

import (
	"strconv"
	"strings"
)

// Read-only JSON views for clients. Names only ever contain safe characters
// (see validName), and levels and addresses are plain ASCII, so quoting is enough.

func q(s string) string { return strconv.Quote(s) }

func puzzleJSON(p *Puzzle) string {
	return "{\"id\":" + strconv.Itoa(p.ID) +
		",\"name\":" + q(p.Name) +
		",\"creator\":" + q(p.Creator.String()) +
		",\"level\":" + q(p.Level) +
		",\"par\":" + strconv.Itoa(p.Par) +
		",\"record\":" + strconv.Itoa(p.Record) +
		",\"holder\":" + q(p.Holder.String()) +
		",\"solvers\":" + strconv.Itoa(p.Solvers) +
		",\"attempts\":" + strconv.Itoa(p.Attempts) +
		",\"height\":" + strconv.FormatInt(p.Height, 10) +
		",\"hidden\":" + strconv.FormatBool(p.Hidden) + "}"
}

// PuzzleJSON returns one puzzle as JSON.
func PuzzleJSON(id int) string {
	p, err := getPuzzle(id)
	if err != nil {
		return "null"
	}
	return puzzleJSON(p)
}

// PuzzlesJSON returns up to limit visible puzzles starting after offset, as a JSON array.
func PuzzlesJSON(offset, limit int) string {
	if limit <= 0 || limit > 100 {
		limit = 100
	}
	parts := []string{}
	for i := offset; i < len(puzzles) && len(parts) < limit; i++ {
		if i < 0 || puzzles[i].Hidden {
			continue
		}
		parts = append(parts, puzzleJSON(puzzles[i]))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// SolvesJSON lists the results on one puzzle, best first.
func SolvesJSON(id int) string {
	p, err := getPuzzle(id)
	if err != nil {
		return "[]"
	}
	parts := []string{}
	for _, s := range sortedSolves(p, 50) {
		parts = append(parts, "{\"player\":"+q(s.Player.String())+",\"cost\":"+strconv.Itoa(s.Cost)+",\"stars\":"+strconv.Itoa(s.Stars)+",\"height\":"+strconv.FormatInt(s.Height, 10)+"}")
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func playerJSON(p *Player) string {
	return "{\"addr\":" + q(p.Addr.String()) +
		",\"stars\":" + strconv.Itoa(p.Stars) +
		",\"solved\":" + strconv.Itoa(p.Solved) +
		",\"records\":" + strconv.Itoa(p.Records) +
		",\"created\":" + strconv.Itoa(p.Created) +
		",\"fans\":" + strconv.Itoa(p.Fans) + "}"
}

// LeaderboardJSON returns the top n players by stars.
func LeaderboardJSON(n int) string {
	parts := []string{}
	for _, p := range topPlayers(n) {
		parts = append(parts, playerJSON(p))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// PlayerJSON returns one player's totals and the stars earned per puzzle.
func PlayerJSON(addr string) string {
	v := players.Get(addr)
	if v == nil {
		return "null"
	}
	p := v.(*Player)
	best := []string{}
	for _, pz := range puzzles {
		if s := pz.solves.Get(addr); s != nil {
			sv := s.(*Solve)
			best = append(best, "\""+strconv.Itoa(pz.ID)+"\":["+strconv.Itoa(sv.Cost)+","+strconv.Itoa(sv.Stars)+"]")
		}
	}
	j := playerJSON(p)
	return j[:len(j)-1] + ",\"best\":{" + strings.Join(best, ",") + "}}"
}

// StateJSON is everything the home screen needs in one query.
func StateJSON() string {
	return "{\"count\":" + strconv.Itoa(len(puzzles)) +
		",\"daily\":" + strconv.Itoa(dailyID()) +
		",\"players\":" + strconv.Itoa(solverCount()) +
		",\"puzzles\":" + PuzzlesJSON(0, 100) +
		",\"leaders\":" + LeaderboardJSON(10) + "}"
}

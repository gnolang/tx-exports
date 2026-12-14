// Package mochi_maze is Mochi Maze: a fully on-chain grid maze game
// for Gno.land. Every move is a transaction; the maze, the yarn balls,
// the locked exit and the leaderboard all live in realm state.
//
// How to play:
//  1. Start() begins (or restarts) your run at the entrance.
//  2. Move("up" | "down" | "left" | "right") steps one tile.
//     Walls block you (the call panics, costing nothing but the tx).
//  3. Collect both yarn balls (Y) — the exit (E) stays locked until
//     you carry all the yarn.
//  4. Reach the exit in as few steps as possible. Your best finished
//     run is recorded on the leaderboard.
package mochimaze2

import (
	"strconv"
	"strings"
)

// The maze. '#' wall, '.' floor, 'S' start, 'Y' yarn, 'E' exit.
// Hand-designed and machine-verified solvable; the exit route forces
// a detour to both yarn balls.
var layout = [9]string{
	"#########",
	"#S..#...#",
	"#.##.#Y.#",
	"#....#..#",
	"#.####.##",
	"#Y......#",
	"#.##.#..#",
	"#....#.E#",
	"#########",
}

const (
	width     = 9
	height    = 9
	yarnTotal = 2
)

type run struct {
	x, y     int
	steps    int
	yarn     int
	gotYarn  [yarnTotal]bool
	finished bool
}

var (
	runs    = map[address]*run{}
	best    = map[address]int{} // fewest steps to finish, 0 = never
	players []address           // first-seen order, for the leaderboard
	finishes int
)

// Start begins a fresh run for the caller and returns the board.
func Start(cur realm) string {
	caller := callerOf(cur)
	if _, seen := runs[caller]; !seen {
		players = append(players, caller)
	}
	runs[caller] = &run{x: 1, y: 1}
	return board(caller)
}

// Move steps one tile in the given direction and returns the board.
// It panics on an unknown direction, a wall, or a locked exit.
func Move(cur realm, dir string) string {
	caller := callerOf(cur)
	r, ok := runs[caller]
	if !ok {
		panic("no run yet: call Start first")
	}
	if r.finished {
		panic("run already finished: call Start to play again")
	}
	dx, dy := 0, 0
	switch strings.ToLower(dir) {
	case "up", "north", "w":
		dy = -1
	case "down", "south", "s":
		dy = 1
	case "left", "west", "a":
		dx = -1
	case "right", "east", "d":
		dx = 1
	default:
		panic("unknown direction: use up/down/left/right")
	}
	nx, ny := r.x+dx, r.y+dy
	tile := tileAt(nx, ny)
	if tile == '#' {
		panic("a hedge wall blocks that way")
	}
	if tile == 'E' && r.yarn < yarnTotal {
		panic("the exit gate is locked: collect both yarn balls first")
	}
	r.x, r.y = nx, ny
	r.steps++
	if tile == 'Y' {
		idx := yarnIndex(nx, ny)
		if idx >= 0 && !r.gotYarn[idx] {
			r.gotYarn[idx] = true
			r.yarn++
		}
	}
	if tile == 'E' {
		r.finished = true
		finishes++
		if best[caller] == 0 || r.steps < best[caller] {
			best[caller] = r.steps
		}
	}
	return board(caller)
}

// Status reports one player's run as a short line.
func Status(player address) string {
	r, ok := runs[player]
	if !ok {
		return player.String() + " has not started a run yet."
	}
	state := "exploring"
	if r.finished {
		state = "finished"
	}
	return player.String() + " is " + state + " at (" + strconv.Itoa(r.x) + "," +
		strconv.Itoa(r.y) + "), steps " + strconv.Itoa(r.steps) +
		", yarn " + strconv.Itoa(r.yarn) + "/" + strconv.Itoa(yarnTotal) +
		", best " + bestText(player) + "."
}

// Render is the realm's home page: rules, the maze, and the leaderboard.
func Render(path string) string {
	out := "# Mochi Maze\n\n"
	out += "A tiny cat, two lost yarn balls, and one locked garden gate — " +
		"a maze that lives entirely on-chain. Every step you take is a " +
		"transaction, and the leaderboard remembers your fewest steps.\n\n"
	out += "## How to play\n\n"
	out += "1. Call `Start` to begin at the entrance (`S`).\n"
	out += "2. Call `Move` with `up`, `down`, `left` or `right` to step one tile. Hedge walls (`#`) block you.\n"
	out += "3. Pick up both yarn balls (`Y`). The exit (`E`) stays locked until you carry all the yarn.\n"
	out += "4. Finish in as few steps as you can — the optimal route is a well-kept secret.\n\n"
	out += "## The garden\n\n```\n" + strings.Join(layout[:], "\n") + "\n```\n\n"
	out += "## Leaderboard (fewest steps)\n\n"
	leaders := leaderboard()
	if len(leaders) == 0 {
		out += "No finished runs yet. Be the first cat through the gate.\n"
	} else {
		for i, p := range leaders {
			out += strconv.Itoa(i+1) + ". `" + p.String() + "` — " +
				strconv.Itoa(best[p]) + " steps\n"
		}
	}
	out += "\nPlayers: " + strconv.Itoa(len(players)) +
		" · Finished runs: " + strconv.Itoa(finishes) + "\n"
	return out
}

func callerOf(cur realm) address {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	return cur.Previous().Address()
}

func tileAt(x, y int) byte {
	if x < 0 || x >= width || y < 0 || y >= height {
		return '#'
	}
	return layout[y][x]
}

// yarnIndex maps a yarn tile to its slot, scanning the layout so the
// code stays correct if the maze is ever redesigned.
func yarnIndex(x, y int) int {
	idx := 0
	for row := 0; row < height; row++ {
		for col := 0; col < width; col++ {
			if layout[row][col] == 'Y' {
				if col == x && row == y {
					return idx
				}
				idx++
			}
		}
	}
	return -1
}

func bestText(player address) string {
	if best[player] == 0 {
		return "none yet"
	}
	return strconv.Itoa(best[player]) + " steps"
}

// leaderboard returns finishers sorted by best steps, ties broken by
// first-seen order. Insertion sort: player counts here are small.
func leaderboard() []address {
	var out []address
	for _, p := range players {
		if best[p] == 0 {
			continue
		}
		pos := len(out)
		for pos > 0 && best[out[pos-1]] > best[p] {
			pos--
		}
		out = append(out, p)
		copy(out[pos+1:], out[pos:])
		out[pos] = p
	}
	if len(out) > 10 {
		out = out[:10]
	}
	return out
}

// board renders the maze with the player (@) and collected yarn removed.
func board(player address) string {
	r := runs[player]
	var b strings.Builder
	for y := 0; y < height; y++ {
		for x := 0; x < width; x++ {
			switch {
			case x == r.x && y == r.y:
				b.WriteByte('@')
			case layout[y][x] == 'Y' && r.gotYarn[yarnIndex(x, y)]:
				b.WriteByte('.')
			default:
				b.WriteByte(layout[y][x])
			}
		}
		b.WriteByte('\n')
	}
	b.WriteString("steps " + strconv.Itoa(r.steps) + " · yarn " +
		strconv.Itoa(r.yarn) + "/" + strconv.Itoa(yarnTotal))
	if r.finished {
		b.WriteString(" · finished! best " + bestText(player))
	}
	return b.String()
}

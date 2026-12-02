package tavernkey

import "strconv"

var board = [7]string{"#######", "#S..#.#", "#.#...#", "#...#.#", "###.#E#", "#K....#", "#######"}
var clears int

func validRoute(route string) bool {
	if len(route) == 0 || len(route) > 48 {
		return false
	}
	x, y := 1, 1
	key := false
	for i := 0; i < len(route); i++ {
		switch route[i] {
		case 'U':
			y--
		case 'D':
			y++
		case 'L':
			x--
		case 'R':
			x++
		default:
			return false
		}
		if x < 0 || x >= 7 || y < 0 || y >= 7 || board[y][x] == '#' {
			return false
		}
		if board[y][x] == 'K' {
			key = true
		}
		if board[y][x] == 'E' {
			return key && i == len(route)-1
		}
	}
	return false
}

// Complete counts verified runs, not unique players. It does not move funds.
func Complete(_ realm, route string) bool {
	if !validRoute(route) {
		return false
	}
	clears++
	return true
}

func Render(path string) string {
	return "# Tavern Key\n\nVerified runs: " + strconv.Itoa(clears) + "\n\nSubmit a path of U/D/L/R moves with Complete. A key is required before the exit."
}

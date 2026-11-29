package brinewar

import (
	"errors"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
)

var (
	ErrFleetCells   = errors.New("brinewar: fleet must occupy exactly 20 cells")
	ErrFleetShape   = errors.New("brinewar: ships must be straight and must not touch")
	ErrFleetLong    = errors.New("brinewar: ship longer than 4 cells")
	ErrFleetCount   = errors.New("brinewar: fleet must be 1x4, 2x3, 3x2, 4x1")
	ErrFleetLetters = errors.New("brinewar: board must be 100 characters of 0 and 1")
)

var shipsByLength = [5]int{0, 4, 3, 2, 1}

func parseCells(s string) ([]int, error) {
	if len(s) != seabed.Cells {
		return nil, ErrFleetLetters
	}
	out := make([]int, seabed.Cells)
	for i := 0; i < seabed.Cells; i++ {
		switch s[i] {
		case '0':
		case '1':
			out[i] = 1
		default:
			return nil, ErrFleetLetters
		}
	}
	return out, nil
}

func validateFleet(cells []int) error {
	total := 0
	for _, c := range cells {
		total += c
	}
	if total != FleetCells {
		return ErrFleetCells
	}
	seen := make([]bool, seabed.Cells)
	var counts [5]int
	for start := 0; start < seabed.Cells; start++ {
		if cells[start] == 0 || seen[start] {
			continue
		}
		ship := component(cells, start, seen)
		length, ok := straightLength(ship)
		if !ok {
			return ErrFleetShape
		}
		if length > 4 {
			return ErrFleetLong
		}
		counts[length]++
	}
	for l := 1; l <= 4; l++ {
		if counts[l] != shipsByLength[l] {
			return ErrFleetCount
		}
	}
	return nil
}

func component(cells []int, start int, seen []bool) []int {
	stack := []int{start}
	seen[start] = true
	out := []int{}
	for len(stack) > 0 {
		i := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		out = append(out, i)
		x, y := i%seabed.Size, i/seabed.Size
		for dy := -1; dy <= 1; dy++ {
			for dx := -1; dx <= 1; dx++ {
				nx, ny := x+dx, y+dy
				if (dx == 0 && dy == 0) || nx < 0 || ny < 0 || nx >= seabed.Size || ny >= seabed.Size {
					continue
				}
				n := ny*seabed.Size + nx
				if cells[n] == 1 && !seen[n] {
					seen[n] = true
					stack = append(stack, n)
				}
			}
		}
	}
	return out
}

func straightLength(ship []int) (int, bool) {
	minX, maxX, minY, maxY := seabed.Size, -1, seabed.Size, -1
	for _, i := range ship {
		x, y := i%seabed.Size, i/seabed.Size
		if x < minX {
			minX = x
		}
		if x > maxX {
			maxX = x
		}
		if y < minY {
			minY = y
		}
		if y > maxY {
			maxY = y
		}
	}
	span := 0
	switch {
	case minY == maxY:
		span = maxX - minX + 1
	case minX == maxX:
		span = maxY - minY + 1
	default:
		return 0, false
	}
	return span, span == len(ship)
}

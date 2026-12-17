package goban

import "strconv"

// ScoreResult holds the breakdown of a Chinese (area) scoring calculation.
type ScoreResult struct {
	BlackStones      int
	WhiteStones      int
	BlackTerritory   int
	WhiteTerritory   int
	Neutral          int
	DeadBlack        int
	DeadWhite        int
	BlackArea        int
	WhiteArea        int
	KomiTenths       int
	BlackScoreTenths int
	WhiteScoreTenths int
	Winner           Stone
	MarginTenths     int
	TerritoryMap     []Stone
}

// Summary formats the result in standard Go notation (e.g. "B+3.5", "W+7.5", "Jigo").
func (r *ScoreResult) Summary() string {
	if r.Winner == Empty || r.MarginTenths == 0 {
		return "Jigo"
	}
	prefix := "B+"
	if r.Winner == White {
		prefix = "W+"
	}
	return prefix + formatTenths(r.MarginTenths)
}

// FormatTenths formats tenths of a point (e.g. 75 -> "7.5", 70 -> "7", -5 -> "-0.5").
func FormatTenths(t int) string {
	return formatTenths(t)
}

func formatTenths(t int) string {
	sign := ""
	if t < 0 {
		sign = "-"
		t = -t
	}
	whole := t / 10
	frac := t % 10
	if frac == 0 {
		return sign + strconv.Itoa(whole)
	}
	return sign + strconv.Itoa(whole) + "." + strconv.Itoa(frac)
}

// ScoreChinese computes Chinese area scoring on b after removing the listed dead stones.
// Under Chinese rules, each player's area is the count of their living stones on the
// board plus empty intersections exclusively bordered by their stones. Neutral points
// (including shared liberties in seki) belong to neither player.
func ScoreChinese(b *Board, dead []Point, komiTenths int) (*ScoreResult, error) {
	n := b.Size * b.Size
	grid := make([]Stone, n)
	copy(grid, b.Grid)

	deadSeen := make([]bool, n)
	deadBlack := 0
	deadWhite := 0

	for _, dp := range dead {
		if !dp.IsValid(b.Size) {
			return nil, ErrInvalidDeadStone
		}
		idx := dp.Y*b.Size + dp.X
		if deadSeen[idx] {
			continue
		}
		if grid[idx] == Empty {
			return nil, ErrInvalidDeadStone
		}
		deadSeen[idx] = true
		if grid[idx] == Black {
			deadBlack++
		} else {
			deadWhite++
		}
		grid[idx] = Empty
	}

	blackStones := 0
	whiteStones := 0
	for i := 0; i < n; i++ {
		if grid[i] == Black {
			blackStones++
		} else if grid[i] == White {
			whiteStones++
		}
	}

	visited := make([]bool, n)
	territoryMap := make([]Stone, n)
	blackTerr := 0
	whiteTerr := 0
	neutral := 0

	for y := 0; y < b.Size; y++ {
		for x := 0; x < b.Size; x++ {
			startIdx := y*b.Size + x
			if grid[startIdx] != Empty || visited[startIdx] {
				continue
			}

			// Flood-fill empty region.
			visited[startIdx] = true
			queue := []Point{{X: x, Y: y}}
			touchesBlack := false
			touchesWhite := false

			for head := 0; head < len(queue); head++ {
				pt := queue[head]
				for d := 0; d < 4; d++ {
					nx := pt.X + neighborsDX[d]
					ny := pt.Y + neighborsDY[d]
					if nx < 0 || nx >= b.Size || ny < 0 || ny >= b.Size {
						continue
					}
					nidx := ny*b.Size + nx
					ns := grid[nidx]
					switch ns {
					case Black:
						touchesBlack = true
					case White:
						touchesWhite = true
					case Empty:
						if !visited[nidx] {
							visited[nidx] = true
							queue = append(queue, Point{X: nx, Y: ny})
						}
					}
				}
			}

			owner := Empty
			if touchesBlack && !touchesWhite {
				owner = Black
				blackTerr += len(queue)
			} else if touchesWhite && !touchesBlack {
				owner = White
				whiteTerr += len(queue)
			} else {
				neutral += len(queue)
			}

			if owner != Empty {
				for _, pt := range queue {
					territoryMap[pt.Y*b.Size+pt.X] = owner
				}
			}
		}
	}

	blackArea := blackStones + blackTerr
	whiteArea := whiteStones + whiteTerr
	blackScore := blackArea * 10
	whiteScore := whiteArea*10 + komiTenths

	winner := Empty
	margin := 0
	if blackScore > whiteScore {
		winner = Black
		margin = blackScore - whiteScore
	} else if whiteScore > blackScore {
		winner = White
		margin = whiteScore - blackScore
	}

	return &ScoreResult{
		BlackStones:      blackStones,
		WhiteStones:      whiteStones,
		BlackTerritory:   blackTerr,
		WhiteTerritory:   whiteTerr,
		Neutral:          neutral,
		DeadBlack:        deadBlack,
		DeadWhite:        deadWhite,
		BlackArea:        blackArea,
		WhiteArea:        whiteArea,
		KomiTenths:       komiTenths,
		BlackScoreTenths: blackScore,
		WhiteScoreTenths: whiteScore,
		Winner:           winner,
		MarginTenths:     margin,
		TerritoryMap:     territoryMap,
	}, nil
}

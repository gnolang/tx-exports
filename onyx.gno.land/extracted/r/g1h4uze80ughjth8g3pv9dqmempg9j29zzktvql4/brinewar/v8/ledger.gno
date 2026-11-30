package brinewar

import (
	"chain"
	"strconv"
	"strings"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
	"gno.land/p/nt/avl/v0"
)

const (
	OpeningShots = 12
	ProfileOpens = 3
	ProfileCap   = 255
)

type Profile struct {
	Hide     [seabed.Cells]uint8
	Opens    [seabed.Cells]uint8
	Boards   int
	Openings int
}

var (
	shotHeat      [seabed.Cells]int
	shotBoards    int
	nauarchHide   [seabed.Cells]int
	nauarchBoards int
	ledger        avl.Tree
)

func profileOf(addr address) (*Profile, bool) {
	p, ok := ledger.Get(addr.String()).(*Profile)
	return p, ok
}

func openingShots(b *Battle, seat int, limit int) []int {
	out := []int{}
	for i := 0; i+1 < len(b.Log) && len(out) < limit; i += 2 {
		if int(b.Log[i+1]&1) == seat {
			out = append(out, int(b.Log[i]))
		}
	}
	return out
}

func bump(v uint8) uint8 {
	if v >= ProfileCap {
		return v
	}
	return v + 1
}

func learn(b *Battle, seat int, cells []int, charted bool) {
	if !b.VsNauarch || seat < 0 || !b.Sides[seat].Valid || b.Shots < ScoredShots {
		return
	}
	if seat == 1 {
		for i, c := range cells {
			nauarchHide[i] += c
		}
		nauarchBoards++
		return
	}
	captain := b.Sides[0].Captain
	p, ok := profileOf(captain)
	if !ok {
		p = &Profile{}
		ledger.Set(captain.String(), p)
	}
	for i, c := range cells {
		if c == 1 {
			p.Hide[i] = bump(p.Hide[i])
		}
	}
	for _, cell := range openingShots(b, 0, ProfileOpens) {
		p.Opens[cell] = bump(p.Opens[cell])
	}
	p.Boards++
	p.Openings++
	if charted {
		for _, cell := range openingShots(b, 0, OpeningShots) {
			shotHeat[cell]++
		}
		shotBoards++
	}
	chain.Emit("CaptainProfiled", "captain", captain.String(), "boards", strconv.Itoa(p.Boards))
}

func intsJSON(sb *strings.Builder, xs []int) {
	sb.WriteString("[")
	for i, x := range xs {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(strconv.Itoa(x))
	}
	sb.WriteString("]")
}

func widen(xs [seabed.Cells]uint8) []int {
	out := make([]int, seabed.Cells)
	for i, x := range xs {
		out[i] = int(x)
	}
	return out
}

func ProfileJSON(addr address) string {
	p, ok := profileOf(addr)
	if !ok {
		return "null"
	}
	var sb strings.Builder
	sb.WriteString(`{"account":` + q(addr.String()) + `,"boards":` + strconv.Itoa(p.Boards) + `,"openings":` + strconv.Itoa(p.Openings) + `,"hide":`)
	intsJSON(&sb, widen(p.Hide))
	sb.WriteString(`,"opens":`)
	intsJSON(&sb, widen(p.Opens))
	sb.WriteString("}")
	return sb.String()
}

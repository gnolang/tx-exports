package brinewar

import (
	"chain"
	"strconv"
	"strings"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	battles avl.Tree
	nextID  int
)

func key(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 10-len(s)) + s
}

func load(id int) *Battle {
	b, ok := battles.Get(key(id)).(*Battle)
	if !ok {
		panic(ErrNoGame)
	}
	return b
}

func must(err error) {
	if err != nil {
		panic(err)
	}
}

func OpenBattle(cur realm, rootHex string) int {
	root, err := seabed.ParseHash(rootHex)
	must(err)
	nextID++
	b := newBattle(nextID, cur.Previous().Address(), root)
	battles.Set(key(b.ID), b)
	chain.Emit("BattleOpened", "id", strconv.Itoa(b.ID), "captain", b.Sides[0].Captain.String())
	return b.ID
}

func JoinBattle(cur realm, id int, rootHex string) {
	root, err := seabed.ParseHash(rootHex)
	must(err)
	b := load(id)
	must(b.join(cur.Previous().Address(), root))
	chain.Emit("BattleJoined", "id", strconv.Itoa(id), "captain", b.Sides[1].Captain.String())
}

func Fire(cur realm, id int, cell int) {
	b := load(id)
	must(b.fire(cur.Previous().Address(), cell))
	chain.Emit("Shot", "id", strconv.Itoa(id), "cell", strconv.Itoa(cell))
}

func Answer(cur realm, id int, cell int, hit bool, saltHex string, proofHex string, next int) {
	salt, err := seabed.ParseHash(saltHex)
	must(err)
	proof, err := seabed.ParseProof(proofHex)
	must(err)
	b := load(id)
	captain := cur.Previous().Address()
	must(b.answer(captain, cell, hit, salt, proof))
	chain.Emit("Answer", "id", strconv.Itoa(id), "cell", strconv.Itoa(cell), "hit", strconv.FormatBool(hit))
	if b.Status == Finished {
		chain.Emit("BattleWon", "id", strconv.Itoa(id), "captain", b.Sides[b.Winner].Captain.String())
		return
	}
	if next == NoCell {
		return
	}
	must(b.fire(captain, next))
	chain.Emit("Shot", "id", strconv.Itoa(id), "cell", strconv.Itoa(next))
}

func Render(path string) string {
	if path == "" {
		return renderIndex()
	}
	id, err := strconv.Atoi(strings.TrimPrefix(path, "battle/"))
	if err != nil {
		return "# Not found\n"
	}
	b, ok := battles.Get(key(id)).(*Battle)
	if !ok || id <= 0 {
		return "# Not found\n"
	}
	return renderBattle(b)
}

func renderIndex() string {
	var sb strings.Builder
	sb.WriteString("# Brinewar\n\nSealed boards, proven shots.\n\n")
	battles.ReverseIterate("", "", func(k string, v any) bool {
		b := v.(*Battle)
		sb.WriteString(ufmt.Sprintf("- [Battle #%d](:battle/%d): %s, %d shots\n", b.ID, b.ID, statusName(b.Status), b.Shots))
		return false
	})
	return sb.String()
}

func statusName(s Status) string {
	switch s {
	case Waiting:
		return "waiting for a captain"
	case Playing:
		return "in progress"
	default:
		return "finished"
	}
}

func renderBattle(b *Battle) string {
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Battle #%d\n\n%s, %d shots\n\n", b.ID, statusName(b.Status), b.Shots))
	for i := range b.Sides {
		s := b.Sides[i]
		if s.Captain == "" {
			continue
		}
		sb.WriteString(ufmt.Sprintf("## %s\n\nsealed root `%s`, hits taken %d/%d\n\n```\n", s.Captain.String(), s.Root.String(), s.Hits, FleetCells))
		for y := 0; y < seabed.Size; y++ {
			for x := 0; x < seabed.Size; x++ {
				switch s.Marks[y*seabed.Size+x] {
				case Hit:
					sb.WriteString("X ")
				case Miss:
					sb.WriteString("o ")
				default:
					sb.WriteString(". ")
				}
			}
			sb.WriteString("\n")
		}
		sb.WriteString("```\n\n")
	}
	return sb.String()
}

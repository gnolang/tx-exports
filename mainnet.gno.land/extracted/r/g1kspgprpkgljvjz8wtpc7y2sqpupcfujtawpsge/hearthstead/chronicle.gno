package hearthstead

import (
	"chain"
	"strings"
	"time"
)

// The Ledger never closes.
//
// The eight lost pages are only the first chapter. After them, the living
// write the story: once a day any villager may carve one line into the Ledger
// Stone for 2 gold, which goes to the town treasury. Lines are never erased.
// The stone keeps the newest lines on its face; older ones stay counted.

const (
	CarveCost   = int64(2)
	maxCarveLen = 140
	maxCarved   = 200 // lines kept on the stone's face
)

type Carving struct {
	By   address
	Name string
	At   time.Time
	Text string
}

var (
	carvings   []Carving
	carvedEver int64
	carveDay   = map[address]int64{}
)

// Carve writes one line of your own into the Ledger, for everyone, forever.
func Carve(cur realm, line string) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	mustNotBeMuted(v, now)
	clean, ok := sanitizeMsg(line, maxCarveLen)
	if !ok || len(clean) < 3 {
		panic("a line is 3-140 plain ASCII characters without < > \" \\ ` [ ] |")
	}
	if d, ok := carveDay[v.Addr]; ok && d == dayOf(now) {
		panic("one line a day: the stone is hard")
	}
	if v.Res[Gold] < CarveCost {
		panic("carving costs " + i64(CarveCost) + " gold")
	}
	v.Res[Gold] -= CarveCost
	treasury[Gold] += CarveCost
	carveDay[v.Addr] = dayOf(now)
	carvings = append(carvings, Carving{By: v.Addr, Name: v.Name, At: now, Text: clean})
	if len(carvings) > maxCarved {
		carvings = carvings[len(carvings)-maxCarved:]
	}
	carvedEver++
	chain.Emit("Carve", "villager", v.Addr.String(), "name", v.Name)
}

// renderChronicle is the second chapter of the Ledger, newest line first.
func renderChronicle(limit int) string {
	var sb strings.Builder
	sb.WriteString("---\n\n## ✍️ Chapter II · Written by the living\n\n")
	if len(carvings) == 0 {
		sb.WriteString("*The stone below the last page is still smooth. Be the first to carve a line: [Carve](" + action("Carve", "line", "") + ").*\n\n")
		return sb.String()
	}
	sb.WriteString(i64(carvedEver) + " lines carved. [Carve yours](" + action("Carve", "line", "") + ") (" + i64(CarveCost) + " gold, one a day)\n\n")
	for i, n := len(carvings)-1, 0; i >= 0 && n < limit; i, n = i-1, n+1 {
		c := carvings[i]
		sb.WriteString("> " + c.Text + "\n>\n> -- *" + c.Name + "*, " + c.At.UTC().Format("2006-01-02") + "\n\n")
	}
	return sb.String()
}

// chronicleJSON is the newest lines for the game client.
func chronicleJSON(limit int) string {
	var sb strings.Builder
	sb.WriteString(`{"ever":` + i64(carvedEver) + `,"lines":[`)
	for i, n := len(carvings)-1, 0; i >= 0 && n < limit; i, n = i-1, n+1 {
		if n > 0 {
			sb.WriteString(",")
		}
		c := carvings[i]
		sb.WriteString(`{"name":"` + c.Name + `","at":` + ms(c.At) + `,"text":"` + c.Text + `"}`)
	}
	sb.WriteString(`]}`)
	return sb.String()
}

func resetChronicle() {
	carvings = nil
	carvedEver = 0
	carveDay = map[address]int64{}
}

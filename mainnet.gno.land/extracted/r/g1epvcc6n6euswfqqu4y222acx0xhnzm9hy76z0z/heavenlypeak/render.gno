package heavenlypeak

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Render draws the game. Paths:
//
//	""            the Heavenly Peak (home)
//	"c/<name>"    a cultivator's page
//	"chronicle"   the full chronicle of the murim
func Render(path string) string {
	now := runtime.ChainHeight()
	path = strings.TrimSpace(path)
	switch {
	case path == "":
		return renderHome(now)
	case path == "chronicle":
		return renderChronicle()
	case strings.HasPrefix(path, "c/"):
		return renderCultivator(strings.TrimPrefix(path, "c/"), now)
	}
	return "# Lost in the mist\n\nNo such place. [Return to the Peak](" + base() + ")\n"
}

// ---------------------------------------------------------------------------
// Pages
// ---------------------------------------------------------------------------

func renderHome(now int64) string {
	var b strings.Builder
	b.WriteString("# Heavenly Peak\n\n")
	b.WriteString("*Three sects. One peak. Every block, heaven and earth pour qi into those who dare to sit still.*\n\n")
	b.WriteString(mapSVG(now))
	b.WriteString("\n\n")

	holder := peakHolder()
	if holder == "" {
		b.WriteString("> The Peak is **unclaimed**. The first sect to cultivate takes it.\n\n")
	} else {
		b.WriteString("> The **" + sectNames[holder] + "** holds the Heavenly Peak.\n\n")
	}

	// Sects
	b.WriteString("## The Three Sects\n\n")
	b.WriteString("| Sect | Disciples | Total stages | Banked qi |\n|---|---|---|---|\n")
	for _, s := range sectOrder {
		st, bk, m := sectScore(s)
		name := sectNames[s]
		if s == holder {
			name = "**" + name + "** (holds the Peak)"
		}
		b.WriteString(ufmt.Sprintf("| %s | %d | %d | %d |\n", name, m, st, bk))
	}
	b.WriteString("\n")

	// Seclusion
	b.WriteString("## In Seclusion Now\n\n")
	secluded := secludedList()
	if len(secluded) == 0 {
		b.WriteString("Every cave is empty. [Enter seclusion](" + call("Seclude") + ") and be the first.\n\n")
	} else {
		b.WriteString("Their qi rises with every block. Strike before they emerge, or guard your own.\n\n")
		b.WriteString("| Cultivator | Sect | Stage | Qi gathered | Defense | |\n|---|---|---|---|---|---|\n")
		for _, c := range secluded {
			qi, dev := pendingQi(c, now)
			qiCell := ufmt.Sprintf("%d / %d", qi, capacity(c.Stage))
			if dev {
				qiCell = ufmt.Sprintf("%d (qi deviation!)", qi)
			}
			guards := len(guardsOf(c, now))
			def := ufmt.Sprintf("%d", defensePower(c, now))
			if guards > 0 {
				def += ufmt.Sprintf(" (%d guard", guards)
				if guards > 1 {
					def += "s"
				}
				def += ")"
			}
			actions := "[Ambush](" + call("Ambush", "target", c.Name) + ") · [Guard](" + call("Guard", "target", c.Name) + ")"
			b.WriteString(ufmt.Sprintf("| %s | %s | %s | %s | %s | %s |\n",
				link(c), sectNames[c.Sect], stageNames[c.Stage], qiCell, def, actions))
		}
		b.WriteString("\n")
	}

	// Leaderboard
	b.WriteString("## Strongest Cultivators\n\n")
	top := ranked()
	if len(top) == 0 {
		b.WriteString("No one has entered the murim yet.\n\n")
	} else {
		b.WriteString("| # | Cultivator | Sect | Stage | Banked qi | Power | Ambushes won |\n|---|---|---|---|---|---|---|\n")
		for i, c := range top {
			if i >= 10 {
				break
			}
			b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %d | %d | %d |\n",
				i+1, link(c), sectNames[c.Sect], stageNames[c.Stage], c.Banked, power(c), c.AmbushWins))
		}
		b.WriteString("\n")
	}

	// Stele
	b.WriteString("## Ascension Stele\n\n")
	if len(stele) == 0 {
		b.WriteString("The stele is blank. No one has reached Heavenly Ascension.\n\n")
	} else {
		for i, e := range stele {
			b.WriteString(ufmt.Sprintf("%d. **%s** of the %s, block %d\n", i+1, e.Name, sectNames[e.Sect], e.Height))
		}
		b.WriteString("\n")
	}

	// Chronicle
	b.WriteString("## Chronicle\n\n")
	b.WriteString(chronicleLines(8))
	b.WriteString("\n[Read the full chronicle](" + base() + ":chronicle)\n\n")

	// Guide
	b.WriteString("## Enter the Murim\n\n")
	b.WriteString("1. [Join](" + call("Join", "name", "", "sect", "") + ") with a name and a sect: `hua`, `tang` or `demon`.\n")
	b.WriteString("2. [Seclude](" + call("Seclude") + ") to gather qi every block.\n")
	b.WriteString("3. [Emerge](" + call("Emerge") + ") to bank it. Stay in past your capacity and you suffer qi deviation: half is lost and you are wounded.\n")
	b.WriteString("4. [Breakthrough](" + call("Breakthrough") + ") to spend banked qi and rise a stage.\n")
	b.WriteString("5. Ambush rivals in seclusion to steal half their qi, or guard your sect-mates so they survive.\n\n")
	b.WriteString(rulesTable())
	return b.String()
}

func renderCultivator(name string, now int64) string {
	v := byName.Get(strings.ToLower(name))
	if v == nil {
		return "# Unknown cultivator\n\nNo one named " + name + " walks the murim. [Return to the Peak](" + base() + ")\n"
	}
	c := v.(*Cultivator)
	var b strings.Builder
	b.WriteString("# " + c.Name + "\n\n")
	b.WriteString("*" + stageNames[c.Stage] + " of the " + sectNames[c.Sect] + "*\n\n")
	b.WriteString(pathSVG(c, now))
	b.WriteString("\n\n")

	status := "Walking the murim"
	if c.Stage >= ascensionStage {
		status = "Ascended"
	} else if c.WoundedUntil > now {
		status = ufmt.Sprintf("Wounded, resting %d more blocks", c.WoundedUntil-now)
	} else if c.SecludedSince != 0 {
		qi, dev := pendingQi(c, now)
		status = ufmt.Sprintf("In seclusion for %d blocks, %d qi gathered", now-c.SecludedSince, qi)
		if dev {
			status += " (qi deviation!)"
		}
	} else if c.Guarding != "" {
		if t := byName.Get(c.Guarding); t != nil && t.(*Cultivator).SecludedSince != 0 {
			status = "Guarding " + t.(*Cultivator).Name
		}
	}

	b.WriteString("| Status | " + status + " |\n|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Banked qi | %d |\n", c.Banked))
	if c.Stage < ascensionStage {
		b.WriteString(ufmt.Sprintf("| Next breakthrough | %d qi to %s |\n", breakthroughCost[c.Stage], stageNames[c.Stage+1]))
		b.WriteString(ufmt.Sprintf("| Qi per block in seclusion | %d (capacity %d) |\n", qiPerBlock(c.Stage), capacity(c.Stage)))
	}
	b.WriteString(ufmt.Sprintf("| Power | %d |\n", power(c)))
	b.WriteString(ufmt.Sprintf("| Ambushes | %d won, %d repelled |\n", c.AmbushWins, c.AmbushLosses))
	b.WriteString(ufmt.Sprintf("| Joined | block %d |\n", c.JoinedAt))
	b.WriteString("| Address | `" + c.Addr.String() + "` |\n\n")

	if c.SecludedSince != 0 {
		b.WriteString("[Ambush " + c.Name + "](" + call("Ambush", "target", c.Name) + ") · [Guard " + c.Name + "](" + call("Guard", "target", c.Name) + ")\n\n")
	}
	b.WriteString("[Return to the Peak](" + base() + ")\n")
	return b.String()
}

func renderChronicle() string {
	var b strings.Builder
	b.WriteString("# Chronicle of the Murim\n\n")
	b.WriteString(chronicleLines(maxChronicle))
	b.WriteString("\n[Return to the Peak](" + base() + ")\n")
	return b.String()
}

// ---------------------------------------------------------------------------
// Page helpers
// ---------------------------------------------------------------------------

func chronicleLines(n int) string {
	if len(chronicle) == 0 {
		return "The murim is quiet. No deeds have been recorded yet.\n"
	}
	var b strings.Builder
	count := 0
	for i := len(chronicle) - 1; i >= 0 && count < n; i-- {
		b.WriteString("- " + chronicle[i] + "\n")
		count++
	}
	return b.String()
}

func rulesTable() string {
	var b strings.Builder
	b.WriteString("| Stage | Qi per block | Seclusion capacity | Breakthrough cost |\n|---|---|---|---|\n")
	for i, s := range stageNames {
		if i >= ascensionStage {
			b.WriteString("| " + s + " | | | Final stage |\n")
			continue
		}
		b.WriteString(ufmt.Sprintf("| %s | %d | %d | %d |\n", s, qiPerBlock(i), capacity(i), breakthroughCost[i]))
	}
	b.WriteString("\nPower = (stage + 1) x 100 + banked qi / 5. An ambush wins when the attacker's power beats the target's power plus half the power of each guard. A failed ambusher is wounded for ")
	b.WriteString(strconv.FormatInt(woundBlocks, 10))
	b.WriteString(" blocks and pays the target 10% of their banked qi.\n")
	return b.String()
}

// secludedList returns everyone in seclusion, richest target first.
func secludedList() []*Cultivator {
	now := runtime.ChainHeight()
	var out []*Cultivator
	byAddr.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Cultivator)
		if c.SecludedSince != 0 {
			out = append(out, c)
		}
		return false
	})
	for i := 1; i < len(out); i++ {
		for j := i; j > 0; j-- {
			a, _ := pendingQi(out[j], now)
			b, _ := pendingQi(out[j-1], now)
			if a <= b {
				break
			}
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// ranked returns every cultivator by stage, then banked qi.
func ranked() []*Cultivator {
	var out []*Cultivator
	byAddr.Iterate("", "", func(_ string, v any) bool {
		out = append(out, v.(*Cultivator))
		return false
	})
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && stronger(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func stronger(a, b *Cultivator) bool {
	if a.Stage != b.Stage {
		return a.Stage > b.Stage
	}
	return a.Banked > b.Banked
}

func link(c *Cultivator) string {
	return "[" + c.Name + "](" + base() + ":c/" + c.Name + ")"
}

// realmPath is captured once at deploy time, when the current realm is
// this realm, so links stay correct however Render is reached.
var realmPath string

func init() {
	realmPath = unsafe.CurrentRealm().PkgPath()
}

// base is this realm's path on gnoweb, e.g. /r/g1.../heavenlypeak.
func base() string {
	return strings.TrimPrefix(realmPath, runtime.ChainDomain())
}

// call builds a gnoweb link that opens the signing form for fn with its
// arguments filled in.
func call(fn string, args ...string) string {
	u := base() + "$help&func=" + fn
	for i := 0; i+1 < len(args); i += 2 {
		u += "&" + args[i] + "=" + args[i+1]
	}
	return u
}

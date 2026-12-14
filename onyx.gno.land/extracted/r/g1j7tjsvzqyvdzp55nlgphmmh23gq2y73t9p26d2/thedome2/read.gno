package thedome2

import (
	"strconv"
	"strings"

	"gno.land/p/g1j7tjsvzqyvdzp55nlgphmmh23gq2y73t9p26d2/combat"
	"gno.land/p/g1j7tjsvzqyvdzp55nlgphmmh23gq2y73t9p26d2/genes"
)

// ---------------------------------------------------------------------------
// JSON for the web app (read with vm/qeval, costs nothing)

// GnomesJSON returns gnomes [from, from+limit) as a JSON array.
func GnomesJSON(from, limit int) string {
	var sb strings.Builder
	sb.WriteString("[")
	for i := from; i < nGnomes && i < from+limit; i++ {
		if i > from {
			sb.WriteString(",")
		}
		writeGnome(&sb, gnomeAt(i))
	}
	sb.WriteString("]")
	return sb.String()
}

// GnomeJSON returns one gnome.
func GnomeJSON(id int) string {
	var sb strings.Builder
	writeGnome(&sb, mustGnome(id))
	return sb.String()
}

// ClashesJSON returns up to limit of the most recent clashes, newest first.
func ClashesJSON(limit int) string {
	var sb strings.Builder
	sb.WriteString("[")
	for id, n := clashSeq, 0; id >= 1 && n < limit; id, n = id-1, n+1 {
		if n > 0 {
			sb.WriteString(",")
		}
		writeClash(&sb, clashAt(id), false)
	}
	sb.WriteString("]")
	return sb.String()
}

// ClashJSON returns one clash with every round replayed.
func ClashJSON(id int) string {
	if id < 1 || id > clashSeq {
		panic("no clash " + strconv.Itoa(id))
	}
	var sb strings.Builder
	writeClash(&sb, clashAt(id), true)
	return sb.String()
}

// StatsJSON is the dome at a glance.
func StatsJSON() string {
	alive, topGen := 0, 0
	for i := 0; i < nGnomes; i++ {
		g := gnomeAt(i)
		if g.Alive {
			alive++
		}
		if g.Gen > topGen {
			topGen = g.Gen
		}
	}
	return `{"gnomes":` + strconv.Itoa(nGnomes) +
		`,"alive":` + strconv.Itoa(alive) +
		`,"generations":` + strconv.Itoa(topGen+1) +
		`,"clashes":` + strconv.Itoa(clashSeq) +
		`,"breedFee":` + strconv.Itoa(BreedFee) +
		`,"breedCooldown":` + strconv.Itoa(BreedCooldown) +
		`,"clashCooldown":` + strconv.Itoa(ClashCooldown) +
		`,"admin":"` + admin.String() + `"}`
}

// PreviewJSON shows what a pairing could produce without breeding:
// the parents' genes side by side and the odds of each gene.
func PreviewJSON(a, b int) string {
	pa, pb := mustGnome(a), mustGnome(b)
	return `{"a":"` + pa.Genome.Hex() + `","b":"` + pb.Genome.Hex() +
		`","mutateOdds":` + strconv.Itoa(genes.MutateOdds) +
		`,"leapOdds":` + strconv.Itoa(genes.LeapOdds) + `}`
}

func writeGnome(sb *strings.Builder, g *Gnome) {
	sb.WriteString(`{"id":` + strconv.Itoa(g.ID))
	sb.WriteString(`,"name":"` + g.Name + `"`)
	sb.WriteString(`,"genome":"` + g.Genome.Hex() + `"`)
	sb.WriteString(`,"temper":"` + g.Genome.Temper() + `"`)
	sb.WriteString(`,"legs":` + strconv.Itoa(g.Genome.Legs()))
	sb.WriteString(`,"energy":` + strconv.Itoa(g.Genome.Energy()))
	sb.WriteString(`,"hue":` + strconv.Itoa(g.Genome.Hue()))
	sb.WriteString(`,"gen":` + strconv.Itoa(g.Gen))
	sb.WriteString(`,"parentA":` + strconv.Itoa(g.ParentA))
	sb.WriteString(`,"parentB":` + strconv.Itoa(g.ParentB))
	sb.WriteString(`,"fromA":` + boolsJSON(g.FromA))
	sb.WriteString(`,"blended":` + boolsJSON(g.Blended))
	sb.WriteString(`,"mutated":` + boolsJSON(g.Mutated))
	sb.WriteString(`,"owner":"` + g.Owner.String() + `"`)
	sb.WriteString(`,"path":"` + g.Path + `"`)
	sb.WriteString(`,"alive":` + strconv.FormatBool(g.Alive))
	sb.WriteString(`,"rating":` + strconv.Itoa(g.Rating))
	sb.WriteString(`,"wins":` + strconv.Itoa(g.Wins))
	sb.WriteString(`,"losses":` + strconv.Itoa(g.Losses))
	sb.WriteString(`,"draws":` + strconv.Itoa(g.Draws))
	st := statsOf(g)
	sb.WriteString(`,"stamina":` + strconv.Itoa(st.Stamina))
	sb.WriteString(`,"recovery":` + strconv.Itoa(st.Recovery))
	sb.WriteString(`,"power":` + strconv.Itoa(st.Power))
	sb.WriteString(`,"children":` + strconv.Itoa(g.Children))
	sb.WriteString(`,"earned":` + strconv.FormatInt(g.Earned, 10))
	sb.WriteString(`,"ticketAt":` + strconv.FormatInt(g.TicketAt, 10))
	sb.WriteString(`,"bornAt":` + strconv.FormatInt(g.BornAt, 10))
	sb.WriteString(`,"lastClash":` + strconv.FormatInt(g.LastClash, 10))
	sb.WriteString(`,"lastBreed":` + strconv.FormatInt(g.LastBreed, 10))
	sb.WriteString("}")
}

func writeClash(sb *strings.Builder, c *ClashRecord, rounds bool) {
	sb.WriteString(`{"id":` + strconv.Itoa(c.ID))
	sb.WriteString(`,"a":` + strconv.Itoa(c.A))
	sb.WriteString(`,"b":` + strconv.Itoa(c.B))
	sb.WriteString(`,"seed":"` + c.Seed + `"`)
	sb.WriteString(`,"winner":` + strconv.Itoa(c.Winner))
	sb.WriteString(`,"deltaA":` + strconv.Itoa(c.DeltaA))
	sb.WriteString(`,"deltaB":` + strconv.Itoa(c.DeltaB))
	sb.WriteString(`,"height":` + strconv.FormatInt(c.Height, 10))
	sb.WriteString(`,"viaRealm":` + strconv.FormatBool(c.ViaRealm))
	sb.WriteString(`,"statsA":` + statsJSON(c.StatsA))
	sb.WriteString(`,"statsB":` + statsJSON(c.StatsB))
	if rounds {
		res := combat.Clash(gnomeAt(c.A).Genome, gnomeAt(c.B).Genome, c.StatsA, c.StatsB, c.Seed)
		sb.WriteString(`,"rounds":[`)
		for i, r := range res.Rounds {
			if i > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(`{"bidA":` + strconv.Itoa(r.BidA) +
				`,"bidB":` + strconv.Itoa(r.BidB) +
				`,"energyA":` + strconv.Itoa(r.EnergyA) +
				`,"energyB":` + strconv.Itoa(r.EnergyB) +
				`,"winner":` + strconv.Itoa(r.Winner) +
				`,"byLegs":` + strconv.FormatBool(r.ByLegs) + `}`)
		}
		sb.WriteString(`],"energyA":` + strconv.Itoa(combat.MaxEnergy(gnomeAt(c.A).Genome, c.StatsA)))
		sb.WriteString(`,"energyB":` + strconv.Itoa(combat.MaxEnergy(gnomeAt(c.B).Genome, c.StatsB)))
	}
	sb.WriteString("}")
}

func statsJSON(s combat.Stats) string {
	return `{"stamina":` + strconv.Itoa(s.Stamina) + `,"recovery":` + strconv.Itoa(s.Recovery) + `,"power":` + strconv.Itoa(s.Power) + `}`
}

func boolsJSON(b [genes.NumGenes]bool) string {
	out := "["
	for i, v := range b {
		if i > 0 {
			out += ","
		}
		if v {
			out += "1"
		} else {
			out += "0"
		}
	}
	return out + "]"
}

// ---------------------------------------------------------------------------
// Render (what gnoweb shows)

// Render draws the dome as a page on gnoweb.
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 2 && parts[0] == "gnome":
		id, err := strconv.Atoi(parts[1])
		if err != nil || id < 0 || id >= nGnomes {
			return "# No such gnome"
		}
		return RenderGnome(id)
	}
	return "# 404"
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Gnodome\n\n")
	sb.WriteString("Contracts that breed. Every gnome below is its own realm. They fight, the winners breed, and the rules live in an immutable package nobody can change.\n\n")
	sb.WriteString("**" + strconv.Itoa(nGnomes) + "** gnomes · **" + strconv.Itoa(clashSeq) + "** clashes\n\n")
	sb.WriteString("| # | Gnome | Temper | Gen | Rating | W-L-D | Kids | Status |\n|---|---|---|---|---|---|---|---|\n")
	for _, g := range ranked() {
		status := "alive"
		if !g.Alive {
			status = "egg"
		}
		sb.WriteString("| " + strconv.Itoa(g.ID) + " | [" + g.Name + "](" + webPath() + ":gnome/" + strconv.Itoa(g.ID) + ") | " +
			g.Genome.Temper() + " | " + strconv.Itoa(g.Gen) + " | " + strconv.Itoa(g.Rating) + " | " +
			strconv.Itoa(g.Wins) + "-" + strconv.Itoa(g.Losses) + "-" + strconv.Itoa(g.Draws) + " | " +
			strconv.Itoa(g.Children) + " | " + status + " |\n")
	}
	return sb.String()
}

// RenderGnome is the page for one gnome. Gnome realms show it as their home.
func RenderGnome(id int) string {
	g := mustGnome(id)
	var sb strings.Builder
	sb.WriteString("# " + g.Name + "\n\n")
	sb.WriteString("Gnome #" + strconv.Itoa(g.ID) + " · generation " + strconv.Itoa(g.Gen) + " · " + g.Genome.Temper() + "\n\n")
	if g.ParentA != NoParent {
		sb.WriteString("Child of [" + gnomeAt(g.ParentA).Name + "](" + webPath() + ":gnome/" + strconv.Itoa(g.ParentA) + ") and [" +
			gnomeAt(g.ParentB).Name + "](" + webPath() + ":gnome/" + strconv.Itoa(g.ParentB) + ")\n\n")
	} else {
		sb.WriteString("Founder\n\n")
	}
	sb.WriteString("| Gene | Value | Came from |\n|---|---|---|\n")
	for i := 0; i < genes.NumGenes; i++ {
		from := "founder"
		if g.ParentA != NoParent {
			switch {
			case g.Mutated[i]:
				from = "**mutation**"
			case g.Blended[i]:
				from = "both"
			case g.FromA[i]:
				from = gnomeAt(g.ParentA).Name
			default:
				from = gnomeAt(g.ParentB).Name
			}
		}
		sb.WriteString("| " + genes.Names[i] + " | " + strconv.Itoa(int(g.Genome[i])) + " | " + from + " |\n")
	}
	sb.WriteString("\nRating **" + strconv.Itoa(g.Rating) + "** · " + strconv.Itoa(g.Wins) + " wins · " +
		strconv.Itoa(g.Losses) + " losses · " + strconv.Itoa(g.Children) + " children\n\n")
	st := statsOf(g)
	sb.WriteString("Earned in fights, not inherited: stamina **+" + strconv.Itoa(st.Stamina) + "**, recovery **+" +
		strconv.Itoa(st.Recovery) + "**, power **+" + strconv.Itoa(st.Power) + "**\n\n")
	sb.WriteString("Lives at `" + g.Path + "`\n")
	return sb.String()
}

func ranked() []*Gnome {
	out := make([]*Gnome, nGnomes)
	for i := range out {
		out[i] = gnomeAt(i)
	}
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && better(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func better(x, y *Gnome) bool {
	if x.Alive != y.Alive {
		return x.Alive
	}
	if x.Rating != y.Rating {
		return x.Rating > y.Rating
	}
	return x.ID < y.ID
}

func webPath() string {
	if i := strings.Index(selfPath, "/"); i >= 0 {
		return selfPath[i:]
	}
	return "/" + selfPath
}

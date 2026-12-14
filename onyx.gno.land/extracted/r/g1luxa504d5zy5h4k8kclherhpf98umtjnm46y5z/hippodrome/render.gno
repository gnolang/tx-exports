package hippodrome

import (
	"strings"

	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/svg/v0"

	"gno.land/r/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael"
)

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", renderHome)
	router.HandleFunc("race/{n}", renderRace)
}

// Render serves the Hippodrome's pages on gno.land.
func Render(path string) string { return router.Render(path) }

var (
	colors = [Houses]string{"#1d1f24", "#8c1c1c", "#c99a2e", "#2f5a33", "#c8c4ba", "#5a5d63", "#8a9097", "#b3261e"}
	cups   = [7]string{"The Palomir Cup", "The Lorimer Stakes", "The Marlowe Derby", "Garrow's Lantern Sprint", "The Aldous Purse", "The Quillon Classic", "The Harrow Gold"}
)

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# The Marlowe Hippodrome\n\n")
	b.WriteString("Chariot races between the eight houses, bet in Gold and run on gno.land. The race is simulated on chain from its seed and every whip, tick by tick, by the same code the browser draws it with.\n\n")
	if count == 0 {
		b.WriteString("_No race has been called yet._ [CallRace](" + help("CallRace") + ")\n")
		res.Write(b.String())
		return
	}
	r := raceOf(count - 1)
	b.WriteString("## Race " + itoa(r.N) + ": " + cups[r.N%7] + " (" + itoa(r.Laps) + " laps)\n\n")
	switch {
	case !r.Started:
		b.WriteString("Betting closes " + r.OffAt.UTC().Format("15:04:05 UTC") + ". [Bet](" + help("Bet") + ")\n\n")
	case !r.Settled:
		b.WriteString("Running. Whips until " + r.StartedAt.Add(WhipTime).UTC().Format("15:04:05 UTC") + ". [Whip](" + help("Whip") + ") · [Settle](" + help("Settle") + ")\n\n")
	default:
		b.WriteString(resultMd(r))
	}
	b.WriteString(poolsMd(r))
	b.WriteString("\n## Past races\n\n")
	for n := count - 1; n >= 0 && n >= count-12; n-- {
		x := raceOf(n)
		line := "- [Race " + itoa(n) + "](:race/" + itoa(n) + ") · " + cups[n%7]
		if x.Settled {
			line += " · won by " + vael.HouseName(x.Result.Order[0])
		}
		b.WriteString(line + "\n")
	}
	holds, owes := Solvency()
	b.WriteString("\nThe books: holds " + itoa64(holds) + " Gold, owes " + itoa64(owes) + ".\n")
	res.Write(b.String())
}

func renderRace(res *mux.ResponseWriter, req *mux.Request) {
	n := -1
	s := req.GetVar("n")
	if len(s) > 0 && len(s) < 10 {
		n = 0
		for i := 0; i < len(s); i++ {
			if s[i] < '0' || s[i] > '9' {
				n = -1
				break
			}
			n = n*10 + int(s[i]-'0')
		}
	}
	if n < 0 || n >= count {
		res.Write("# No such race\n\n[Back](:)\n")
		return
	}
	r := raceOf(n)
	var b strings.Builder
	b.WriteString("# Race " + itoa(n) + ": " + cups[n%7] + "\n\n" + itoa(r.Laps) + " laps")
	if r.Started {
		b.WriteString(" · seed `" + utoa(r.Seed) + "` · " + itoa(len(r.Whips)) + " whips")
	}
	b.WriteString("\n\n")
	if r.Settled {
		b.WriteString(resultMd(r))
	}
	b.WriteString(poolsMd(r))
	b.WriteString("\n[Back to the Hippodrome](:)\n")
	res.Write(b.String())
}

func resultMd(r *Race) string {
	var b strings.Builder
	b.WriteString("**House " + vael.HouseName(r.Result.Order[0]) + " wins.**\n\n")
	b.WriteString(finishSVG(r) + "\n\n")
	b.WriteString("| Place | House | Time |\n|---:|---|---:|\n")
	for i, h := range r.Result.Order {
		t := "did not finish"
		if ms := r.Result.FinishMs[h]; ms > 0 {
			t = secs(ms)
		}
		b.WriteString("| " + itoa(i+1) + " | " + vael.HouseName(h) + " | " + t + " |\n")
	}
	b.WriteString("\nWinners share " + itoa64(r.Payout) + " Gold.\n\n")
	return b.String()
}

func poolsMd(r *Race) string {
	var b strings.Builder
	var total int64
	for _, p := range r.Pools {
		total += p
	}
	b.WriteString("Pools: " + itoa64(total) + " Gold")
	if total > 0 {
		b.WriteString(" — ")
		first := true
		for h, p := range r.Pools {
			if p == 0 {
				continue
			}
			if !first {
				b.WriteString(", ")
			}
			first = false
			b.WriteString(vael.HouseName(h) + " " + itoa64(p))
		}
	}
	b.WriteString("\n")
	return b.String()
}

// finishSVG draws each team's finish as a bar, first place on top: the
// longer the bar, the faster the team.
func finishSVG(r *Race) string {
	const w, row, left = 560, 30, 110
	c := svg.NewCanvas(w, row*Houses+20).WithViewBox(0, 0, w, row*Houses+20)
	c.AddStyle("text", "font-family:sans-serif;font-size:13px")
	slowest, fastest := 0, 1<<30
	for _, ms := range r.Result.FinishMs {
		if ms > slowest {
			slowest = ms
		}
		if ms > 0 && ms < fastest {
			fastest = ms
		}
	}
	span := slowest - fastest
	if span < 1 {
		span = 1
	}
	for i, h := range r.Result.Order {
		y := 10 + i*row
		ms := r.Result.FinishMs[h]
		bar := 40
		if ms > 0 {
			bar = 120 + (slowest-ms)*(w-left-200)/span
		}
		c.Append(svg.NewText(4, y+18, itoa(i+1)+". "+vael.HouseName(h), "#222"))
		c.Append(svg.NewRectangle(left, y+4, bar, row-10, colors[h]))
		label := "DNF"
		if ms > 0 {
			label = secs(ms)
		}
		c.Append(svg.NewText(left+bar+6, y+18, label, "#444"))
	}
	return c.Render("Race " + itoa(r.N) + " finish")
}

func secs(ms int) string {
	s := itoa(ms / 1000)
	frac := itoa(ms % 1000)
	for len(frac) < 3 {
		frac = "0" + frac
	}
	return s + "." + frac + "s"
}

func help(fn string) string { return "$help&func=" + fn }

package hearthstead

import (
	"strconv"
	"strings"
	"time"
)

// api/live and api/live/<name> give the game client everything it draws in
// one compact JSON document: what is built, growing, chopped and who is where.
// Times are Unix milliseconds.

const maxLiveVillagers = 400

func ms(t time.Time) string {
	if t.IsZero() {
		return "0"
	}
	return strconv.FormatInt(t.UnixNano()/1000000, 10)
}

func jsonInts(vals ...int64) string {
	parts := make([]string, len(vals))
	for i, v := range vals {
		parts[i] = strconv.FormatInt(v, 10)
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func nameOf(a address) string {
	if v, ok := villagers[a]; ok {
		return v.Name
	}
	return ""
}

// lookupVillager finds a villager by name or by wallet address.
func lookupVillager(s string) (address, bool) {
	if strings.HasPrefix(s, "g1") {
		a := address(s)
		if _, ok := villagers[a]; ok && a.IsValid() {
			return a, true
		}
		return "", false
	}
	if s == "" || !validName(s) {
		return "", false
	}
	a, ok := byName[lowerStr(s)]
	return a, ok
}

func renderAPILive(name string, now time.Time) string {
	var sb strings.Builder
	sb.WriteString(`{"now":` + ms(now) + `,"level":` + itoa(level) + `,"season":` + itoa(seasonAt(now)) + `,"weather":` + itoa(weatherFor(now)) +
		`,"announce":` + strconv.Quote(announce) + `,"paused":` + jsonBool(paused) + `,"admin":"` + admin.String() + `"`)

	sb.WriteString(`,"story":` + storyJSON(now) + `,"chronicle":` + chronicleJSON(20))
	who, _ := lookupVillager(name)
	sb.WriteString(`,"bank":` + bankJSON(now, who))
	sb.WriteString(`,"planted":` + plantedJSON() + `,"land":` + landJSON() + `,"farms":` + farmsJSON())
	sb.WriteString(`,"buildings":[`)
	for i, b := range buildings {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(jsonInts(int64(b.ID), int64(b.Kind), int64(b.X), int64(b.Y), int64(b.Tier), int64(b.Ruin)))
	}
	sb.WriteString(`],"sites":[`)
	for i, s := range sites {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"id":` + itoa(s.ID) + `,"kind":` + itoa(s.Kind) + `,"x":` + itoa(s.X) + `,"y":` + itoa(s.Y) +
			`,"need":` + jsonInts(s.Need[0], s.Need[1], s.Need[2], s.Need[3]) + `,"paid":` + jsonInts(s.Paid[0], s.Paid[1], s.Paid[2], s.Paid[3]) +
			`,"by":` + strconv.Quote(nameOf(s.By)) + `,"ruin":` + itoa(s.Ruin) + `}`)
	}
	sb.WriteString(`],"stumps":[`)
	first := true
	for k, until := range stumps {
		if !now.Before(until) {
			continue
		}
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString("[" + itoa(k%Span) + "," + itoa(k/Span) + "," + ms(until) + "]")
	}
	sb.WriteString(`],"mined":[`)
	first = true
	for k, until := range minedRocks {
		if !now.Before(until) {
			continue
		}
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString("[" + itoa(k%Span) + "," + itoa(k/Span) + "," + ms(until) + "]")
	}
	sb.WriteString(`],"vblocks":[`)
	first = true
	for _, wb := range worldBlocks {
		if !first {
			sb.WriteString(",")
		}
		first = false
		if wb.Text != "" {
			sb.WriteString("[" + itoa(wb.X) + "," + itoa(wb.Y) + "," + itoa(wb.Kind) + "," + strconv.Quote(nameOf(wb.Owner)) + "," + strconv.Quote(wb.Text) + "]")
		} else {
			sb.WriteString("[" + itoa(wb.X) + "," + itoa(wb.Y) + "," + itoa(wb.Kind) + "," + strconv.Quote(nameOf(wb.Owner)) + "]")
		}
	}
	sb.WriteString(`],"deep":[`)
	for i, id := range deepOrder {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("[" + itoa(id%DeepW) + "," + itoa(id/DeepW) + "," + itoa(deepEdits[id]) + "]")
	}
	m := merchantOffer(now)
	sb.WriteString(`],"town":{"treasury":` + jsonInts(treasury[0], treasury[1], treasury[2], treasury[3]) +
		`,"granary":` + jsonInts(fedOn(now), foodNeed(), granaryReserve, reserveCap()) +
		`,"festivalEnd":` + ms(festivalEnd) + `,"marketOpen":` + jsonBool(hasBuilt(Market)) +
		`,"marketPool":` + jsonInts(marketPool[0], marketPool[1], marketPool[2], marketPool[3]) +
		`,"merchant":` + jsonInts(int64(m.X), int64(m.Y), int64(m.Res), m.Qty, m.Gold) + `},"chat":[`)
	chatStart := 0
	if len(townChat) > 12 {
		chatStart = len(townChat) - 12
	}
	for i := chatStart; i < len(townChat); i++ {
		if i > chatStart {
			sb.WriteString(",")
		}
		cm := townChat[i]
		sb.WriteString("[" + strconv.Quote(nameOf(cm.From)) + "," + strconv.Quote(cm.Text) + "," + ms(cm.At) + "]")
	}
	sb.WriteString(`],"villagers":[`)
	n := 0
	for i := len(joinOrder) - 1; i >= 0 && n < maxLiveVillagers; i-- {
		v := villagers[joinOrder[i]]
		if n > 0 {
			sb.WriteString(",")
		}
		n++
		l := v.Look
		say := ""
		if recentSpeaker(v, now) {
			say = v.LastSaid
		}
		x, y, at := v.X, v.Y, ""
		if v.onIsland() {
			x, y, at = v.IX, v.IY, nameOf(v.OnIsle)
		}
		sb.WriteString(`{"name":` + strconv.Quote(v.Name) + `,"x":` + itoa(x) + `,"y":` + itoa(y) + `,"at":` + strconv.Quote(at) +
			`,"look":` + jsonInts(int64(l.Skin), int64(l.Hair), int64(l.HairColor), int64(l.Shirt), int64(l.Pants), int64(l.Hat), int64(l.Gloves), int64(l.Tool)) +
			`,"worn":` + jsonInts(int64(v.Worn[0]), int64(v.Worn[1]), int64(v.Worn[2])) + `,"say":` + strconv.Quote(say) + `,"ai":` + jsonBool(v.Agent) + `}`)
	}
	sb.WriteString(`]`)

	// Humans against AI agents: how many of each, their total reputation,
	// and the best agents (the overall top ten may hold none).
	var teamN, teamRep [2]int64
	var bestAI []*Villager
	for _, a := range joinOrder {
		v := villagers[a]
		t := 0
		if v.Agent {
			t = 1
			bestAI = insertTop(bestAI, v, 5)
		}
		teamN[t]++
		teamRep[t] += v.Rep
	}
	sb.WriteString(`,"teams":{"humans":` + jsonInts(teamN[0], teamRep[0]) + `,"ai":` + jsonInts(teamN[1], teamRep[1]) + `},"aiLeaders":[`)
	for i, v := range bestAI {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"name":` + strconv.Quote(v.Name) + `,"rep":` + i64(v.Rep) + `,"ai":true,"harvests":` + i64(v.Harvests) + `,"built":` + itoa(len(v.Carved)) + `}`)
	}
	sb.WriteString(`]`)

	sb.WriteString(`,"leaders":[`)
	for i, v := range topVillagers(10) {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"name":` + strconv.Quote(v.Name) + `,"rep":` + i64(v.Rep) + `,"ai":` + jsonBool(v.Agent) +
			`,"harvests":` + i64(v.Harvests) + `,"built":` + itoa(len(v.Carved)) + `}`)
	}
	sb.WriteString(`],"tasks":[`)
	for i, t := range dailyTasks(dayOf(now)) {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"text":` + strconv.Quote(t.Text) + `,"goal":` + i64(t.Goal) + `,"gold":` + i64(t.Gold) + `,"rep":` + i64(t.Rep) + `}`)
	}
	sb.WriteString(`]`)

	if a, ok := lookupVillager(name); ok {
		v := villagers[a]
		sess, until := SessionOf(a)
		ts := dailyTasks(dayOf(now))
		prog, done := ``, ``
		for i, t := range ts {
			if i > 0 {
				prog += ","
				done += ","
			}
			prog += i64(taskProgress(v, t.Kind, now))
			done += jsonBool(taskClaimed(v, i, now))
		}
		sb.WriteString(`,"me":{"name":` + strconv.Quote(v.Name) + `,"addr":"` + a.String() + `","x":` + itoa(v.X) + `,"y":` + itoa(v.Y) +
			`,"res":` + jsonInts(v.Res[0], v.Res[1], v.Res[2], v.Res[3]) + `,"iron":` + i64(v.Iron) + `,"rep":` + i64(v.Rep) +
			`,"parts":` + jsonInts(v.Parts[0], v.Parts[1], v.Parts[2]) + `,"tools":` + jsonInts(int64(v.Tools[0]), int64(v.Tools[1]), int64(v.Tools[2]), int64(v.Tools[3])) +
			`,"job":` + itoa(v.Job) + `,"jobEnd":` + ms(v.JobEnd) +
			`,"energy":` + itoa(v.energyLeft(now)) + `,"maxEnergy":` + itoa(v.maxEnergy()) + `,"maxPlots":` + itoa(v.maxPlots()) +
			bodyJSON(v, now) + `,"saplings":` + i64(v.Saplings) + `,"sleptAt":` + ms(v.SleptAt) + `,"drankAt":` + ms(v.DrankAt) + `,"lastMove":` + ms(v.LastMove) + `,"session":"` + sess.String() + `","sessionUntil":` + ms(until) +
			`,"nextPlot":` + i64(nextPlotPrice(v)) + `,"chestReady":` + jsonBool(v.chestReady(now)) +
			`,"chestStreak":` + itoa(chestShown(v, now)) + `,"lastChest":` + strconv.Quote(v.LastChest) + `,"at":` + strconv.Quote(nameOf(v.OnIsle)) + `,"ix":` + itoa(v.IX) + `,"iy":` + itoa(v.IY) +
			`,"taskGot":[` + prog + `],"taskDone":[` + done + `],"deepKills":` + itoa(deepKillsOn(a, now)) + `,"ai":` + jsonBool(v.Agent) + `,"agentLive":` + jsonBool(AgentPlaying(a)) + `}`)
		// The island you stand on, or your own while you are in the valley.
		isle := a
		if v.onIsland() {
			isle = v.OnIsle
		}
		sb.WriteString(`,"isle":` + jsonIsland(peekIsland(isle), now))
	}
	sb.WriteString(`}`)
	return sb.String()
}

func jsonIsland(is *Island, now time.Time) string {
	var sb strings.Builder
	sb.WriteString(`{"owner":` + strconv.Quote(nameOf(is.Owner)) + `,"depotLevel":` + itoa(is.DepotLevel) + `,"depotCap":` + i64(depotCap[is.DepotLevel]) +
		`,"produce":` + jsonInts(is.Produce[0], is.Produce[1], is.Produce[2], is.Produce[3]) + `,"plots":[`)
	for i, p := range is.Plots {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"x":` + itoa(p.X) + `,"y":` + itoa(p.Y) + `,"crop":` + itoa(p.Crop) + `,"planted":` + ms(p.Planted) +
			`,"readyAt":` + ms(p.ReadyAt) + `,"watered":` + jsonBool(p.Watered) + `,"fertilized":` + jsonBool(p.Fertilized) + `}`)
	}
	sb.WriteString(`],"blocks":[`)
	for i, b := range is.Blocks {
		if i > 0 {
			sb.WriteString(",")
		}
		if b.Text != "" {
			sb.WriteString("[" + itoa(b.X) + "," + itoa(b.Y) + "," + itoa(b.Kind) + "," + strconv.Quote(b.Text) + "]")
		} else {
			sb.WriteString(jsonInts(int64(b.X), int64(b.Y), int64(b.Kind)))
		}
	}
	sb.WriteString(`]}`)
	return sb.String()
}

// farmsJSON lists every plot on everyone's land, so walkers see each other's crops.
func farmsJSON() string {
	var sb strings.Builder
	sb.WriteString("[")
	n := 0
	for _, p := range parcels {
		is, ok := islands[p.Owner]
		if !ok {
			continue
		}
		for _, q := range is.Plots {
			if n > 0 {
				sb.WriteString(",")
			}
			n++
			sb.WriteString("[" + itoa(q.X) + "," + itoa(q.Y) + "," + itoa(q.Crop) + "," + ms(q.Planted) + "," + ms(q.ReadyAt) + "," + jsonBool(q.Watered) + "]")
		}
	}
	sb.WriteString("]")
	return sb.String()
}

package lasttrain

import (
	"strconv"
	"strings"
)

type Occupancy struct {
	Segment int
	Slot    int
}

type Itinerary struct {
	Occupancies []Occupancy
}

type Train struct {
	Label          string
	Weight         int
	PreferredStart int
	Itineraries    []Itinerary
}

type Scenario struct {
	ID       int
	Name     string
	SegmentA string
	SegmentB string
	Owner    address
	Trains   []Train
}

type Run struct {
	ID             int
	ScenarioID     int
	Kind           string
	Segment        int
	From           int
	To             int
	ServedWeight   int
	TotalDelay     int
	Evaluated      int
	Choices        []int
	ChosenDelay    []int
}

var (
	scenarios   []*Scenario
	nextScenID  = 1
	runs        []*Run
	nextRunID   = 1
)

func getScenario(id int) *Scenario {
	for _, s := range scenarios {
		if s.ID == id {
			return s
		}
	}
	return nil
}

func getRun(id int) *Run {
	for _, r := range runs {
		if r.ID == id {
			return r
		}
	}
	return nil
}

func validNameChars(s string, maxLen int) bool {
	if len(s) < 1 || len(s) > maxLen {
		return false
	}
	for _, r := range s {
		if !((r >= 'A' && r <= 'Z') || (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == ' ' || r == '_' || r == '-') {
			return false
		}
	}
	return true
}

func validSegmentName(s string) bool {
	return validNameChars(s, 32)
}

func validScenarioName(s string) bool {
	return validNameChars(s, 48)
}

func validLabel(s string) bool {
	return validNameChars(s, 24)
}

func parseItinerary(s string) Itinerary {
	parts := strings.Split(s, ",")
	if len(parts) < 1 || len(parts) > 4 {
		panic("occupancy count invalid")
	}
	var occ []Occupancy
	seen := map[Occupancy]bool{}
	prev := -1
	for _, p := range parts {
		kv := strings.Split(p, ":")
		if len(kv) != 2 {
			panic("bad occupancy format")
		}
		seg, err := strconv.Atoi(kv[0])
		if err != nil {
			panic("bad segment")
		}
		slot, err := strconv.Atoi(kv[1])
		if err != nil {
			panic("bad slot")
		}
		if seg != 0 && seg != 1 {
			panic("segment out of range")
		}
		if slot < 0 || slot > 11 {
			panic("slot out of range")
		}
		o := Occupancy{seg, slot}
		if seen[o] {
			panic("duplicate occupancy")
		}
		seen[o] = true
		if slot <= prev {
			panic("slots not strictly increasing")
		}
		prev = slot
		occ = append(occ, o)
	}
	return Itinerary{occ}
}

func createScenarioInternal(owner address, name, segmentA, segmentB, trains string) int {
	if !validScenarioName(name) {
		panic("name invalid")
	}
	if !validSegmentName(segmentA) || !validSegmentName(segmentB) {
		panic("segment name invalid")
	}
	rows := strings.Split(trains, ";")
	if len(rows) < 1 || len(rows) > 6 {
		panic("train count invalid")
	}
	var tlist []Train
	for _, row := range rows {
		fields := strings.Split(row, "|")
		if len(fields) < 4 || len(fields) > 6 {
			panic("train field count invalid")
		}
		label := fields[0]
		if !validLabel(label) {
			panic("label invalid")
		}
		w, err := strconv.Atoi(fields[1])
		if err != nil {
			panic("weight parse error")
		}
		if w < 1 || w > 100 {
			panic("weight out of range")
		}
		ps, err := strconv.Atoi(fields[2])
		if err != nil {
			panic("preferredStart parse error")
		}
		if ps < 0 || ps > 11 {
			panic("preferredStart out of range")
		}
		itinCount := len(fields) - 3
		if itinCount < 1 || itinCount > 3 {
			panic("itinerary count invalid")
		}
		var its []Itinerary
		for i := 3; i < len(fields); i++ {
			its = append(its, parseItinerary(fields[i]))
		}
		tlist = append(tlist, Train{label, w, ps, its})
	}
	s := &Scenario{
		ID:       nextScenID,
		Name:     name,
		SegmentA: segmentA,
		SegmentB: segmentB,
		Owner:    owner,
		Trains:   tlist,
	}
	nextScenID++
	scenarios = append(scenarios, s)
	return s.ID
}

func CreateScenario(cur realm, name, segmentA, segmentB, trains string) int {
	return createScenarioInternal(cur.Previous().Address(), name, segmentA, segmentB, trains)
}

type solveState struct {
	trains       []Train
	masksA       [][]int
	masksB       [][]int
	delays       [][]int
	feasible     [][]bool
	suffixWeight []int
	choices      []int
	delayPer     []int
	bestChoices  []int
	bestDelayPer []int
	bestWeight   int
	bestDelay    int
	found        bool
	evaluated    int
}

func (st *solveState) dfs(idx, usedA, usedB, curWeight, curDelay int) {
	if idx == len(st.trains) {
		st.evaluated++
		if !st.found || curWeight > st.bestWeight ||
			(curWeight == st.bestWeight && curDelay < st.bestDelay) {
			st.found = true
			st.bestWeight = curWeight
			st.bestDelay = curDelay
			copy(st.bestChoices, st.choices)
			copy(st.bestDelayPer, st.delayPer)
		}
		return
	}
	if st.found {
		bound := curWeight + st.suffixWeight[idx]
		if bound < st.bestWeight {
			return
		}
		if bound == st.bestWeight && curDelay >= st.bestDelay {
			return
		}
	}
	t := st.trains[idx]
	for j := range t.Itineraries {
		if !st.feasible[idx][j] {
			continue
		}
		ma := st.masksA[idx][j]
		mb := st.masksB[idx][j]
		if (ma&usedA)|(mb&usedB) != 0 {
			continue
		}
		st.choices[idx] = j
		st.delayPer[idx] = st.delays[idx][j]
		st.dfs(idx+1, usedA|ma, usedB|mb, curWeight+t.Weight, curDelay+st.delays[idx][j])
	}
	st.choices[idx] = -1
	st.delayPer[idx] = 0
	st.dfs(idx+1, usedA, usedB, curWeight, curDelay)
}

func solve(scen *Scenario, closure bool, seg, from, to int) *Run {
	n := len(scen.Trains)
	st := &solveState{
		trains:       scen.Trains,
		masksA:       make([][]int, n),
		masksB:       make([][]int, n),
		delays:       make([][]int, n),
		feasible:     make([][]bool, n),
		suffixWeight: make([]int, n+1),
		choices:      make([]int, n),
		delayPer:     make([]int, n),
		bestChoices:  make([]int, n),
		bestDelayPer: make([]int, n),
	}
	for i := n - 1; i >= 0; i-- {
		st.suffixWeight[i] = st.suffixWeight[i+1] + scen.Trains[i].Weight
	}
	for i := 0; i < n; i++ {
		t := scen.Trains[i]
		m := len(t.Itineraries)
		st.masksA[i] = make([]int, m)
		st.masksB[i] = make([]int, m)
		st.delays[i] = make([]int, m)
		st.feasible[i] = make([]bool, m)
		for j := 0; j < m; j++ {
			ok := true
			for _, oc := range t.Itineraries[j].Occupancies {
				if closure && oc.Segment == seg && oc.Slot >= from && oc.Slot <= to {
					ok = false
					break
				}
				if oc.Segment == 0 {
					st.masksA[i][j] |= 1 << uint(oc.Slot)
				} else {
					st.masksB[i][j] |= 1 << uint(oc.Slot)
				}
			}
			st.feasible[i][j] = ok
			d := t.Itineraries[j].Occupancies[0].Slot - t.PreferredStart
			if d < 0 {
				d = 0
			}
			st.delays[i][j] = d
		}
	}
	st.dfs(0, 0, 0, 0, 0)
	kind := "baseline"
	rseg, rfrom, rto := -1, -1, -1
	if closure {
		kind = "closure"
		rseg, rfrom, rto = seg, from, to
	}
	r := &Run{
		ID:           nextRunID,
		ScenarioID:   scen.ID,
		Kind:         kind,
		Segment:      rseg,
		From:         rfrom,
		To:           rto,
		ServedWeight: st.bestWeight,
		TotalDelay:   st.bestDelay,
		Evaluated:    st.evaluated,
		Choices:      st.bestChoices,
		ChosenDelay:  st.bestDelayPer,
	}
	nextRunID++
	runs = append(runs, r)
	return r
}

func runBaselineInternal(owner address, scenarioID int) int {
	s := getScenario(scenarioID)
	if s == nil {
		panic("scenario not found")
	}
	if s.Owner != owner {
		panic("not owner")
	}
	r := solve(s, false, 0, 0, 0)
	return r.ID
}

func RunBaseline(cur realm, scenarioID int) int {
	return runBaselineInternal(cur.Previous().Address(), scenarioID)
}

func applyClosureInternal(owner address, scenarioID, segment, fromSlot, toSlot int) int {
	s := getScenario(scenarioID)
	if s == nil {
		panic("scenario not found")
	}
	if s.Owner != owner {
		panic("not owner")
	}
	if segment != 0 && segment != 1 {
		panic("segment invalid")
	}
	if fromSlot < 0 || fromSlot > 11 || toSlot < 0 || toSlot > 11 || fromSlot > toSlot {
		panic("slots invalid")
	}
	r := solve(s, true, segment, fromSlot, toSlot)
	return r.ID
}

func ApplyClosure(cur realm, scenarioID, segment, fromSlot, toSlot int) int {
	return applyClosureInternal(cur.Previous().Address(), scenarioID, segment, fromSlot, toSlot)
}

func itinString(it Itinerary) string {
	parts := make([]string, len(it.Occupancies))
	for i, o := range it.Occupancies {
		parts[i] = strconv.Itoa(o.Segment) + ":" + strconv.Itoa(o.Slot)
	}
	return strings.Join(parts, ",")
}

func BoardData() string {
	var lines []string
	for _, s := range scenarios {
		lines = append(lines, "S|"+strconv.Itoa(s.ID)+"|"+s.Name+"|"+s.SegmentA+"|"+s.SegmentB+"|"+s.Owner.String())
		for i, t := range s.Trains {
			its := make([]string, 3)
			for j := 0; j < 3; j++ {
				if j < len(t.Itineraries) {
					its[j] = itinString(t.Itineraries[j])
				} else {
					its[j] = "-"
				}
			}
			line := "T|" + strconv.Itoa(s.ID) + "|" + strconv.Itoa(i) + "|" + t.Label + "|" +
				strconv.Itoa(t.Weight) + "|" + strconv.Itoa(t.PreferredStart) + "|" +
				its[0] + "|" + its[1] + "|" + its[2]
			lines = append(lines, line)
		}
		for _, r := range runs {
			if r.ScenarioID != s.ID {
				continue
			}
			ch := make([]string, len(r.Choices))
			for i, c := range r.Choices {
				ch[i] = strconv.Itoa(c)
			}
			line := "R|" + strconv.Itoa(r.ID) + "|" + strconv.Itoa(r.ScenarioID) + "|" + r.Kind + "|" +
				strconv.Itoa(r.Segment) + "|" + strconv.Itoa(r.From) + "|" + strconv.Itoa(r.To) + "|" +
				strconv.Itoa(r.ServedWeight) + "|" + strconv.Itoa(r.TotalDelay) + "|" +
				strconv.Itoa(r.Evaluated) + "|" + strings.Join(ch, ",")
			lines = append(lines, line)
		}
	}
	return strings.Join(lines, "\n")
}

func sanitize(s string) string {
	var b strings.Builder
	for _, c := range s {
		if c == '|' || c == '<' || c == '>' || c == '`' || c == '\n' || c == '\r' {
			continue
		}
		b.WriteRune(c)
	}
	return b.String()
}

func latestRun(scenID int, kind string) *Run {
	var last *Run
	for _, r := range runs {
		if r.ScenarioID == scenID && r.Kind == kind {
			last = r
		}
	}
	return last
}

func Render(path string) string {
	if path == "data" {
		return BoardData()
	}
	var b strings.Builder
	b.WriteString("# Last Train\n\n")
	b.WriteString("Close a track segment and the realm searches every published itinerary assignment and stores the best timetable (most service weight, then least delay).\n\n")
	b.WriteString("Best among the published itineraries — not a full network optimizer.\n\n")
	for _, s := range scenarios {
		b.WriteString("## " + sanitize(s.Name) + "\n\n")
		b.WriteString("Segment 0: " + sanitize(s.SegmentA) + "  \n")
		b.WriteString("Segment 1: " + sanitize(s.SegmentB) + "\n\n")
		b.WriteString("| Train | Weight | Preferred | Itineraries count |\n")
		b.WriteString("| --- | --- | --- | --- |\n")
		for _, t := range s.Trains {
			b.WriteString("| " + sanitize(t.Label) + " | " + strconv.Itoa(t.Weight) + " | " +
				strconv.Itoa(t.PreferredStart) + " | " + strconv.Itoa(len(t.Itineraries)) + " |\n")
		}
		b.WriteString("\n")
		for _, kind := range []string{"baseline", "closure"} {
			r := latestRun(s.ID, kind)
			if r == nil {
				continue
			}
			b.WriteString("### " + kind + "\n\n")
			b.WriteString("Served weight: " + strconv.Itoa(r.ServedWeight) + "  \n")
			b.WriteString("Total delay: " + strconv.Itoa(r.TotalDelay) + "  \n")
			b.WriteString("Assignments evaluated: " + strconv.Itoa(r.Evaluated) + "\n\n")
			grid := [2][12]string{}
			for ti, c := range r.Choices {
				if c < 0 {
					continue
				}
				it := s.Trains[ti].Itineraries[c]
				for _, o := range it.Occupancies {
					grid[o.Segment][o.Slot] = s.Trains[ti].Label
				}
			}
			b.WriteString("| Segment | 06 | 07 | 08 | 09 | 10 | 11 | 12 | 13 | 14 | 15 | 16 | 17 |\n")
			b.WriteString("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |\n")
			segNames := []string{s.SegmentA, s.SegmentB}
			for seg := 0; seg < 2; seg++ {
				b.WriteString("| " + sanitize(segNames[seg]) + " ")
				for slot := 0; slot < 12; slot++ {
					cell := grid[seg][slot]
					if cell == "" && r.Kind == "closure" && r.Segment == seg && slot >= r.From && slot <= r.To {
						cell = "closed"
					}
					b.WriteString("| " + sanitize(cell) + " ")
				}
				b.WriteString("|\n")
			}
			b.WriteString("\n")
			var cancelled []string
			for ti, c := range r.Choices {
				if c < 0 {
					cancelled = append(cancelled, s.Trains[ti].Label)
				}
			}
			if len(cancelled) == 0 {
				b.WriteString("Cancelled: none\n\n")
			} else {
				san := make([]string, len(cancelled))
				for i, c := range cancelled {
					san[i] = sanitize(c)
				}
				b.WriteString("Cancelled: " + strings.Join(san, ", ") + "\n\n")
			}
		}
	}
	b.WriteString("---\n\n")
	b.WriteString("Reproduce: CreateScenario(cur, name, segA, segB, trains); RunBaseline(cur, id); ApplyClosure(cur, id, segment, from, to).\n")
	return b.String()
}

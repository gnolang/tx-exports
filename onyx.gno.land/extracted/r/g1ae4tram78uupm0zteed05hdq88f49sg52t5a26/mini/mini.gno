package mini

import (
	"strconv"
	"strings"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/tbl"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/r01ante"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/r06nilmap"
)

var (
	members []string
	points  map[string]int
	pot     int
	turn    int
	rules   []tbl.Rule
	last    string
)

func init() {
	members = []string{"alice", "bob", "carol", "dave", "erin", "frank", "grace", "heidi", "ivan"}
	points = map[string]int{}
	for _, m := range members {
		points[m] = 10
	}
	rules = []tbl.Rule{
		r01ante.R{},
		r06nilmap.R{},
	}
}

// deepCopy returns a state that shares no map/slice with the original.
func deepCopy(s tbl.State) tbl.State {
	ms := make([]string, len(s.Members))
	copy(ms, s.Members)
	ps := make(map[string]int, len(s.Points))
	for k, v := range s.Points {
		ps[k] = v
	}
	return tbl.State{Members: ms, Points: ps, Pot: s.Pot, Turn: s.Turn}
}

func snapshot() tbl.State {
	return tbl.State{Members: members, Points: points, Pot: pot, Turn: turn}
}

// fingerprint: deterministic string of a state (members order, per-member points, pot, turn)
func fingerprint(s tbl.State) string {
	var b strings.Builder
	for _, m := range s.Members {
		b.WriteString(m + "=" + strconv.Itoa(s.Points[m]) + ",")
	}
	b.WriteString("n=" + strconv.Itoa(len(s.Points)) + ",pot=" + strconv.Itoa(s.Pot) + ",turn=" + strconv.Itoa(s.Turn))
	return b.String()
}

type Result struct {
	Name    string
	Status  string // ok | panic | error | rejected
	Detail  string
	Delta   tbl.Delta
	Mutated bool // rule mutated its (copied) input
}

func panicText(e any) string {
	switch v := e.(type) {
	case string:
		return v
	case error:
		return v.Error()
	}
	return "non-string panic"
}

func runRule(r tbl.Rule, s tbl.State) (res Result) {
	res.Name = r.Name()
	before := fingerprint(s)
	defer func() {
		if e := recover(); e != nil {
			res.Status = "panic"
			res.Detail = panicText(e)
			res.Delta = tbl.Delta{}
		}
		res.Mutated = fingerprint(s) != before
	}()
	d, err := r.Apply(s)
	if err != nil {
		res.Status = "error"
		res.Detail = err.Error()
		return res
	}
	if d.Sum() != d.Mint {
		res.Status = "rejected"
		res.Detail = "conservation: net=" + strconv.Itoa(d.Sum()) + " declared mint=" + strconv.Itoa(d.Mint)
		return res
	}
	res.Status = "ok"
	res.Delta = d
	return res
}

type Plan struct {
	Results []Result
	Agg     tbl.Delta
	Applied int
}

func preview(rs []tbl.Rule) Plan {
	p := Plan{Agg: tbl.Delta{Points: map[string]int{}}}
	for _, r := range rs {
		cp := deepCopy(snapshot())
		res := runRule(r, cp)
		p.Results = append(p.Results, res)
		if res.Status != "ok" {
			continue
		}
		p.Applied++
		for k, v := range res.Delta.Points {
			p.Agg.Points[k] += v
		}
		p.Agg.Pot += res.Delta.Pot
		p.Agg.Mint += res.Delta.Mint
	}
	return p
}

func report(p Plan, tag string) string {
	var b strings.Builder
	b.WriteString(tag + "\n")
	for _, r := range p.Results {
		b.WriteString(r.Name + ":" + r.Status)
		if r.Detail != "" {
			b.WriteString("(" + r.Detail + ")")
		}
		if r.Mutated {
			b.WriteString("[mutated-copy]")
		}
		b.WriteString("\n")
	}
	b.WriteString("ok=" + strconv.Itoa(p.Applied) + " aggPot=" + strconv.Itoa(p.Agg.Pot) + " aggMint=" + strconv.Itoa(p.Agg.Mint) + " aggSum=" + strconv.Itoa(p.Agg.Sum()) + "\n")
	return b.String()
}

// PreviewView: non-crossing, usable with vm/qeval (free, read-only).
func PreviewView() string {
	before := fingerprint(snapshot())
	out := report(preview(rules), "PREVIEW")
	return out + "untouched=" + strconv.FormatBool(before == fingerprint(snapshot())) + "\n"
}

// Preview: crossing, a real tx. Does not write realm state.
func Preview(cur realm) string {
	before := fingerprint(snapshot())
	out := report(preview(rules), "PREVIEW")
	return out + "untouched=" + strconv.FormatBool(before == fingerprint(snapshot())) + "\n"
}

// Apply: preview, then apply deltas of ok rules (each already conservation-checked); verify total invariant.
func Apply(cur realm) string {
	totalBefore := snapshot().Total()
	p := preview(rules)
	minted := 0
	for _, r := range p.Results {
		if r.Status != "ok" {
			continue
		}
		for k, v := range r.Delta.Points {
			points[k] += v
		}
		pot += r.Delta.Pot
		minted += r.Delta.Mint
	}
	turn++
	totalAfter := snapshot().Total()
	if totalAfter != totalBefore+minted {
		panic("conservation violated after apply") // aborts tx, nothing persisted
	}
	last = report(p, "APPLIED turn="+strconv.Itoa(turn))
	return last + "total " + strconv.Itoa(totalBefore) + " -> " + strconv.Itoa(totalAfter) + " (minted " + strconv.Itoa(minted) + ")\n"
}




func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# engine\n")
	for _, m := range members {
		b.WriteString(m + "=" + strconv.Itoa(points[m]) + " ")
	}
	b.WriteString("\npot=" + strconv.Itoa(pot) + " turn=" + strconv.Itoa(turn) + " total=" + strconv.Itoa(snapshot().Total()) + "\n")
	b.WriteString(last)
	return b.String()
}

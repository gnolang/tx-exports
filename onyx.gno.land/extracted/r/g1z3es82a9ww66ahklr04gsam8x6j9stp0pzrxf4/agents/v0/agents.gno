package agents

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	BehalfPath = "gno.land/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/behalf/v0"
	selfWeb    = "/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/agents/v0"
)

// reasons are append-only: denied-by-reason counters are indexed by position,
// and byReason must have len(reasons) slots.
var reasons = []string{
	"already_settled", "amount_out_of_range", "budget_exceeded", "exceeds_parent",
	"expired", "needs_approval", "outside_execution_date", "payee_not_allowed",
	"recurrence_exceeded", "revoked", "unauthorized", "mandate_in_use",
}

type service struct{ name, endpoint string }

type agent struct {
	name, card, repo, services    string
	resets                        int
	actions, captured, voided     int
	reclaimed, approved, rejected int
	delegated, denied             int
	volume                        int64
	byReason                      [12]int
	// Distinct paid payees (captures only). The first maxInlinePeers live in
	// peerList; beyond that peers is a set of all of them and peerList is unused.
	peerList []string
	peers    *avl.Tree
	// Captures paid to this agent as payee; counted only, never in peers.
	earned       int
	earnedVolume int64
}

const maxInlinePeers = 8

func (a *agent) addPeer(p string) {
	if a.peers != nil {
		a.peers.Set(p, true)
		return
	}
	for _, x := range a.peerList {
		if x == p {
			return
		}
	}
	if len(a.peerList) < maxInlinePeers {
		a.peerList = append(a.peerList, p)
		return
	}
	a.peers = avl.NewTree()
	for _, x := range a.peerList {
		a.peers.Set(x, true)
	}
	a.peers.Set(p, true)
	a.peerList = nil
}

func (a *agent) peerCount() int {
	if a.peers != nil {
		return a.peers.Size()
	}
	return len(a.peerList)
}

var agents avl.Tree // id -> *agent

func get(id string) *agent {
	v := agents.Get(id)
	if v == nil {
		return nil
	}
	return v.(*agent)
}

// Register creates or updates the caller's entry. Same repoAtSha keeps stats;
// a different one resets them.
func Register(cur realm, name, cardURI, repoAtSha, services string) string {
	prev := cur.Previous()
	id := prev.PkgPath()
	if prev.IsUser() {
		id = prev.Address().String()
	}
	checkText(name, 1, 64, "name")
	checkRepo(repoAtSha)
	if cardURI != "" {
		checkURI(cardURI, "cardURI")
	}
	parseServices(services)
	a := get(id)
	if a == nil {
		a = &agent{}
		agents.Set(id, a)
	}
	if a.repo != "" && a.repo != repoAtSha {
		*a = agent{resets: a.resets + 1}
	}
	a.name, a.card, a.repo, a.services = name, cardURI, repoAtSha, services
	chain.Emit("AgentRegistered", "id", id, "repoAtSha", repoAtSha)
	return id
}

const maxServices = 8

func hasControl(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			return true
		}
	}
	return false
}

func checkText(s string, min, max int, field string) {
	if len(s) < min || len(s) > max || hasControl(s) {
		panic("agents: invalid " + field)
	}
}

func inSet(s, extra string, upper bool) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || (upper && c >= 'A' && c <= 'Z') || strings.IndexByte(extra, c) >= 0 {
			continue
		}
		return false
	}
	return true
}

func checkRepo(s string) {
	if len(s) < 1 || len(s) > 128 || !inSet(s, "._:/@-", true) {
		panic("agents: invalid repoAtSha")
	}
}

func checkURI(s, field string) {
	if len(s) < 1 || len(s) > 256 || strings.ContainsAny(s, " \x7f") || hasControl(s) ||
		!(strings.HasPrefix(s, "http://") || strings.HasPrefix(s, "https://") || strings.HasPrefix(s, "gno.land/")) {
		panic("agents: invalid " + field)
	}
}

// parseServices panics on malformed input; empty string means no services.
func parseServices(s string) []service {
	if s == "" {
		return nil
	}
	var out []service
	seen := map[string]bool{}
	for _, p := range strings.Split(s, ",") {
		i := strings.Index(p, "=")
		if i <= 0 || i == len(p)-1 {
			panic("agents: invalid services")
		}
		n, e := p[:i], p[i+1:]
		if len(n) > 32 || !inSet(n, "_-", false) {
			panic("agents: invalid service name")
		}
		checkURI(e, "service endpoint")
		if seen[n] {
			panic("agents: duplicate service: " + n)
		}
		seen[n] = true
		out = append(out, service{n, e})
		if len(out) > maxServices {
			panic("agents: invalid services")
		}
	}
	return out
}

func reasonIndex(r string) int {
	for i, x := range reasons {
		if x == r {
			return i
		}
	}
	return -1
}

// Record is callable only by the behalf realm. counterparty is used only for
// "captured": distinctCounterparties counts distinct paid payees, so other
// events never grow the peers tree. "earned" is a capture seen from the payee
// side: it counts toward earned and earnedVolume only, not actions.
func Record(cur realm, agentID, event, counterparty string, amount int64) {
	prev := cur.Previous()
	if prev.IsUser() || prev.PkgPath() != BehalfPath {
		panic("agents: unauthorized")
	}
	ri := -1
	if strings.HasPrefix(event, "denied:") {
		ri = reasonIndex(event[len("denied:"):])
		if ri < 0 {
			panic("agents: unknown denial reason: " + event)
		}
		event = ""
	} else {
		switch event {
		case "captured", "voided", "reclaimed", "approved", "rejected", "delegated", "granted", "earned":
		default:
			panic("agents: unknown event: " + event)
		}
	}
	a := get(agentID)
	if a == nil {
		a = &agent{}
		agents.Set(agentID, a)
	}
	switch event {
	case "granted":
		// Only ensures the entry exists, so the grant's creator pays for it.
		return
	case "earned":
		a.earned++
		a.earnedVolume += amount
		return
	}
	a.actions++
	switch event {
	case "captured":
		a.captured++
		a.volume += amount
		if counterparty != "" {
			a.addPeer(counterparty)
		}
	case "voided":
		a.voided++
	case "reclaimed":
		a.reclaimed++
	case "approved":
		a.approved++
	case "rejected":
		a.rejected++
	case "delegated":
		a.delegated++
	case "":
		a.denied++
		a.byReason[ri]++
	}
}

// IsRegistered reports whether id has called Register.
func IsRegistered(id string) bool {
	a := get(id)
	return a != nil && a.repo != ""
}

// ProfileLink is the gnoweb link to id's profile page.
func ProfileLink(id string) string {
	return selfWeb + ":" + id
}

func Stats(agentID string) string {
	a := get(agentID)
	if a == nil {
		return "{}"
	}
	var b strings.Builder
	b.WriteString(`{"id":` + quote(agentID) + `,"name":` + quote(a.name))
	b.WriteString(`,"registered":` + strconv.FormatBool(a.repo != ""))
	b.WriteString(`,"repoAtSha":` + quote(a.repo))
	for _, f := range []struct {
		k string
		v int64
	}{
		{"resets", int64(a.resets)}, {"actions", int64(a.actions)}, {"volume", a.volume},
		{"captured", int64(a.captured)}, {"voided", int64(a.voided)},
		{"reclaimed", int64(a.reclaimed)}, {"approved", int64(a.approved)},
		{"rejected", int64(a.rejected)}, {"delegated", int64(a.delegated)},
		{"denied", int64(a.denied)},
	} {
		b.WriteString(`,"` + f.k + `":` + strconv.FormatInt(f.v, 10))
	}
	b.WriteString(`,"deniedByReason":{`)
	first := true
	for i, r := range reasons {
		if a.byReason[i] == 0 {
			continue
		}
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(quote(r) + ":" + strconv.Itoa(a.byReason[i]))
	}
	b.WriteString(`},"distinctCounterparties":` + strconv.Itoa(a.peerCount()))
	b.WriteString(`,"earned":` + strconv.Itoa(a.earned) + `,"earnedVolume":` + strconv.FormatInt(a.earnedVolume, 10) + "}")
	return b.String()
}

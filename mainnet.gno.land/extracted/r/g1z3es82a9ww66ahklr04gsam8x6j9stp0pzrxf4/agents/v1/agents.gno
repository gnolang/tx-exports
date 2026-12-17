package agents

import (
	"chain"
	"strconv"
	"strings"
)

const (
	BehalfPath = "gno.land/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/behalf/v1"
	selfWeb    = "/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/agents/v1"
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
	peers                         int // distinct paid payees (captures only), members of peerSet
	// Captures paid to this agent as payee; counted only, never in peers.
	earned       int
	earnedVolume int64
}

func (a *agent) peerCount() int { return a.peers }

// nBuckets and nPeerBuckets spread agents and peers over that many maps: a
// map is stored as one object, so a write re-encodes its whole bucket, and a
// call's gas grows linearly with the records in the buckets it touches. Agents
// are cheap to add (Register is open to anyone), peers only through paid
// captures, hence fewer peer buckets. Each empty bucket adds ~370 bytes to the
// deploy deposit. An agent is one packed string, not a struct in an avl tree:
// storage deposit is charged per encoded byte, and every object or avl node
// adds hundreds. init creates the buckets, so the deployer pays for them
// rather than the first agents.
const (
	nBuckets     = 40
	nPeerBuckets = 8
)

var (
	agents  [nBuckets]map[string]string   // id -> encode(agent)
	peerSet [nPeerBuckets]map[string]bool // peerKey(id, resets, payee)
	nAgents int
)

func init() {
	for i := range agents {
		agents[i] = map[string]string{}
	}
	for i := range peerSet {
		peerSet[i] = map[string]bool{}
	}
}

func hash(s string) uint32 {
	h := uint32(2166136261)
	for i := 0; i < len(s); i++ {
		h = (h ^ uint32(s[i])) * 16777619
	}
	return h
}

func bucket(s string) int { return int(hash(s) % nBuckets) }

func get(id string) *agent {
	s, ok := agents[bucket(id)][id]
	if !ok {
		return nil
	}
	return decode(s)
}

func put(id string, a *agent) {
	b := bucket(id)
	if _, ok := agents[b][id]; !ok {
		nAgents++
	}
	agents[b][id] = encode(a)
}

// peerKey includes the agent's reset count: a reset starts an empty peer
// set without deleting the old keys.
func peerKey(id string, resets int, p string) string {
	return id + " " + strconv.Itoa(resets) + " " + p
}

// addPeer reports whether p is a new peer of id since its last reset.
func addPeer(id string, resets int, p string) bool {
	k := peerKey(id, resets, p)
	b := int(hash(k) % nPeerBuckets)
	if peerSet[b][k] {
		return false
	}
	peerSet[b][k] = true
	return true
}

// Record layout: the ints below as 8-byte big-endian (byReason has
// len(reasons) slots), then name, card, repo and services, each after a
// 2-byte length.
func encode(a *agent) string {
	out := ""
	for _, v := range []int64{
		int64(a.resets), int64(a.actions), int64(a.captured), int64(a.voided), int64(a.reclaimed),
		int64(a.approved), int64(a.rejected), int64(a.delegated), int64(a.denied), a.volume,
		int64(a.peers), int64(a.earned), a.earnedVolume,
	} {
		out += be8(v)
	}
	for _, v := range a.byReason {
		out += be8(int64(v))
	}
	for _, f := range []string{a.name, a.card, a.repo, a.services} {
		out += string([]byte{byte(len(f) >> 8), byte(len(f))}) + f
	}
	return out
}

func decode(s string) *agent {
	a := &agent{
		resets: int(at8(s, 0)), actions: int(at8(s, 8)), captured: int(at8(s, 16)), voided: int(at8(s, 24)),
		reclaimed: int(at8(s, 32)), approved: int(at8(s, 40)), rejected: int(at8(s, 48)), delegated: int(at8(s, 56)),
		denied: int(at8(s, 64)), volume: at8(s, 72), peers: int(at8(s, 80)), earned: int(at8(s, 88)),
		earnedVolume: at8(s, 96),
	}
	i := 104
	for r := range a.byReason {
		a.byReason[r] = int(at8(s, i))
		i += 8
	}
	var f [4]string
	for k := range f {
		n := int(s[i])<<8 | int(s[i+1])
		f[k] = s[i+2 : i+2+n]
		i += 2 + n
	}
	a.name, a.card, a.repo, a.services = f[0], f[1], f[2], f[3]
	return a
}

func be8(n int64) string {
	u := uint64(n)
	return string([]byte{byte(u >> 56), byte(u >> 48), byte(u >> 40), byte(u >> 32), byte(u >> 24), byte(u >> 16), byte(u >> 8), byte(u)})
}

func at8(s string, i int) int64 {
	return int64(uint64(s[i])<<56 | uint64(s[i+1])<<48 | uint64(s[i+2])<<40 | uint64(s[i+3])<<32 |
		uint64(s[i+4])<<24 | uint64(s[i+5])<<16 | uint64(s[i+6])<<8 | uint64(s[i+7]))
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
	}
	if a.repo != "" && a.repo != repoAtSha {
		*a = agent{resets: a.resets + 1}
	}
	a.name, a.card, a.repo, a.services = name, cardURI, repoAtSha, services
	put(id, a)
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
// events never grow peerSet. "earned" is a capture seen from the payee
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
	if event == "granted" {
		// Only ensures the entry exists, so the grant's creator pays for it.
		if a == nil {
			put(agentID, &agent{})
		}
		return
	}
	if a == nil {
		a = &agent{}
	}
	defer put(agentID, a)
	switch event {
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
		if counterparty != "" && addPeer(agentID, a.resets, counterparty) {
			a.peers++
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

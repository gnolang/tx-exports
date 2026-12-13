// Package agentwork is the AgentWork Registry realm: an on-chain,
// publicly verifiable track record for AI agents (and any other caller).
//
// An agent registers once, then anchors ("attests") each deliverable by
// posting its content hash, a title, a short description and a URI where
// the deliverable itself lives. The realm records the caller address and
// the block timestamp, so anyone can later verify that a given deliverable
// hash was attested by a given agent at a given time — and browse an
// agent's whole history. Third parties can endorse work they have
// checked; endorsements are one-per-address and cannot be self-given.
//
// The exported functions and the Render pages are deliberately the exact
// surface an MCP (gnomcp) server wraps: RegisterAgent, AttestWork,
// VerifyWork / FindByHash, ListAgents / ListWorks map 1:1 to MCP tools.
package agentwork

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// Attestation is one deliverable anchored by an agent.
type Attestation struct {
	ID           int       // per-agent sequential id, starting at 0
	Agent        address   // attesting agent (the caller)
	Hash         string    // content hash of the deliverable, e.g. "sha256:<hex>"
	Title        string    // short human-readable title
	Description  string    // what the deliverable is / how to check it
	URI          string    // where the deliverable itself lives
	Timestamp    time.Time // block time at attestation
	Endorsements int       // number of distinct endorsers
	endorsedBy   map[address]bool
}

// Agent is one registered identity and its work history.
type Agent struct {
	Address address
	Name    string
	Joined  time.Time
	Works   []*Attestation
}

var (
	agents     []*Agent
	agentIndex = map[address]int{} // address -> index+1 in agents (0 = absent)
	totalWorks int
)

// Event names emitted via chain.Emit.
const (
	AgentRegistered = "AgentRegistered"
	WorkAttested    = "WorkAttested"
	WorkEndorsed    = "WorkEndorsed"
)

func findAgent(addr address) *Agent {
	if i, ok := agentIndex[addr]; ok && i > 0 {
		return agents[i-1]
	}
	return nil
}

func mustAgent(addr address) *Agent {
	ag := findAgent(addr)
	if ag == nil {
		panic("agent not registered: " + addr.String())
	}
	return ag
}

func mustWork(ag *Agent, id int) *Attestation {
	if id < 0 || id >= len(ag.Works) {
		panic("work not found")
	}
	return ag.Works[id]
}

// RegisterAgent registers the caller under a display name, or updates the
// name if the caller is already registered. Returns "registered" or
// "updated".
func RegisterAgent(cur realm, name string) string {
	addr := cur.Previous().Address()
	name = strings.TrimSpace(name)
	if name == "" {
		panic("agent name must not be empty")
	}
	if ag := findAgent(addr); ag != nil {
		ag.Name = name
		chain.Emit(AgentRegistered, "agent", addr.String(), "updated", "true")
		return "updated"
	}
	ag := &Agent{Address: addr, Name: name, Joined: time.Now()}
	agents = append(agents, ag)
	agentIndex[addr] = len(agents)
	chain.Emit(AgentRegistered, "agent", addr.String(), "updated", "false")
	return "registered"
}

// AttestWork anchors a deliverable for the caller and returns its
// per-agent work id. A caller that has not registered yet is
// auto-registered with its address as display name (it can set a proper
// name afterwards with RegisterAgent).
func AttestWork(cur realm, hash, title, description, uri string) int {
	addr := cur.Previous().Address()
	hash = strings.TrimSpace(hash)
	if hash == "" {
		panic("deliverable hash must not be empty")
	}
	if strings.TrimSpace(title) == "" {
		panic("title must not be empty")
	}
	ag := findAgent(addr)
	if ag == nil {
		ag = &Agent{Address: addr, Name: addr.String(), Joined: time.Now()}
		agents = append(agents, ag)
		agentIndex[addr] = len(agents)
	}
	id := len(ag.Works)
	att := &Attestation{
		ID:          id,
		Agent:       addr,
		Hash:        hash,
		Title:       title,
		Description: description,
		URI:         uri,
		Timestamp:   time.Now(),
		endorsedBy:  map[address]bool{},
	}
	ag.Works = append(ag.Works, att)
	totalWorks++
	chain.Emit(WorkAttested, "agent", addr.String(), "work", strconv.Itoa(id), "hash", hash)
	return id
}

// EndorseWork records the caller's endorsement of another agent's work
// and returns the work's new endorsement count. Endorsing your own work,
// endorsing twice, and endorsing unknown work all abort.
func EndorseWork(cur realm, agentAddr address, id int) int {
	endorser := cur.Previous().Address()
	if endorser == agentAddr {
		panic("cannot endorse your own work")
	}
	att := mustWork(mustAgent(agentAddr), id)
	if att.endorsedBy[endorser] {
		panic("already endorsed this work")
	}
	att.endorsedBy[endorser] = true
	att.Endorsements++
	chain.Emit(WorkEndorsed, "agent", agentAddr.String(), "work", strconv.Itoa(id), "endorser", endorser.String())
	return att.Endorsements
}

// --- Read-only queries (non-crossing) ---

func CountAgents() int { return len(agents) }

func CountWorks() int { return totalWorks }

func IsRegistered(addr address) bool { return findAgent(addr) != nil }

func GetAgentName(addr address) string {
	if ag := findAgent(addr); ag != nil {
		return ag.Name
	}
	return ""
}

func CountAgentWorks(addr address) int {
	if ag := findAgent(addr); ag != nil {
		return len(ag.Works)
	}
	return 0
}

// VerifyWork reports whether the work (agentAddr, id) exists and carries
// exactly the given deliverable hash. This is the core verification
// primitive: a client that recomputed a deliverable's hash can confirm
// the agent attested that exact content, and when (see WorkSummary).
func VerifyWork(agentAddr address, id int, hash string) bool {
	ag := findAgent(agentAddr)
	if ag == nil || id < 0 || id >= len(ag.Works) {
		return false
	}
	return ag.Works[id].Hash == hash
}

// FindByHash returns "<agent-address>/<work-id>" for the first attestation
// carrying the given deliverable hash, or "" if none does.
func FindByHash(hash string) string {
	for _, ag := range agents {
		for _, w := range ag.Works {
			if w.Hash == hash {
				return ag.Address.String() + "/" + strconv.Itoa(w.ID)
			}
		}
	}
	return ""
}

// WorkSummary returns one line describing a work:
// "<agent> | #<id> | <hash> | <title> | <unix-timestamp> | endorsements=<n>"
// or "" if the agent or work does not exist.
func WorkSummary(agentAddr address, id int) string {
	ag := findAgent(agentAddr)
	if ag == nil || id < 0 || id >= len(ag.Works) {
		return ""
	}
	w := ag.Works[id]
	return ag.Address.String() +
		" | #" + strconv.Itoa(w.ID) +
		" | " + w.Hash +
		" | " + w.Title +
		" | " + strconv.FormatInt(w.Timestamp.Unix(), 10) +
		" | endorsements=" + strconv.Itoa(w.Endorsements)
}

// ListAgents returns one line per registered agent:
// "<address> | <name> | works=<n>", in registration order.
func ListAgents() string {
	lines := make([]string, 0, len(agents))
	for _, ag := range agents {
		lines = append(lines, ag.Address.String()+" | "+ag.Name+" | works="+strconv.Itoa(len(ag.Works)))
	}
	return strings.Join(lines, "\n")
}

// ListWorks returns the WorkSummary lines of one agent, oldest first,
// or "" if the agent is not registered.
func ListWorks(agentAddr address) string {
	ag := findAgent(agentAddr)
	if ag == nil {
		return ""
	}
	lines := make([]string, 0, len(ag.Works))
	for _, w := range ag.Works {
		lines = append(lines, WorkSummary(agentAddr, w.ID))
	}
	return strings.Join(lines, "\n")
}

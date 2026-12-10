// Package agentregistry is a minimal consumer realm for ProofGo. It lets a
// user or realm register an agent identity, then records that agent's work in
// ProofGo through an explicit cross-realm call.
package agentregistry

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	proofgo "gno.land/r/g1708fdp574kxjzpthdgy5upj9gjsr9eh4wz5r9y/proofgo/v2"
)

const maxAgentNameLength = 80

const (
	EventAgentRegistered = "ProofGoAgentRegistered"
	EventAgentWorkLogged = "ProofGoAgentWorkLogged"
)

type AgentProfile struct {
	Owner         address
	OwnerPkgPath  string
	Name          string
	CreatedAt     int64
	CreatedHeight int64
}

var (
	agents    = avl.NewTree() // owner address -> *AgentProfile
	agentWork = avl.NewTree() // owner address + ":" + zero-padded proofgo record id -> uint64 record id
)

func RegisterAgent(cur realm, name string) {
	validateAgentName(name)

	previous := cur.Previous()
	owner := previous.Address()
	key := owner.String()
	if agents.Has(key) {
		panic("agent is already registered for this owner")
	}

	now := time.Now()
	profile := &AgentProfile{
		Owner:         owner,
		OwnerPkgPath:  previous.PkgPath(),
		Name:          name,
		CreatedAt:     now.Unix(),
		CreatedHeight: runtime.ChainHeight(),
	}
	agents.Set(key, profile)

	chain.Emit(
		EventAgentRegistered,
		"owner", owner.String(),
		"owner_pkg_path", previous.PkgPath(),
	)
}

func RegisterAgentWork(cur realm, artifactURI, artifactHash, evidenceURI, evidenceHash, summary string) uint64 {
	owner := cur.Previous().Address()
	mustAgent(owner)

	agentIdentity := cur.Sub("agent/" + owner.String())
	recordID := proofgo.RegisterWork(cross(agentIdentity), artifactURI, artifactHash, evidenceURI, evidenceHash, summary)
	agentWork.Set(agentWorkKey(owner, recordID), recordID)

	chain.Emit(
		EventAgentWorkLogged,
		"owner", owner.String(),
		"record_id", strconv.FormatUint(recordID, 10),
		"artifact_hash", artifactHash,
	)
	return recordID
}

func GetAgent(owner address) (AgentProfile, bool) {
	value := agents.Get(owner.String())
	if value == nil {
		return AgentProfile{}, false
	}
	profile := value.(*AgentProfile)
	return *profile, true
}

func GetAgentWorkIDs(owner address) []uint64 {
	ids := []uint64{}
	prefix := owner.String() + ":"
	agentWork.Iterate(prefix, owner.String()+";", func(_ string, value any) bool {
		ids = append(ids, value.(uint64))
		return false
	})
	return ids
}

func Stats() (agentCount, workReferenceCount int) {
	return agents.Size(), agentWork.Size()
}

func mustAgent(owner address) *AgentProfile {
	value := agents.Get(owner.String())
	if value == nil {
		panic("agent is not registered for this owner")
	}
	return value.(*AgentProfile)
}

func agentWorkKey(owner address, recordID uint64) string {
	return owner.String() + ":" + recordKey(recordID)
}

func recordKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) > 20 {
		panic("record id overflow")
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func validateAgentName(name string) {
	if name == "" {
		panic("agent name is required")
	}
	if len(name) > maxAgentNameLength {
		panic("agent name is too long")
	}
	if strings.TrimSpace(name) != name {
		panic("agent name must not have leading or trailing whitespace")
	}
	for _, c := range name {
		if c < ' ' || c == 0x7f {
			panic("agent name must not contain control characters")
		}
	}
}

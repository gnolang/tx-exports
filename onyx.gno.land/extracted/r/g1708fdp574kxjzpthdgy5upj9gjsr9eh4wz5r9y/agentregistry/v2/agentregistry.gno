// Package agentregistry is a multi-agent consumer realm for ProofGo. It lets
// one owner operate multiple stable agent identities, then records each
// agent's work in ProofGo through an explicit cross-realm call.
package agentregistry

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	proofgo "gno.land/r/g1708fdp574kxjzpthdgy5upj9gjsr9eh4wz5r9y/proofgo/v3"
)

const (
	maxAgentNameLength = 80
	maxAgentIDLength   = 40
	maxListLimit       = 100
)

const (
	EventAgentRegistered = "ProofGoAgentRegistered"
	EventAgentWorkLogged = "ProofGoAgentWorkLogged"
)

type AgentProfile struct {
	Owner         address
	OwnerPkgPath  string
	AgentID       string
	Name          string
	IdentityPath  string
	CreatedAt     int64
	CreatedHeight int64
}

var (
	nextAgentSequence uint64
	agents            = avl.NewTree() // owner + ":" + agent id -> *AgentProfile
	agentOrder        = avl.NewTree() // zero-padded insertion sequence -> agent key
	agentWork         = avl.NewTree() // agent key + ":" + zero-padded proofgo record id -> uint64 record id
)

// RegisterAgent creates one named agent identity for the caller. The same
// owner may operate multiple agents, but each owner-scoped agent ID can only
// be registered once.
func RegisterAgent(cur realm, agentID, name string) {
	validateAgentID(agentID)
	validateAgentName(name)

	previous := cur.Previous()
	owner := previous.Address()
	key := agentKey(owner, agentID)
	if agents.Has(key) {
		panic("agent ID is already registered for this owner")
	}

	now := time.Now()
	identityPath := "agent/" + owner.String() + "/" + agentID
	profile := &AgentProfile{
		Owner:         owner,
		OwnerPkgPath:  previous.PkgPath(),
		AgentID:       agentID,
		Name:          name,
		IdentityPath:  identityPath,
		CreatedAt:     now.Unix(),
		CreatedHeight: runtime.ChainHeight(),
	}
	agents.Set(key, profile)
	nextAgentSequence++
	agentOrder.Set(recordKey(nextAgentSequence), key)

	chain.Emit(
		EventAgentRegistered,
		"owner", owner.String(),
		"agent_id", agentID,
		"owner_pkg_path", previous.PkgPath(),
	)
}

// RegisterAgentWork anchors work in ProofGo using a stable agent-specific
// sub-realm identity rather than the owner's account address.
func RegisterAgentWork(cur realm, agentID, artifactURI, artifactHash, evidenceURI, evidenceHash, summary string) uint64 {
	owner := cur.Previous().Address()
	profile := mustAgent(owner, agentID)

	agentIdentity := cur.Sub(profile.IdentityPath)
	recordID := proofgo.RegisterWork(cross(agentIdentity), artifactURI, artifactHash, evidenceURI, evidenceHash, summary)
	agentWork.Set(agentWorkKey(agentKey(owner, agentID), recordID), recordID)

	chain.Emit(
		EventAgentWorkLogged,
		"owner", owner.String(),
		"agent_id", agentID,
		"record_id", strconv.FormatUint(recordID, 10),
		"artifact_hash", artifactHash,
	)
	return recordID
}

// RegisterAgentWorkWithType is the metadata-complete variant for ProofGo v3.
// Evidence mirror URIs use a pipe-separated list in the underlying v3 record.
func RegisterAgentWorkWithType(cur realm, agentID, artifactURI, artifactHash, artifactHashAlgorithm, artifactType, evidenceURI, evidenceHash, evidenceMirrorURIs, summary string) uint64 {
	owner := cur.Previous().Address()
	profile := mustAgent(owner, agentID)

	agentIdentity := cur.Sub(profile.IdentityPath)
	recordID := proofgo.RegisterWorkWithType(cross(agentIdentity), artifactURI, artifactHash, artifactHashAlgorithm, artifactType, evidenceURI, evidenceHash, evidenceMirrorURIs, summary)
	agentWork.Set(agentWorkKey(agentKey(owner, agentID), recordID), recordID)

	chain.Emit(
		EventAgentWorkLogged,
		"owner", owner.String(),
		"agent_id", agentID,
		"record_id", strconv.FormatUint(recordID, 10),
		"artifact_hash", artifactHash,
	)
	return recordID
}

func GetAgent(owner address, agentID string) (AgentProfile, bool) {
	value := agents.Get(agentKey(owner, agentID))
	if value == nil {
		return AgentProfile{}, false
	}
	profile := value.(*AgentProfile)
	return *profile, true
}

func GetAgentWorkIDs(owner address, agentID string) []uint64 {
	ids := []uint64{}
	prefix := agentKey(owner, agentID) + ":"
	agentWork.Iterate(prefix, agentKey(owner, agentID)+";", func(_ string, value any) bool {
		ids = append(ids, value.(uint64))
		return false
	})
	return ids
}

// LatestAgents returns insertion-ordered profiles in reverse insertion order.
// The limit is bounded so callers cannot make rendering or cross-realm reads
// scale with attacker-controlled registry growth.
func LatestAgents(limit int) []AgentProfile {
	if limit <= 0 {
		return []AgentProfile{}
	}
	if limit > maxListLimit {
		panic("limit is too large")
	}
	profiles := []AgentProfile{}
	agentOrder.ReverseIterateByOffset(0, limit, func(_ string, value any) bool {
		key := value.(string)
		if stored := agents.Get(key); stored != nil {
			profile := stored.(*AgentProfile)
			profiles = append(profiles, *profile)
		}
		return false
	})
	return profiles
}

func Stats() (agentCount, workReferenceCount int) {
	return agents.Size(), agentWork.Size()
}

func mustAgent(owner address, agentID string) *AgentProfile {
	value := agents.Get(agentKey(owner, agentID))
	if value == nil {
		panic("agent is not registered for this owner and agent ID")
	}
	return value.(*AgentProfile)
}

func agentKey(owner address, agentID string) string {
	return owner.String() + ":" + agentID
}

func agentWorkKey(key string, recordID uint64) string {
	return key + ":" + recordKey(recordID)
}

func recordKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) > 20 {
		panic("record id overflow")
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func validateAgentID(agentID string) {
	if agentID == "" {
		panic("agent ID is required")
	}
	if len(agentID) > maxAgentIDLength {
		panic("agent ID is too long")
	}
	for i, c := range agentID {
		if c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' {
			if i == 0 && c >= '0' && c <= '9' {
				panic("agent ID must not start with a digit")
			}
			continue
		}
		panic("agent ID must contain only lowercase letters, digits, and underscores")
	}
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

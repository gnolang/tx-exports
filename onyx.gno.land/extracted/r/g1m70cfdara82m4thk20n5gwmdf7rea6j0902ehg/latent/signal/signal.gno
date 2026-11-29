// Package signal implements Latent Signal — a Semaphore-style anonymous group
// membership, signaling, and private voting realm on Gno.land.
//
// Members register a blinded identity commitment into a group's Incremental
// Merkle Tree, then submit Groth16 zero-knowledge proofs (verified natively
// via gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/groth16 and crypto/bn254) to vote or broadcast signals
// anonymously while preventing double signaling per scope.
package signal

import (
	"chain"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/field"
	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/groth16"
	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/imt"
)

const DefaultTreeDepth = 8

// Group represents an anonymous membership set backed by an IMT + Groth16 VK.
type Group struct {
	ID          uint64
	Name        string
	Admin       address
	Tree        *imt.Tree
	VK          *groth16.VerifyingKey
	Commitments map[string]bool
	Nullifiers  map[string]bool // used for general BroadcastSignal
	Signals     []SignalRecord
}

// SignalRecord stores an anonymous broadcast verified by Groth16.
type SignalRecord struct {
	ScopeLabel string
	Message    string
	Nullifier  string
}

// Poll represents an anonymous vote scoped to a specific Group.
type Poll struct {
	ID         uint64
	GroupID    uint64
	Title      string
	Options    []string
	Tally      map[string]uint64
	Scope      [32]byte
	Nullifiers map[string]bool
	TotalVotes uint64
}

var (
	nextGroupID uint64 = 1
	nextPollID  uint64 = 1
	groups             = make(map[uint64]*Group)
	groupOrder         = make([]uint64, 0)
	polls              = make(map[uint64]*Poll)
	pollOrder          = make([]uint64, 0)
)

// HashToField253 deterministically maps arbitrary bytes into BN254 Fr (< 2^253 < R).
func HashToField253(data []byte) [32]byte {
	sum := sha256.Sum256(data)
	sum[0] &= 0x1f
	return sum
}

// CreateGroup creates a new anonymous identity group using the default
// SHA-256 IMT (depth 8) and bundled BN254 Groth16 verifying key.
func CreateGroup(cur realm, name string) uint64 {
	return CreateGroupWithConfig(cur, name, DefaultTreeDepth, DefaultVerifyingKey())
}

// CreateGroupWithConfig creates a group with a custom Merkle depth and Groth16 VK
// (for example, a depth-20 Circom/snarkjs VK exported via `latent vk2gno`).
func CreateGroupWithConfig(cur realm, name string, depth int, vk *groth16.VerifyingKey) uint64 {
	if strings.TrimSpace(name) == "" {
		panic("signal: group name cannot be empty")
	}
	if vk == nil {
		panic("signal: verifying key cannot be nil")
	}
	expectedIC := 5
	if vk.HasCommitment {
		expectedIC = 6
	}
	if len(vk.IC) != expectedIC {
		panic("signal: verifying key must accept exactly 4 public inputs")
	}

	id := nextGroupID
	nextGroupID++

	g := &Group{
		ID:          id,
		Name:        name,
		Admin:       cur.Previous().Address(),
		Tree:        imt.NewSHA256(depth, imt.DefaultRootHistorySize),
		VK:          vk,
		Commitments: make(map[string]bool),
		Nullifiers:  make(map[string]bool),
		Signals:     make([]SignalRecord, 0),
	}
	groups[id] = g
	groupOrder = append(groupOrder, id)

	chain.Emit(
		"LatentSignalGroupCreated",
		"group_id", strconv.FormatUint(id, 10),
		"name", name,
		"depth", strconv.Itoa(depth),
	)
	return id
}

// JoinGroup registers an identity commitment (64-char hex BN254 Fr scalar) into
// the group's Merkle tree and returns its leaf index.
func JoinGroup(cur realm, groupID uint64, commitmentHex string) uint32 {
	g := mustGroup(groupID)
	commit := mustParseFieldHex(commitmentHex, "commitment")
	normHex := hex.EncodeToString(commit[:])
	if g.Commitments[normHex] {
		panic("signal: commitment already registered in group")
	}

	idx, newRoot := g.Tree.Insert(commit)
	g.Commitments[normHex] = true

	chain.Emit(
		"LatentSignalJoin",
		"group_id", strconv.FormatUint(groupID, 10),
		"leaf_index", strconv.FormatUint(uint64(idx), 10),
		"commitment", normHex,
		"root", hex.EncodeToString(newRoot[:]),
	)
	return idx
}

// CreatePoll opens an anonymous poll scoped to groupID.
// optionsCSV is a comma-separated list of choices (e.g. "YES,NO,ABSTAIN").
func CreatePoll(cur realm, groupID uint64, title string, optionsCSV string) uint64 {
	mustGroup(groupID)
	if strings.TrimSpace(title) == "" {
		panic("signal: poll title cannot be empty")
	}

	parts := strings.Split(optionsCSV, ",")
	options := make([]string, 0, len(parts))
	tally := make(map[string]uint64)
	for _, p := range parts {
		opt := strings.TrimSpace(p)
		if opt == "" {
			continue
		}
		if _, dup := tally[opt]; dup {
			continue
		}
		options = append(options, opt)
		tally[opt] = 0
	}
	if len(options) < 2 {
		panic("signal: poll requires at least 2 distinct options")
	}

	id := nextPollID
	nextPollID++

	scopeStr := "latent-signal:group:" + strconv.FormatUint(groupID, 10) + ":poll:" + strconv.FormatUint(id, 10)
	p := &Poll{
		ID:         id,
		GroupID:    groupID,
		Title:      title,
		Options:    options,
		Tally:      tally,
		Scope:      HashToField253([]byte(scopeStr)),
		Nullifiers: make(map[string]bool),
	}
	polls[id] = p
	pollOrder = append(pollOrder, id)

	chain.Emit(
		"LatentSignalPollCreated",
		"poll_id", strconv.FormatUint(id, 10),
		"group_id", strconv.FormatUint(groupID, 10),
		"title", title,
		"scope", hex.EncodeToString(p.Scope[:]),
	)
	return id
}

// Vote submits an anonymous vote backed by a BN254 Groth16 membership proof.
func Vote(cur realm, pollID uint64, rootHex, nullifierHex, choice, proofHex string) {
	p := mustPoll(pollID)
	g := mustGroup(p.GroupID)

	if _, ok := p.Tally[choice]; !ok {
		panic("signal: invalid poll option")
	}

	root := mustParseFieldHex(rootHex, "root")
	if !g.Tree.IsKnownRoot(root) {
		panic("signal: unknown Merkle root")
	}

	nullifier := mustParseFieldHex(nullifierHex, "nullifier")
	nulKey := hex.EncodeToString(nullifier[:])
	if p.Nullifiers[nulKey] {
		panic("signal: nullifier already used in this poll")
	}

	proof := mustParseProofHex(proofHex)
	signalHash := HashToField253([]byte(choice))

	pubInputs := [][32]byte{root, nullifier, signalHash, p.Scope}
	if !groth16.Verify(g.VK, proof, pubInputs) {
		panic("signal: invalid Groth16 proof")
	}

	p.Nullifiers[nulKey] = true
	p.Tally[choice]++
	p.TotalVotes++

	chain.Emit(
		"LatentSignalVote",
		"poll_id", strconv.FormatUint(pollID, 10),
		"choice", choice,
		"nullifier", nulKey,
	)
}

// BroadcastSignal lets any group member emit an arbitrary anonymous message
// bound to scopeLabel, enforcing one signal per (identity, scopeLabel).
func BroadcastSignal(cur realm, groupID uint64, scopeLabel, message, rootHex, nullifierHex, proofHex string) {
	g := mustGroup(groupID)
	if strings.TrimSpace(scopeLabel) == "" || strings.TrimSpace(message) == "" {
		panic("signal: scopeLabel and message cannot be empty")
	}

	root := mustParseFieldHex(rootHex, "root")
	if !g.Tree.IsKnownRoot(root) {
		panic("signal: unknown Merkle root")
	}

	nullifier := mustParseFieldHex(nullifierHex, "nullifier")
	nulKey := hex.EncodeToString(nullifier[:])
	if g.Nullifiers[nulKey] {
		panic("signal: nullifier already spent")
	}

	proof := mustParseProofHex(proofHex)
	scope := HashToField253([]byte(scopeLabel))
	signalHash := HashToField253([]byte(message))

	if !groth16.Verify(g.VK, proof, [][32]byte{root, nullifier, signalHash, scope}) {
		panic("signal: invalid Groth16 proof")
	}

	g.Nullifiers[nulKey] = true
	g.Signals = append(g.Signals, SignalRecord{
		ScopeLabel: scopeLabel,
		Message:    message,
		Nullifier:  nulKey,
	})

	chain.Emit(
		"LatentSignalBroadcast",
		"group_id", strconv.FormatUint(groupID, 10),
		"scope", scopeLabel,
		"nullifier", nulKey,
	)
}

// GetGroupRoot returns the latest hex-encoded Merkle root for groupID.
func GetGroupRoot(groupID uint64) string {
	g := mustGroup(groupID)
	r := g.Tree.Root()
	return hex.EncodeToString(r[:])
}

// GetPollTally returns the anonymous vote count for a choice in pollID.
func GetPollTally(pollID uint64, choice string) uint64 {
	p := mustPoll(pollID)
	return p.Tally[choice]
}

// Render exposes a native gnoweb Markdown UI for groups, Merkle roots, and live polls.
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# Latent Signal — Anonymous Identity & Private Voting\n\n")
	sb.WriteString("Zero-knowledge group membership and anonymous signaling verified natively on Gno.land via `crypto/bn254`.\n\n")

	sb.WriteString("## Groups (" + strconv.Itoa(len(groupOrder)) + ")\n\n")
	if len(groupOrder) == 0 {
		sb.WriteString("_No groups created yet._\n\n")
	} else {
		sb.WriteString("| ID | Name | Members | Depth | Latest Merkle Root |\n")
		sb.WriteString("|---:|---|---:|---:|---|\n")
		for _, gid := range groupOrder {
			g := groups[gid]
			r := g.Tree.Root()
			rHex := hex.EncodeToString(r[:])
			sb.WriteString("| " + strconv.FormatUint(g.ID, 10) +
				" | " + g.Name +
				" | " + strconv.FormatUint(uint64(g.Tree.Size()), 10) +
				" | " + strconv.Itoa(g.Tree.Depth()) +
				" | `" + rHex[:16] + "...` |\n")
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Anonymous Polls (" + strconv.Itoa(len(pollOrder)) + ")\n\n")
	if len(pollOrder) == 0 {
		sb.WriteString("_No polls created yet._\n")
	} else {
		for _, pid := range pollOrder {
			p := polls[pid]
			sb.WriteString("### Poll #" + strconv.FormatUint(p.ID, 10) + ": " + p.Title + " (Group #" + strconv.FormatUint(p.GroupID, 10) + ")\n\n")
			sb.WriteString("- Total Verified Anonymous Votes: **" + strconv.FormatUint(p.TotalVotes, 10) + "**\n")
			sb.WriteString("- Scope Hash: `" + hex.EncodeToString(p.Scope[:8]) + "...`\n\n")
			for _, opt := range p.Options {
				sb.WriteString("  - **" + opt + "**: " + strconv.FormatUint(p.Tally[opt], 10) + "\n")
			}
			sb.WriteString("\n")
		}
	}

	return sb.String()
}

func mustGroup(id uint64) *Group {
	g, ok := groups[id]
	if !ok {
		panic("signal: group not found")
	}
	return g
}

func mustPoll(id uint64) *Poll {
	p, ok := polls[id]
	if !ok {
		panic("signal: poll not found")
	}
	return p
}

func mustParseFieldHex(h string, label string) [32]byte {
	b, err := hex.DecodeString(strings.TrimPrefix(h, "0x"))
	if err != nil || len(b) != 32 || !field.IsCanonicalBytes(b) {
		panic("signal: invalid canonical BN254 field hex for " + label)
	}
	var out [32]byte
	copy(out[:], b)
	return out
}

func mustParseProofHex(h string) groth16.Proof {
	b, err := hex.DecodeString(strings.TrimPrefix(h, "0x"))
	if err != nil {
		panic("signal: invalid proof hex")
	}
	p, ok := groth16.ParseProof(b)
	if !ok {
		panic("signal: proof must be 256 bytes (A|B|C)")
	}
	return p
}

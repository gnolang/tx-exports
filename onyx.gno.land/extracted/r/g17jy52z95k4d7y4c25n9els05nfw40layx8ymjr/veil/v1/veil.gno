// Package veil implements anonymous Groth16 ZK-SNARK GovDAO voting and a
// universal developer Groth16 Verifier Registry on Gno.land v1.8.1 using
// native crypto/bn254 precompiles (EIP-196 / EIP-197).
package veil

import (
	"chain"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"

	"gno.land/p/g17jy52z95k4d7y4c25n9els05nfw40layx8ymjr/veil/groth16"
)

const (
	VoteNo      = 0
	VoteYes     = 1
	VoteAbstain = 2

	minDurationSec = int64(60)
	maxDurationSec = int64(90 * 86400)
	maxTitleLen    = 96
	maxDescLen     = 512
)

// Proposal holds an anonymous ZK-SNARK GovDAO proposal bound to a Poseidon Merkle root.
type Proposal struct {
	ID            uint64
	Title         string
	Description   string
	Creator       address
	MerkleRoot    string // canonical decimal BN254 Fr scalar
	VoterCount    int
	CreatedAt     int64
	DeadlineAt    int64
	YesVotes      uint64
	NoVotes       uint64
	AbstainVotes  uint64
	Receipts      []VoteReceipt
}

// VoteReceipt stores an anonymized, publicly auditable ZK verification receipt.
type VoteReceipt struct {
	NullifierPrefix string
	Choice          int
	Relayer         address
	VerifiedAt      int64
}

// RegisteredVerifier stores a developer-submitted Circom/snarkjs Groth16 verifying key.
type RegisteredVerifier struct {
	Slug          string
	Description   string
	Owner         address
	NumPublic     int
	VK            *groth16.VerifyingKey
	VerifiedCount uint64
	CreatedAt     int64
}

var (
	deployer address
	appURL   string

	nextProposalID seqid.ID
	proposals      = avl.NewTree() // seqid -> *Proposal
	nullifiers     = avl.NewTree() // "<seqid>:<canonicalDecimalNullifier>" -> true
	verifiers      = avl.NewTree() // slug -> *RegisteredVerifier

	totalProposals      uint64
	totalVotesVerified  uint64
	totalCustomVerified uint64
	totalVerifiers      uint64
)

func init(cur realm) {
	if cur.Previous() != nil {
		deployer = cur.Previous().Address()
	}
}

// CreateProposal opens an anonymous GovDAO voting proposal gated by a Poseidon
// Merkle root of eligible voter commitments.
func CreateProposal(
	cur realm,
	title string,
	description string,
	merkleRoot string,
	voterCount int,
	durationSec int64,
) uint64 {
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	checkUTF8(title, 1, maxTitleLen, "title")
	checkUTF8(description, 1, maxDescLen, "description")
	if voterCount < 1 || voterCount > 256 {
		panic("voterCount must be between 1 and 256 (Merkle depth 8)")
	}
	if durationSec < minDurationSec || durationSec > maxDurationSec {
		panic("durationSec out of bounds (60s..90d)")
	}
	rootScalar, err := groth16.ParseScalar(merkleRoot)
	if err != nil {
		panic("invalid Poseidon merkleRoot scalar: " + err.Error())
	}

	id := nextProposalID.Next()
	p := &Proposal{
		ID:          uint64(id),
		Title:       title,
		Description: description,
		Creator:     caller,
		MerkleRoot:  rootScalar.Hex(),
		VoterCount:  voterCount,
		CreatedAt:   now,
		DeadlineAt:  now + durationSec,
	}
	proposals.Set(id.String(), p)
	totalProposals++

	chain.Emit("ProposalCreated",
		"id", strconv.FormatUint(p.ID, 10),
		"creator", caller.String(),
		"merkle_root", p.MerkleRoot,
		"voter_count", strconv.Itoa(voterCount),
		"deadline", strconv.FormatInt(p.DeadlineAt, 10),
	)
	return p.ID
}

// CastAnonymousVote verifies a real 256-byte BN254 Groth16 ZK-SNARK proof on-chain
// via crypto/bn254 PairingCheck, prevents double-voting via canonical nullifier
// tracking, and tallies the anonymous ballot.
//
// Because the voter's identity is never revealed, ANY address (or relayer) can
// submit the transaction without linking the voter's wallet to their ballot.
func CastAnonymousVote(
	cur realm,
	proposalID uint64,
	proofHex string,
	nullifier string,
	voteChoice int,
) {
	p := mustProposal(proposalID)
	now := time.Now().Unix()
	if now > p.DeadlineAt {
		panic("proposal voting window has closed")
	}
	if voteChoice != VoteNo && voteChoice != VoteYes && voteChoice != VoteAbstain {
		panic("voteChoice must be 0 (No), 1 (Yes), or 2 (Abstain)")
	}

	// Canonicalize nullifier as 0x-hex Fr scalar so hex/decimal variants cannot bypass replay check.
	nullScalar, err := groth16.ParseScalar(nullifier)
	if err != nil {
		panic("invalid nullifier scalar: " + err.Error())
	}
	canonNull := nullScalar.Hex()
	nullKey := seqid.ID(proposalID).String() + ":" + canonNull
	if nullifiers.Has(nullKey) {
		panic("double vote rejected: nullifier already spent")
	}

	// Verify real BN254 Groth16 proof on-chain:
	// publicSignals = [merkleRoot, nullifierHash, proposalId, voteChoice]
	pubSignals := []string{
		p.MerkleRoot,
		canonNull,
		strconv.FormatUint(p.ID, 10),
		strconv.Itoa(voteChoice),
	}
	ok, vErr := VerifyProof(proofHex, pubSignals)
	if vErr != nil {
		panic("Groth16 verification error: " + vErr.Error())
	}
	if !ok {
		panic("invalid Groth16 ZK-SNARK proof (BN254 pairing check failed)")
	}

	// Mark nullifier spent and record anonymous tally
	nullifiers.Set(nullKey, true)
	switch voteChoice {
	case VoteYes:
		p.YesVotes++
	case VoteNo:
		p.NoVotes++
	case VoteAbstain:
		p.AbstainVotes++
	}
	totalVotesVerified++

	prefix := canonNull
	if len(prefix) > 16 {
		prefix = prefix[:10] + "…" + prefix[len(prefix)-6:]
	}
	p.Receipts = append(p.Receipts, VoteReceipt{
		NullifierPrefix: prefix,
		Choice:          voteChoice,
		Relayer:         cur.Previous().Address(),
		VerifiedAt:      now,
	})

	chain.Emit("AnonymousVoteVerified",
		"proposal_id", strconv.FormatUint(p.ID, 10),
		"nullifier", canonNull,
		"choice", choiceName(voteChoice),
		"yes", strconv.FormatUint(p.YesVotes, 10),
		"no", strconv.FormatUint(p.NoVotes, 10),
		"abstain", strconv.FormatUint(p.AbstainVotes, 10),
	)
}

// RegisterVerifier lets any Gno.land developer register a custom Circom/snarkjs
// BN254 Groth16 verifying key on-chain (generated via veil-codegen) under a slug.
func RegisterVerifier(
	cur realm,
	slug string,
	description string,
	alpha1Hex string,
	beta2Hex string,
	gamma2Hex string,
	delta2Hex string,
	icHexCSV string,
) {
	checkSlug(slug)
	checkUTF8(description, 1, 256, "description")
	if verifiers.Has(slug) {
		panic("verifier slug already registered: " + slug)
	}

	rawIC := strings.Split(strings.TrimSpace(icHexCSV), ",")
	icHex := make([]string, 0, len(rawIC))
	for _, s := range rawIC {
		s = strings.TrimSpace(s)
		if s != "" {
			icHex = append(icHex, s)
		}
	}

	vk, err := groth16.ParseHexVK(alpha1Hex, beta2Hex, gamma2Hex, delta2Hex, icHex)
	if err != nil {
		panic("invalid verifying key: " + err.Error())
	}

	rv := &RegisteredVerifier{
		Slug:        slug,
		Description: description,
		Owner:       cur.Previous().Address(),
		NumPublic:   len(icHex) - 1,
		VK:          vk,
		CreatedAt:   time.Now().Unix(),
	}
	verifiers.Set(slug, rv)
	totalVerifiers++

	chain.Emit("VerifierRegistered",
		"slug", slug,
		"owner", rv.Owner.String(),
		"num_public", strconv.Itoa(rv.NumPublic),
	)
}

// VerifyRegisteredProof performs a read-only BN254 Groth16 proof check against
// any registered developer verifying key. Callable via vm/qeval with zero gas fee.
func VerifyRegisteredProof(slug, proofHex, publicSignalsCSV string) bool {
	v := verifiers.Get(slug)
	if v == nil {
		panic("verifier not found: " + slug)
	}
	rv := v.(*RegisteredVerifier)
	ok, err := groth16.VerifyHex(rv.VK, proofHex, splitCSV(publicSignalsCSV))
	if err != nil {
		return false
	}
	return ok
}

// AttestCustomProof verifies a proof against a registered verifier and emits an
// on-chain CustomProofVerified event + increments its counter if valid.
func AttestCustomProof(cur realm, slug, proofHex, publicSignalsCSV string) bool {
	v := verifiers.Get(slug)
	if v == nil {
		panic("verifier not found: " + slug)
	}
	rv := v.(*RegisteredVerifier)
	ok, err := groth16.VerifyHex(rv.VK, proofHex, splitCSV(publicSignalsCSV))
	if err != nil || !ok {
		panic("custom Groth16 proof rejected by BN254 pairing check")
	}
	rv.VerifiedCount++
	totalCustomVerified++

	chain.Emit("CustomProofVerified",
		"slug", slug,
		"caller", cur.Previous().Address().String(),
		"verified_count", strconv.FormatUint(rv.VerifiedCount, 10),
	)
	return true
}

// VerifyBuiltInVoteProof is a read-only vm/qeval helper that verifies any
// anonymous_vote Groth16 proof without mutating chain state.
func VerifyBuiltInVoteProof(proofHex, merkleRoot, nullifier string, proposalID uint64, voteChoice int) bool {
	ok, err := VerifyProof(proofHex, []string{
		merkleRoot,
		nullifier,
		strconv.FormatUint(proposalID, 10),
		strconv.Itoa(voteChoice),
	})
	return err == nil && ok
}

// IsNullifierSpent reports whether a nullifier has already voted on proposalID.
func IsNullifierSpent(proposalID uint64, nullifier string) bool {
	s, err := groth16.ParseScalar(nullifier)
	if err != nil {
		return false
	}
	return nullifiers.Has(seqid.ID(proposalID).String() + ":" + s.Hex())
}

// SetAppURL sets the live companion WASM Prover web app link shown on gnoweb.
func SetAppURL(cur realm, url string) {
	if cur.Previous().Address() != deployer {
		panic("deployer only")
	}
	if !strings.HasPrefix(url, "https://") || len(url) > 200 {
		panic("invalid https url")
	}
	appURL = url
}

func getProposal(id uint64) *Proposal {
	v := proposals.Get(seqid.ID(id).String())
	if v == nil {
		return nil
	}
	return v.(*Proposal)
}

func mustProposal(id uint64) *Proposal {
	p := getProposal(id)
	if p == nil {
		panic("proposal " + strconv.FormatUint(id, 10) + " not found")
	}
	return p
}

func choiceName(c int) string {
	switch c {
	case VoteYes:
		return "YES"
	case VoteNo:
		return "NO"
	case VoteAbstain:
		return "ABSTAIN"
	default:
		return "UNKNOWN"
	}
}

func splitCSV(s string) []string {
	trimmed := strings.TrimSpace(s)
	if trimmed == "" {
		return nil
	}
	parts := strings.Split(trimmed, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if p != "" {
			out = append(out, p)
		}
	}
	return out
}

func checkUTF8(s string, minLen, maxLen int, label string) {
	if len(s) < minLen || len(s) > maxLen || !utf8.ValidString(s) {
		panic(label + " must be valid UTF-8 of length " + strconv.Itoa(minLen) + ".." + strconv.Itoa(maxLen))
	}
}

func checkSlug(slug string) {
	if len(slug) < 2 || len(slug) > 40 {
		panic("slug must be 2..40 chars")
	}
	for i := 0; i < len(slug); i++ {
		c := slug[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_'
		if !ok {
			panic("slug may only contain lowercase a-z, 0-9, '-', '_'")
		}
	}
}

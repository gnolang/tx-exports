// Package govscope implements a verifiable on-chain governance proposal,
// one-address-one-vote ballot, and delegate verification registry realm on Gno.land.
//
// Security and integrity properties:
//   - Strictly One Address, One Vote (weight = 1) in v0; no token-weighted or
//     delegated voting power transfer.
//   - Direct EOA caller enforcement via cur.IsCurrent(), cur.Previous().IsUserCall(),
//     and cur.Previous().Address().IsValid().
//   - Strict separation between sandbox demo metadata, realm-native proposals,
//     and curator-verified external DAO references (external references require
//     both origin evidence and authorized curator/owner verification).
//   - Explicit separation between plain voters, self-registered delegates, and
//     curator-verified delegates; voting never promotes an address to delegate.
//   - Bounded storage, bounded inputs, bounded pagination, O(1) tallies, and
//     slot-specific Markdown sanitization via gno.land/p/nt/markdown/sanitize/v0.
package govscope

import (
	"errors"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"
)

// Voting power and provenance constants.
const (
	VotingPowerModeOneAddressOneVote = "one_address_one_vote"

	DataModeSandboxDemo    = "sandbox_demo"
	DataModeLiveGovernance = "live_governance"

	OriginRealmNative       = "realm_native"
	OriginDemoSeed          = "demo_seed"
	OriginExternalReference = "external_reference"

	VerifyStatusUnverified = "unverified"
	VerifyStatusVerified   = "verified"
	VerifyStatusRevoked    = "revoked"

	DelegateStatusUnregistered = "unregistered"
	DelegateStatusRegistered   = "registered"

	StatusPending      = "pending"
	StatusActive       = "active"
	StatusEnded        = "ended"
	StatusPassed       = "passed"
	StatusDefeated     = "defeated"
	StatusTied         = "tied"
	StatusQuorumFailed = "quorum_failed"

	ChoiceFor     = "for"
	ChoiceAgainst = "against"
	ChoiceAbstain = "abstain"

	CategoryTreasury   = "treasury"
	CategoryProtocol   = "protocol"
	CategoryGovernance = "governance"
	CategorySecurity   = "security"
	CategoryEcosystem  = "ecosystem"
)

// Storage, input, window, and pagination bounds.
const (
	MaxProposals        = 1000
	MaxVotesPerProposal = 1000
	MaxDelegates        = 1000
	MaxCurators         = 50
	MaxPageSize         = 50
	DefaultPageSize     = 20

	MinVotingBlocks int64 = 5
	MaxVotingBlocks int64 = 500_000
	MaxStartDelay   int64 = 10_000

	MaxNameLen             = 64
	MaxCodeLen             = 24
	MaxTitleLen            = 120
	MaxSummaryLen          = 320
	MaxBodyLen             = 4096
	MaxRequestedLabelLen   = 64
	MaxRationaleLen        = 512
	MaxOriginChainLen      = 48
	MaxOriginContractLen   = 128
	MaxExternalIDLen       = 64
	MaxReferenceURLLen     = 256
	MaxHandleLen           = 48
	MaxRoleTagLen          = 64
	MaxStatementLen        = 512
	MaxEvidenceRefLen      = 256
	MaxVerificationNoteLen = 160
)

// Chain events emitted on state transitions.
const (
	EventDAOConfigUpdated          = "DAOConfigUpdated"
	EventCuratorAdded              = "CuratorAdded"
	EventCuratorRemoved            = "CuratorRemoved"
	EventProposalCreated           = "ProposalCreated"
	EventProposalSourceVerified    = "ProposalSourceVerified"
	EventProposalSourceRevoked     = "ProposalSourceRevoked"
	EventVoteCast                  = "VoteCast"
	EventProposalFinalized         = "ProposalFinalized"
	EventDelegateRegistered        = "DelegateRegistered"
	EventDelegateVerified          = "DelegateVerified"
	EventDelegateVerificationRevok = "DelegateVerificationRevoked"
)

// Realm errors.
var (
	ErrUninitialized          = errors.New("govscope: realm is not initialized")
	ErrNotLiveRealm           = errors.New("govscope: invalid non-live realm")
	ErrNonUserDeployer        = errors.New("govscope: must be deployed by a user")
	ErrNonUserCaller          = errors.New("govscope: caller must be a direct user call")
	ErrInvalidAddress         = errors.New("govscope: invalid address")
	ErrUnauthorized           = errors.New("govscope: caller is not authorized")
	ErrInvalidConfig          = errors.New("govscope: invalid DAO configuration")
	ErrCuratorExists          = errors.New("govscope: address is already a curator")
	ErrCuratorNotFound        = errors.New("govscope: address is not a curator")
	ErrMaxCuratorsReached     = errors.New("govscope: maximum curator limit reached")
	ErrMaxProposalsReached    = errors.New("govscope: maximum proposal limit reached")
	ErrMaxVotesReached        = errors.New("govscope: maximum votes per proposal reached")
	ErrMaxDelegatesReached    = errors.New("govscope: maximum delegate registry limit reached")
	ErrInvalidProposal        = errors.New("govscope: invalid proposal input")
	ErrDuplicateProposalCode  = errors.New("govscope: proposal code already exists")
	ErrProposalNotFound       = errors.New("govscope: proposal not found")
	ErrProposalFinalized      = errors.New("govscope: proposal is already finalized")
	ErrVotingNotOpen          = errors.New("govscope: voting window is not active")
	ErrVotingStillOpen        = errors.New("govscope: voting window has not ended")
	ErrInvalidChoice          = errors.New("govscope: invalid vote choice")
	ErrInvalidRationale       = errors.New("govscope: invalid vote rationale")
	ErrAlreadyVoted           = errors.New("govscope: caller has already voted on this proposal")
	ErrVoteNotFound           = errors.New("govscope: vote record not found")
	ErrInvalidDelegate        = errors.New("govscope: invalid delegate profile input")
	ErrDelegateNotFound       = errors.New("govscope: delegate profile not found")
	ErrSourceNotVerifiable    = errors.New("govscope: proposal source cannot be verified without external origin and evidence")
	ErrMissingEvidence        = errors.New("govscope: verification requires non-empty evidence reference")
	ErrInvalidVerificationMsg = errors.New("govscope: invalid verification note")
)

// DAOConfig describes deployment-level governance parameters and data mode.
type DAOConfig struct {
	Name               string
	DataMode           string
	VotingPowerMode    string
	DefaultQuorumVotes uint64
	MinVotingBlocks    int64
	MaxVotingBlocks    int64
	AllowOpenProposals bool
}

// SourceSpec captures proposal provenance and optional curator attestation.
// New proposals always begin unverified; external references require both
// origin evidence and explicit authorized curator/owner verification.
type SourceSpec struct {
	OriginKind         string
	OriginChain        string
	OriginContract     string
	ExternalProposalID string
	ReferenceURL       string
	VerificationStatus string
	VerifiedBy         address
	VerifiedAtHeight   int64
	VerificationNote   string
}

// Proposal represents a governance proposal stored on-chain.
type Proposal struct {
	id                   seqid.ID
	Seq                  uint64
	ID                   string
	Code                 string
	Title                string
	Category             string
	Summary              string
	Body                 string
	RequestedAmountLabel string
	Proposer             address
	CreatedAtHeight      int64
	StartHeight          int64
	EndHeight            int64
	QuorumThreshold      uint64
	VotingPowerMode      string
	Source               SourceSpec
	ForCount             uint64
	AgainstCount         uint64
	AbstainCount         uint64
	ForWeight            uint64
	AgainstWeight        uint64
	AbstainWeight        uint64
	Finalized            bool
	OutcomeStatus        string
	FinalizedAtHeight    int64
	FinalizedBy          address
}

// VoteRecord stores a single immutable one-address-one-vote ballot and rationale.
type VoteRecord struct {
	ProposalID               string
	Voter                    address
	Choice                   string
	Weight                   uint64
	Rationale                string
	CastAtHeight             int64
	IsVerifiedDelegateAtVote bool
}

// DelegateProfile stores opt-in delegate metadata separate from plain voter records.
type DelegateProfile struct {
	Address            address
	Handle             string
	RoleTag            string
	Statement          string
	EvidenceRef        string
	RegistrationStatus string
	VerificationStatus string
	RegisteredAtHeight int64
	UpdatedAtHeight    int64
	VerifiedBy         address
	VerifiedAtHeight   int64
	VerificationNote   string
}

// ProposalSummary is a defensive read snapshot returned by getters.
type ProposalSummary struct {
	Seq                  uint64
	ID                   string
	Code                 string
	Title                string
	Category             string
	Summary              string
	Body                 string
	RequestedAmountLabel string
	Proposer             address
	CreatedAtHeight      int64
	StartHeight          int64
	EndHeight            int64
	QuorumThreshold      uint64
	VotingPowerMode      string
	Source               SourceSpec
	ForCount             uint64
	AgainstCount         uint64
	AbstainCount         uint64
	ForWeight            uint64
	AgainstWeight        uint64
	AbstainWeight        uint64
	TotalVotes           uint64
	QuorumMet            bool
	Finalized            bool
	Status               string
	FinalizedAtHeight    int64
	FinalizedBy          address
}

// DAOInfo is a read-only overview of realm metadata and O(1) counters.
type DAOInfo struct {
	Domain                string
	Initialized           bool
	Owner                 address
	Config                DAOConfig
	ProposalCount         int
	DelegateCount         int
	VerifiedDelegateCount int
	CuratorCount          int
	CurrentHeight         int64
}

func defaultDAOConfig() DAOConfig {
	return DAOConfig{
		Name:               "GovScope Sandbox DAO",
		DataMode:           DataModeSandboxDemo,
		VotingPowerMode:    VotingPowerModeOneAddressOneVote,
		DefaultQuorumVotes: 3,
		MinVotingBlocks:    MinVotingBlocks,
		MaxVotingBlocks:    MaxVotingBlocks,
		AllowOpenProposals: false,
	}
}

func validateBoundedText(raw string, maxBytes int, required bool) (string, bool) {
	if !utf8.ValidString(raw) {
		return "", false
	}
	trimmed := strings.TrimSpace(raw)
	if required && trimmed == "" {
		return "", false
	}
	if len(trimmed) > maxBytes {
		return "", false
	}
	for i := 0; i < len(trimmed); i++ {
		c := trimmed[i]
		if c < 0x20 && c != '\n' && c != '\r' && c != '\t' {
			return "", false
		}
		if c == 0x7f {
			return "", false
		}
	}
	return trimmed, true
}

func validateSingleLineText(raw string, maxBytes int, required bool) (string, bool) {
	s, ok := validateBoundedText(raw, maxBytes, required)
	if !ok {
		return "", false
	}
	for i := 0; i < len(s); i++ {
		if s[i] == '\n' || s[i] == '\r' || s[i] == '\t' {
			return "", false
		}
	}
	return s, true
}

func validateProposalCode(raw string) (string, bool) {
	s, ok := validateSingleLineText(raw, MaxCodeLen, true)
	if !ok {
		return "", false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isAlphaNum := (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
		if !isAlphaNum && c != '-' && c != '_' {
			return "", false
		}
	}
	return s, true
}

func validateHTTPURL(raw string, maxBytes int) (string, bool) {
	s, ok := validateSingleLineText(raw, maxBytes, false)
	if !ok {
		return "", false
	}
	if s == "" {
		return "", true
	}
	if !strings.HasPrefix(s, "https://") && !strings.HasPrefix(s, "http://") {
		return "", false
	}
	for i := 0; i < len(s); i++ {
		if s[i] == ' ' {
			return "", false
		}
	}
	if sanitize.URL(s) != s {
		return "", false
	}
	return s, true
}

func isValidDataMode(mode string) bool {
	return mode == DataModeSandboxDemo || mode == DataModeLiveGovernance
}

func isValidCategory(cat string) bool {
	switch cat {
	case CategoryTreasury, CategoryProtocol, CategoryGovernance, CategorySecurity, CategoryEcosystem:
		return true
	default:
		return false
	}
}

func isValidOriginKind(kind string) bool {
	switch kind {
	case OriginRealmNative, OriginDemoSeed, OriginExternalReference:
		return true
	default:
		return false
	}
}

func isValidChoice(choice string) bool {
	return choice == ChoiceFor || choice == ChoiceAgainst || choice == ChoiceAbstain
}

func computeStatus(p *Proposal, height int64) string {
	if p.Finalized {
		return p.OutcomeStatus
	}
	if height < p.StartHeight {
		return StatusPending
	}
	if height < p.EndHeight {
		return StatusActive
	}
	return StatusEnded
}

func computeOutcome(p *Proposal) string {
	total := p.ForWeight + p.AgainstWeight + p.AbstainWeight
	if total < p.QuorumThreshold {
		return StatusQuorumFailed
	}
	if p.ForWeight == p.AgainstWeight {
		return StatusTied
	}
	if p.ForWeight > p.AgainstWeight {
		return StatusPassed
	}
	return StatusDefeated
}

func (p *Proposal) snapshot(height int64) ProposalSummary {
	total := p.ForWeight + p.AgainstWeight + p.AbstainWeight
	return ProposalSummary{
		Seq:                  p.Seq,
		ID:                   p.ID,
		Code:                 p.Code,
		Title:                p.Title,
		Category:             p.Category,
		Summary:              p.Summary,
		Body:                 p.Body,
		RequestedAmountLabel: p.RequestedAmountLabel,
		Proposer:             p.Proposer,
		CreatedAtHeight:      p.CreatedAtHeight,
		StartHeight:          p.StartHeight,
		EndHeight:            p.EndHeight,
		QuorumThreshold:      p.QuorumThreshold,
		VotingPowerMode:      p.VotingPowerMode,
		Source:               p.Source,
		ForCount:             p.ForCount,
		AgainstCount:         p.AgainstCount,
		AbstainCount:         p.AbstainCount,
		ForWeight:            p.ForWeight,
		AgainstWeight:        p.AgainstWeight,
		AbstainWeight:        p.AbstainWeight,
		TotalVotes:           total,
		QuorumMet:            total >= p.QuorumThreshold,
		Finalized:            p.Finalized,
		Status:               computeStatus(p, height),
		FinalizedAtHeight:    p.FinalizedAtHeight,
		FinalizedBy:          p.FinalizedBy,
	}
}

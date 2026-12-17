package dao

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

type ProposalStatus uint8

const (
	StatusActive    ProposalStatus = 1
	StatusPassed    ProposalStatus = 2
	StatusRejected  ProposalStatus = 3
	StatusExecuted  ProposalStatus = 4
	StatusCancelled ProposalStatus = 5
)

type VoteChoice uint8

const (
	VoteYes     VoteChoice = 1
	VoteNo      VoteChoice = 2
	VoteAbstain VoteChoice = 3
)

// VoterGate returns a caller's voting weight for a proposal (0 = ineligible).
type VoterGate interface {
	VotingWeight(caller address, prop *Proposal) uint64
}

// Executor runs the on-chain action when a passed proposal clears timelock.
// Implementations should panic on failure so state rolls back atomically.
type Executor interface {
	Execute(prop *Proposal) string
}

// AllowlistVoterGate is a built-in gate for standalone DAOs.
type AllowlistVoterGate struct {
	Members *avl.Tree // address.String() -> uint64 weight
}

func NewAllowlistVoterGate() *AllowlistVoterGate {
	return &AllowlistVoterGate{Members: avl.NewTree()}
}

func (g *AllowlistVoterGate) SetMember(addr address, weight uint64) {
	g.Members.Set(addr.String(), weight)
}

func (g *AllowlistVoterGate) VotingWeight(caller address, prop *Proposal) uint64 {
	v := g.Members.Get(caller.String())
	if v == nil {
		return 0
	}
	return v.(uint64)
}

// NoopExecutor is a default executor for signaling proposals.
type NoopExecutor struct{}

func (NoopExecutor) Execute(prop *Proposal) string { return "signaled" }

type Config struct {
	Name               string
	VotingPeriodBlocks int64
	TimelockBlocks     int64
	Quorum             uint64
	PassThresholdBps   uint64 // e.g. 5000 = >50% of (Yes + No)
}

type Proposal struct {
	ID             uint64
	Title          string
	DescriptionCID string
	ActionType     string
	ActionPayload  string
	RoomRef        string
	Proposer       address
	StartBlock     int64
	EndBlock       int64
	ExecutableAt   int64
	Status         ProposalStatus
	YesVotes       uint64
	NoVotes        uint64
	AbstainVotes   uint64
	ExecResult     string
	Votes          *avl.Tree // address.String() -> VoteChoice
}

type Station struct {
	Config    Config
	Gate      VoterGate
	Exec      Executor
	Proposals *avl.Tree // padded ID -> *Proposal
	NextID    uint64
}

func NewStation(cfg Config, gate VoterGate, exec Executor) *Station {
	if gate == nil {
		panic("voter gate is required")
	}
	if exec == nil {
		exec = NoopExecutor{}
	}
	if cfg.PassThresholdBps == 0 || cfg.PassThresholdBps > 10000 {
		cfg.PassThresholdBps = 5000
	}
	return &Station{
		Config:    cfg,
		Gate:      gate,
		Exec:      exec,
		Proposals: avl.NewTree(),
		NextID:    1,
	}
}

func (s *Station) CreateProposal(caller address, title, descriptionCID, actionType, actionPayload, roomRef string) uint64 {
	if strings.TrimSpace(title) == "" {
		panic("proposal title required")
	}
	if s.Gate.VotingWeight(caller, nil) == 0 {
		panic("caller not eligible to create proposal")
	}

	now := runtime.ChainHeight()
	id := s.NextID
	s.NextID++

	if roomRef == "" {
		roomRef = "prop-" + strconv.FormatUint(id, 10)
	}

	p := &Proposal{
		ID:             id,
		Title:          title,
		DescriptionCID: descriptionCID,
		ActionType:     actionType,
		ActionPayload:  actionPayload,
		RoomRef:        roomRef,
		Proposer:       caller,
		StartBlock:     now,
		EndBlock:       now + s.Config.VotingPeriodBlocks,
		Status:         StatusActive,
		Votes:          avl.NewTree(),
	}
	s.Proposals.Set(padID(id), p)
	return id
}

func (s *Station) Vote(caller address, propID uint64, choice VoteChoice) {
	p := s.mustGet(propID)
	if p.Status != StatusActive {
		panic("proposal is not active")
	}
	if runtime.ChainHeight() > p.EndBlock {
		panic("voting period has ended")
	}
	if choice != VoteYes && choice != VoteNo && choice != VoteAbstain {
		panic("invalid vote choice: use 1 (YES), 2 (NO), or 3 (ABSTAIN)")
	}
	if p.Votes.Has(caller.String()) {
		panic("caller has already voted")
	}

	weight := s.Gate.VotingWeight(caller, p)
	if weight == 0 {
		panic("caller has zero voting weight")
	}

	p.Votes.Set(caller.String(), choice)
	switch choice {
	case VoteYes:
		p.YesVotes += weight
	case VoteNo:
		p.NoVotes += weight
	case VoteAbstain:
		p.AbstainVotes += weight
	}
}

func (s *Station) Finalize(propID uint64) ProposalStatus {
	p := s.mustGet(propID)
	if p.Status != StatusActive {
		panic("proposal already finalized")
	}
	now := runtime.ChainHeight()
	if now < p.EndBlock {
		panic("voting period still active")
	}

	totalWeight := p.YesVotes + p.NoVotes + p.AbstainVotes
	decisive := p.YesVotes + p.NoVotes

	if totalWeight >= s.Config.Quorum && decisive > 0 && p.YesVotes*10000 > decisive*s.Config.PassThresholdBps {
		p.Status = StatusPassed
		p.ExecutableAt = now + s.Config.TimelockBlocks
	} else {
		p.Status = StatusRejected
	}
	return p.Status
}

func (s *Station) Execute(caller address, propID uint64) string {
	p := s.mustGet(propID)
	if p.Status != StatusPassed {
		panic("proposal has not passed")
	}
	if runtime.ChainHeight() < p.ExecutableAt {
		panic("timelock has not elapsed")
	}

	res := s.Exec.Execute(p)
	p.Status = StatusExecuted
	p.ExecResult = res
	return res
}

func (s *Station) GetProposal(propID uint64) *Proposal {
	v := s.Proposals.Get(padID(propID))
	if v == nil {
		return nil
	}
	return v.(*Proposal)
}

func (s *Station) mustGet(propID uint64) *Proposal {
	p := s.GetProposal(propID)
	if p == nil {
		panic("proposal not found")
	}
	return p
}

func padID(id uint64) string {
	raw := strconv.FormatUint(id, 10)
	if len(raw) >= 10 {
		return raw
	}
	return strings.Repeat("0", 10-len(raw)) + raw
}

func StatusLabel(st ProposalStatus) string {
	switch st {
	case StatusActive:
		return "ACTIVE"
	case StatusPassed:
		return "PASSED"
	case StatusRejected:
		return "REJECTED"
	case StatusExecuted:
		return "EXECUTED"
	case StatusCancelled:
		return "CANCELLED"
	default:
		return "UNKNOWN"
	}
}

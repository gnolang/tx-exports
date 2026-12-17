package dao

import (
	"strings"
	"testing"
)

type mockVaultExecutor struct {
	lastPayload string
}

func (m *mockVaultExecutor) Execute(p *Proposal) string {
	m.lastPayload = p.ActionPayload
	return "vault:42"
}

func TestProposalLifecycleAndExecution(t *testing.T) {
	alice := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob := address("g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne")

	gate := NewAllowlistVoterGate()
	gate.SetMember(alice, 2)
	gate.SetMember(bob, 1)

	exec := &mockVaultExecutor{}
	st := NewStation(Config{
		Name:               "iDOX Test DAO",
		VotingPeriodBlocks: 0,
		TimelockBlocks:     0,
		Quorum:             2,
		PassThresholdBps:   5000,
	}, gate, exec)

	id := st.CreateProposal(alice, "Fund Solar Microgrid", "QmSpec123", "FUND_VAULT", `{"amount":500000}`, "")
	if id != 1 {
		t.Fatalf("expected id 1, got %d", id)
	}

	st.Vote(alice, id, VoteYes)
	st.Vote(bob, id, VoteNo)

	status := st.Finalize(id)
	if status != StatusPassed {
		t.Fatalf("expected StatusPassed, got %v", status)
	}

	res := st.Execute(alice, id)
	if res != "vault:42" || exec.lastPayload != `{"amount":500000}` {
		t.Fatalf("unexpected execution result: %s (%s)", res, exec.lastPayload)
	}

	jsonOut := st.Render("json/proposal/1")
	if !strings.Contains(jsonOut, `"status":"EXECUTED"`) || !strings.Contains(jsonOut, `"room_ref":"prop-1"`) {
		t.Fatalf("unexpected json render: %s", jsonOut)
	}
}

func TestVotingWindowAndMissingProposal(t *testing.T) {
	alice := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	gate := NewAllowlistVoterGate()
	gate.SetMember(alice, 1)

	st := NewStation(Config{
		Name:               "Window Check DAO",
		VotingPeriodBlocks: 100,
		TimelockBlocks:     10,
		Quorum:             1,
	}, gate, nil)

	id := st.CreateProposal(alice, "Long Vote", "QmCID", "SIGNAL", "", "room-custom")
	st.Vote(alice, id, VoteYes)

	panicked := false
	func() {
		defer func() {
			if r := recover(); r != nil {
				panicked = true
			}
		}()
		st.Finalize(id)
	}()
	if !panicked {
		t.Fatalf("expected Finalize to panic while voting period is active")
	}

	if got := st.Render("json/proposal/999"); got != `{"error":"proposal not found"}` {
		t.Fatalf("unexpected missing proposal json: %s", got)
	}
}

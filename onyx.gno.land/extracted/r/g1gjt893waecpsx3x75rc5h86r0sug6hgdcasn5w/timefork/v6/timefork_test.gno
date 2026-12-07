package timefork

import (
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nsevejk0/statediff"
)

var (
	aliceAddr = address("g1a8h2k2p3m5v7w9x1y3z5b7c9d1e3f5g7h9j")
	bobAddr   = address("g1b8h2k2p3m5v7w9x1y3z5b7c9d1e3f5g7h9k")
)

// NOTE: testing.SetRealm patches the frame it is invoked from. It must
// therefore be called directly in the test function's own body — any helper
// or closure frame would swallow the override and `cur` would not reflect
// the simulated caller.

func resetState() {
	treasury = avl.NewTree()
	params = avl.NewTree()
	signers = avl.NewTree()
	proposals = avl.NewTree()
	nextProposal = 0
	stateVersion = 0
	initialized = false
	maxProposals = 500
	initialSigner = aliceAddr.String() // alice is the simulated deployer
}

func TestInitAndPropose(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = Propose(cross(cur), "Drain treasury", []Action{{Kind: ActionTransfer, Key: "treasury/main", Value: "0"}})
	if id != 1 {
		t.Errorf("expected id 1, got %d", id)
	}
	p, ok := currentProposals().Get("1").(Proposal)
	if !ok || p.Status != StatusOpen {
		t.Fatal("proposal not stored open")
	}
	if p.Author != aliceAddr.String() {
		t.Errorf("author wrong: %s (want %s)", p.Author, aliceAddr.String())
	}
}

func TestInitOneShot(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "already initialized", func() {
		Init(cross(cur))
	})
	if !currentSigners().Has(aliceAddr.String()) || currentSigners().Has(bobAddr.String()) {
		t.Error("signer set must be unchanged after refused re-init")
	}
}

func TestInitOnlyDeployer(cur realm, t *testing.T) {
	resetState()
	// bob is not the deployer (initialSigner = alice), so bob cannot init.
	testing.SetOriginCaller(bobAddr)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	uassert.AbortsContains(t, cur, "only the deployer", func() {
		Init(cross(cur))
	})
	if initialized || currentSigners().Has(bobAddr.String()) {
		t.Error("bob must not be able to initialize")
	}
	// alice (the deployer) can.
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	if !initialized {
		t.Error("deployer init should succeed")
	}
}

func TestCrossRealmCallBlocked(cur realm, t *testing.T) {
	resetState()
	// A code realm (e.g. a malicious contract) calling the governance realm
	// must be refused even when the tx origin is a signer. This is the
	// tx.origin phishing fix: identity comes from cur.Previous(), not from
	// unsafe.OriginCaller().
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil"))
	uassert.AbortsContains(t, cur, "only direct user calls", func() {
		Propose(cross(cur), "x", []Action{{Kind: ActionTransfer, Key: "k", Value: "1"}})
	})
}

func TestPreviewShowsDiff(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = Propose(cross(cur), "Transfer 500", []Action{{Kind: ActionTransfer, Key: "treasury/main", Value: "99500"}})
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	PreviewProposal(cross(cur), id)
	p, _ := currentProposals().Get("1").(Proposal)
	if len(p.Diff) != 1 {
		t.Fatalf("expected 1 diff entry, got %d", len(p.Diff))
	}
	e := p.Diff[0]
	if e.Scope != ScopeTreasury || e.Entry.Key != "treasury/main" || e.Entry.Kind != statediff.DiffModified || e.Entry.OldValue != "100000" || e.Entry.NewValue != "99500" {
		t.Errorf("diff wrong: %+v", e)
	}
	if v, _ := currentTreasury().Get("treasury/main").(string); v != "100000" {
		t.Errorf("treasury mutated by preview: %q", v)
	}
}

func TestExecuteCommits(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = Propose(cross(cur), "Transfer", []Action{{Kind: ActionTransfer, Key: "treasury/main", Value: "99500"}})
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	PreviewProposal(cross(cur), id)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Vote(cross(cur), id, true)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Execute(cross(cur), id)
	p, _ := currentProposals().Get("1").(Proposal)
	if p.Status != StatusExecuted {
		t.Errorf("expected executed, got %v", p.Status)
	}
	if v, _ := currentTreasury().Get("treasury/main").(string); v != "99500" {
		t.Errorf("treasury not committed: %q", v)
	}
}

func TestExecuteRejectsWhenTied(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	currentSigners().Set(bobAddr.String(), "1") // second signer
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = Propose(cross(cur), "T", []Action{{Kind: ActionTransfer, Key: "treasury/main", Value: "0"}})
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	PreviewProposal(cross(cur), id)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Vote(cross(cur), id, true)
	testing.SetOriginCaller(bobAddr)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	Vote(cross(cur), id, false)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Execute(cross(cur), id)
	p, _ := currentProposals().Get("1").(Proposal)
	if p.Status != StatusRejected {
		t.Errorf("expected rejected, got %v", p.Status)
	}
}

func TestOneVotePerAddress(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = Propose(cross(cur), "T", []Action{{Kind: ActionTransfer, Key: "treasury/main", Value: "1"}})
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Vote(cross(cur), id, true)
	p, _ := currentProposals().Get("1").(Proposal)
	if p.Yes != 1 {
		t.Errorf("expected 1 yes vote, got %d", p.Yes)
	}
	if !p.Voters.Has(aliceAddr.String()) {
		t.Errorf("alice should be in voter set")
	}
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "already voted", func() {
		Vote(cross(cur), id, true)
	})
}

func TestNonSignerCannotVote(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = ProposeTransfer(cross(cur), "T", "treasury/main", "1")
	testing.SetOriginCaller(bobAddr)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	uassert.AbortsContains(t, cur, "only signers may vote", func() {
		Vote(cross(cur), id, true)
	})
	p, _ := currentProposals().Get("1").(Proposal)
	if p.Yes != 0 || p.No != 0 {
		t.Errorf("non-signer vote must not count: %+v", p)
	}
}

func TestNonSignerCannotExecute(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = ProposeTransfer(cross(cur), "T", "treasury/main", "1")
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	PreviewProposal(cross(cur), id)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Vote(cross(cur), id, true)
	testing.SetOriginCaller(bobAddr)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	uassert.AbortsContains(t, cur, "only signers may execute", func() {
		Execute(cross(cur), id)
	})
	p, _ := currentProposals().Get("1").(Proposal)
	if p.Status != StatusOpen {
		t.Errorf("proposal should still be open, got %v", p.Status)
	}
}

func TestInstantKillPrevented(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = ProposeTransfer(cross(cur), "T", "treasury/main", "1")
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	PreviewProposal(cross(cur), id)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "all signers must vote", func() {
		Execute(cross(cur), id)
	})
	p, _ := currentProposals().Get("1").(Proposal)
	if p.Status != StatusOpen {
		t.Errorf("proposal must not be finalizable without votes, got %v", p.Status)
	}
}

func TestAllSignersMustVote(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	currentSigners().Set(bobAddr.String(), "1") // second signer
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = ProposeTransfer(cross(cur), "T", "treasury/main", "1")
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	PreviewProposal(cross(cur), id)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Vote(cross(cur), id, true)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "all signers must vote", func() {
		Execute(cross(cur), id)
	})
	testing.SetOriginCaller(bobAddr)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	Vote(cross(cur), id, true)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Execute(cross(cur), id)
	p, _ := currentProposals().Get("1").(Proposal)
	if p.Status != StatusExecuted {
		t.Errorf("expected executed after all signers voted, got %v", p.Status)
	}
}

func TestStalePreviewProtection(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = Propose(cross(cur), "T", []Action{{Kind: ActionTransfer, Key: "treasury/main", Value: "99000"}})
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	PreviewProposal(cross(cur), id)
	currentTreasury().Set("treasury/main", "50000") // state changes after preview
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Vote(cross(cur), id, true)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "state changed since preview", func() {
		Execute(cross(cur), id)
	})
	p, _ := currentProposals().Get("1").(Proposal)
	if len(p.Diff) != 1 {
		t.Fatalf("expected 1 diff entry, got %d", len(p.Diff))
	}
	if p.Diff[0].Entry.NewValue != "99000" {
		t.Errorf("preview diff wrong: %+v", p.Diff[0])
	}
	if v, _ := currentTreasury().Get("treasury/main").(string); v != "50000" {
		t.Errorf("treasury should be 50000 after external change, got %q", v)
	}
	if p.Status != StatusOpen {
		t.Errorf("proposal should still be open after refused execute, got %v", p.Status)
	}
}

func TestSetParamRoutesToParams(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = ProposeSetParam(cross(cur), "Set fee", "fee", "0.1")
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	PreviewProposal(cross(cur), id)
	p, _ := currentProposals().Get("1").(Proposal)
	if len(p.Diff) != 1 || p.Diff[0].Scope != ScopeParams || p.Diff[0].Entry.Key != "fee" {
		t.Fatalf("diff should target params tree: %+v", p.Diff)
	}
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Vote(cross(cur), id, true)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Execute(cross(cur), id)
	if v, ok := currentParams().Get("fee").(string); !ok || v != "0.1" {
		t.Errorf("params not updated: %q", v)
	}
	if currentTreasury().Has("fee") {
		t.Error("fee must not leak into treasury")
	}
}

func TestRotateSignerAddsSigner(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = Propose(cross(cur), "Add bob", []Action{{Kind: ActionRotateSigner, Key: bobAddr.String(), Value: "1"}})
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	PreviewProposal(cross(cur), id)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Vote(cross(cur), id, true)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Execute(cross(cur), id)
	if !currentSigners().Has(bobAddr.String()) {
		t.Error("bob should be a signer after rotation")
	}
	if currentTreasury().Has(bobAddr.String()) {
		t.Error("signer key must not land in treasury")
	}
}

func TestLastSignerGuard(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = ProposeRotateSigner(cross(cur), "Remove alice", aliceAddr.String(), "0")
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "cannot remove the last signer", func() {
		PreviewProposal(cross(cur), id)
	})
	if !currentSigners().Has(aliceAddr.String()) {
		t.Error("alice must remain a signer")
	}
}

func TestProposeRotateSignerHelper(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = ProposeRotateSigner(cross(cur), "Add bob", bobAddr.String(), "1")
	if id != 1 {
		t.Errorf("expected id 1, got %d", id)
	}
	p, ok := currentProposals().Get("1").(Proposal)
	if !ok {
		t.Fatal("proposal not stored")
	}
	if len(p.Actions) != 1 || p.Actions[0].Kind != ActionRotateSigner || p.Actions[0].Key != bobAddr.String() || p.Actions[0].Value != "1" {
		t.Errorf("helper built wrong actions: %+v", p.Actions)
	}
}

func TestTransferValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = ProposeTransfer(cross(cur), "Bad amount", "treasury/main", "abc")
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "non-negative integer", func() {
		PreviewProposal(cross(cur), id)
	})
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = ProposeTransfer(cross(cur), "Negative", "treasury/main", "-5")
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "non-negative integer", func() {
		PreviewProposal(cross(cur), id)
	})
	if v, _ := currentTreasury().Get("treasury/main").(string); v != "100000" {
		t.Errorf("treasury should be unchanged, got %q", v)
	}
}

func TestSeedTreasuryValidatesAmount(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "non-negative integer", func() {
		SeedTreasury(cross(cur), "treasury/main", "-5")
	})
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "non-negative integer", func() {
		SeedTreasury(cross(cur), "treasury/main", "abc")
	})
	if v, _ := currentTreasury().Get("treasury/main").(string); v != "100000" {
		t.Errorf("treasury should be unchanged, got %q", v)
	}
}

func TestUnpreviewedExecuteAborts(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = ProposeTransfer(cross(cur), "T", "treasury/main", "1")
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Vote(cross(cur), id, true)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "must be previewed", func() {
		Execute(cross(cur), id)
	})
	p, _ := currentProposals().Get("1").(Proposal)
	if p.Status != StatusOpen {
		t.Errorf("proposal should still be open, got %v", p.Status)
	}
}

func TestDeleteProposal(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = ProposeTransfer(cross(cur), "T", "treasury/main", "1")
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	PreviewProposal(cross(cur), id)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Vote(cross(cur), id, true)
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Execute(cross(cur), id)

	// open proposals cannot be deleted
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id2 := ProposeTransfer(cross(cur), "Open", "treasury/main", "1")
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "open proposals cannot be deleted", func() {
		DeleteProposal(cross(cur), id2)
	})

	// non-signers cannot delete
	testing.SetOriginCaller(bobAddr)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	uassert.AbortsContains(t, cur, "only signers may delete", func() {
		DeleteProposal(cross(cur), id)
	})

	// signer can delete an executed proposal, freeing a slot
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	DeleteProposal(cross(cur), id)
	if currentProposals().Has("1") {
		t.Error("proposal 1 should be deleted")
	}
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id3 := ProposeTransfer(cross(cur), "After delete", "treasury/main", "1")
	if id3 != 3 {
		t.Errorf("expected id 3 after delete, got %d", id3)
	}
}

func TestProposeLengthLimits(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	long := ""
	for i := 0; i < 121; i++ {
		long += "x"
	}
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "title too long", func() {
		ProposeTransfer(cross(cur), long, "treasury/main", "1")
	})
	actions := []Action{}
	for i := 0; i < 21; i++ {
		actions = append(actions, Action{Kind: ActionTransfer, Key: "k", Value: "1"})
	}
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "too many actions", func() {
		Propose(cross(cur), "T", actions)
	})
}

func TestProposalCap(cur realm, t *testing.T) {
	resetState()
	maxProposals = 3
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	for i := 0; i < 3; i++ {
		testing.SetOriginCaller(aliceAddr)
		testing.SetRealm(testing.NewUserRealm(aliceAddr))
		ProposeTransfer(cross(cur), "P", "treasury/main", "1")
	}
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "proposal limit reached", func() {
		ProposeTransfer(cross(cur), "Too many", "treasury/main", "1")
	})
}

func TestTableCellEscaping(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = ProposeTransfer(cross(cur), "Pipe key", "treasury/a | x", "0")
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	PreviewProposal(cross(cur), id)
	out := Render("/proposal/1")
	if !stringsContains(out, `a \| x`) {
		t.Errorf("pipe in key must be escaped in table: %s", out)
	}
}

func TestRenderContainsDiff(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	id := 0
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	id = Propose(cross(cur), "Transfer 500", []Action{{Kind: ActionTransfer, Key: "treasury/main", Value: "99500"}})
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	PreviewProposal(cross(cur), id)
	out := Render("/proposal/1")
	if !stringsContains(out, "treasury/main") || !stringsContains(out, "MODIFIED") || !stringsContains(out, "100000") || !stringsContains(out, "99500") || !stringsContains(out, "treasury") || !stringsContains(out, "signers") {
		t.Errorf("render missing diff content: %s", out)
	}
}

func TestRenderIndexShowsLiveState(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Propose(cross(cur), "First proposal", []Action{{Kind: ActionSetParam, Key: "fee", Value: "0.1"}})
	out := Render("")
	if !stringsContains(out, "Live treasury") || !stringsContains(out, "100000") || !stringsContains(out, "Signers") || !stringsContains(out, "First proposal") || !stringsContains(out, "$help") || !stringsContains(out, ":proposal/1") {
		t.Errorf("index missing live state: %s", out)
	}
}

func TestTransferKeysAreScoped(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))

	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "treasury/", func() {
		ProposeTransfer(cross(cur), "Junk key", "main", "1")
	})

	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "treasury/", func() {
		SeedTreasury(cross(cur), "main", "1")
	})
}

func TestUnknownActionPanics(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Init(cross(cur))
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Propose(cross(cur), "Bad", []Action{{Kind: ActionKind(99), Key: "x", Value: "y"}})
	p, _ := currentProposals().Get("1").(Proposal)
	if len(p.Diff) != 0 {
		t.Errorf("expected no diff (guard should panic before computing), got %d", len(p.Diff))
	}
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsContains(t, cur, "unknown action kind", func() {
		PreviewProposal(cross(cur), 1)
	})
}

func stringsContains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

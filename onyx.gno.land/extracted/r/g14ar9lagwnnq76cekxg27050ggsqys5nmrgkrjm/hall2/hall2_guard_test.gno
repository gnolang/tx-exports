package hall2

import "testing"

// hall2-specific tests: break-glass guardian, circuit breaker, execution
// delay, and the solvency invariant that defines this upgrade over v1.

func TestResetClearsGuardianAndPause(cur realm, t *testing.T) {
	reset()
	if Guardian() != noAddr {
		t.Fatal("guardian should start unset")
	}
	if IsPaused() {
		t.Fatal("realm should start unpaused")
	}
}

func TestSetGuardianIsBootstrapOnly(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 1_000_000, func(cur realm) { SetGuardian(cur, bob) })
	if Guardian() != bob {
		t.Fatal("guardian not set")
	}
	// a second set is refused by anyone, even the current guardian
	v := fails(cur, bob, 0, func(cur realm) { SetGuardian(cur, carol) })
	if v == nil {
		t.Fatal("second SetGuardian should abort")
	}
	if Guardian() != bob {
		t.Fatal("guardian changed outside a proposal")
	}
}

func TestPauseBlocksPayoutUntilUnpaused(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)
	act(cur, alice, 1_000_000, func(cur realm) { SetGuardian(cur, alice) })
	act(cur, alice, 4_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "patch the roof", "after the long rain", bob, 2_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "aye") })
	testing.SetHeight(1000 + VotingBlocks + 1)
	act(cur, alice, 0, func(cur realm) { Finalize(cur, id) })

	p, _ := GetProposal(id)
	if p.Status != StatusPassed {
		t.Fatalf("status=%d want passed %d", p.Status, StatusPassed)
	}
	eta := p.Eta
	testing.SetHeight(eta + 1)

	// execution fires normally
	act(cur, alice, 0, func(cur realm) { Execute(cur, id) })
	p, _ = GetProposal(id)
	if p.Status != StatusExecuted {
		t.Fatalf("status=%d want executed %d", p.Status, StatusExecuted)
	}

	// now the same flow while paused must refuse Execute
	var id2 int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id2 = Propose(cur, "repaint the sign", "the wood is grey", carol, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id2, true, "aye") })
	testing.SetHeight(1000 + 2*(VotingBlocks+1) + 1)
	act(cur, alice, 0, func(cur realm) { Finalize(cur, id2) })
	p2, _ := GetProposal(id2)
	testing.SetHeight(p2.Eta + 1)

	act(cur, alice, 0, func(cur realm) { Pause(cur) })
	if !IsPaused() {
		t.Fatal("should be paused now")
	}
	v := fails(cur, alice, 0, func(cur realm) { Execute(cur, id2) })
	if v == nil {
		t.Fatal("Execute while paused should abort")
	}

	act(cur, alice, 0, func(cur realm) { Unpause(cur) })
	if IsPaused() {
		t.Fatal("should be unpaused again")
	}
	act(cur, alice, 0, func(cur realm) { Execute(cur, id2) })
	p2, _ = GetProposal(id2)
	if p2.Status != StatusExecuted {
		t.Fatalf("status=%d want executed after unpause", p2.Status)
	}
}

func TestGuardianChangeRunsThroughAProposal(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)
	act(cur, alice, 1_000_000, func(cur realm) { SetGuardian(cur, alice) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = ProposeGuardianChange(cur, bob, "rotate the keys", "alice steps down")
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "yes") })
	testing.SetHeight(1000 + VotingBlocks + 1)
	act(cur, alice, 0, func(cur realm) { Finalize(cur, id) })

	p, _ := GetProposal(id)
	testing.SetHeight(p.Eta + 1)
	act(cur, alice, 0, func(cur realm) { Execute(cur, id) })

	if Guardian() != bob {
		t.Fatalf("guardian=%s want bob", Guardian().String())
	}
	p, _ = GetProposal(id)
	if p.Status != StatusExecuted {
		t.Fatalf("status=%d want executed", p.Status)
	}
	// bond refunded, treasury back to the seat deposit
	if Treasury() != 5_000_000 {
		t.Fatalf("treasury=%d want 5000000 (bond returned)", Treasury())
	}
}

func TestGuardianChangeRefusesSameAddress(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)
	act(cur, alice, 1_000_000, func(cur realm) { SetGuardian(cur, alice) })
	v := fails(cur, alice, 1_000_000, func(cur realm) {
		ProposeGuardianChange(cur, alice, "noop", "same guardian")
	})
	if v == nil {
		t.Fatal("proposing the same guardian should abort")
	}
}

func TestSpendableAndShortfallViews(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)
	if got := Spendable(); got != 0 {
		t.Fatalf("spendable=%d want 0 (all staked)", got)
	}
	treasury = 6_000_000 // simulate a donation on top of the seat
	if got := Spendable(); got != 1_000_000 {
		t.Fatalf("spendable=%d want 1000000", got)
	}
	if got := Shortfall(); got != 0 {
		t.Fatalf("shortfall=%d want 0", got)
	}
	treasury = 4_000_000 // drop below liabilities: the UI must show this
	if got := Shortfall(); got != 1_000_000 {
		t.Fatalf("shortfall=%d want 1000000", got)
	}
	if got := Spendable(); got != 0 {
		t.Fatalf("spendable=%d want 0 when insolvent", got)
	}
}

func TestProposeCannotSpendBeyondFreeMoney(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)
	// free = 0, so any spend is refused
	v := fails(cur, alice, 1_000_000, func(cur realm) {
		Propose(cur, "buy a barrel", "stale ale", bob, 1_000_000)
	})
	if v == nil {
		t.Fatal("spend beyond free money should abort at propose")
	}
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })
	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "buy a barrel", "stale ale", bob, 2_000_000)
	})
	if id != 1 {
		t.Fatalf("id=%d want 1", id)
	}
}

func TestExecuteRefusesBeforeDelayElapses(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)
	act(cur, alice, 4_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "new stools", "the old ones broke", bob, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "yes") })
	testing.SetHeight(1000 + VotingBlocks + 1)
	act(cur, alice, 0, func(cur realm) { Finalize(cur, id) })

	p, _ := GetProposal(id)
	if p.Status != StatusPassed {
		t.Fatalf("status=%d want passed", p.Status)
	}
	// still before Eta: execute must refuse
	v := fails(cur, alice, 0, func(cur realm) { Execute(cur, id) })
	if v == nil {
		t.Fatal("Execute before the delay should abort")
	}
	testing.SetHeight(p.Eta + 1)
	act(cur, alice, 0, func(cur realm) { Execute(cur, id) })
	p, _ = GetProposal(id)
	if p.Status != StatusExecuted {
		t.Fatalf("status=%d want executed after the delay", p.Status)
	}
}

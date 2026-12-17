package hearthrules

import "testing"

func TestNoRulesBrokenWhenHealthy(t *testing.T) {
	m := Mandate{MaxLockupSecs: 604800, ExitOnLockup: true, StallWindowSecs: 86400}
	if v := Evaluate(m, 604800, false, 1000, 1500); len(v) != 0 {
		t.Fatalf("unexpected verdicts: %v", v)
	}
}

func TestLockupAboveLimitAsksForExit(t *testing.T) {
	m := Mandate{MaxLockupSecs: 604800, ExitOnLockup: true}
	v := Evaluate(m, 1209600, false, 0, 0)
	if len(v) != 1 || v[0].Rule != RuleLockup || v[0].Action != ActionExit {
		t.Fatalf("got %v", v)
	}
}

func TestLockupWithoutExitFlagOnlyAlerts(t *testing.T) {
	m := Mandate{MaxLockupSecs: 604800}
	v := Evaluate(m, 1209600, false, 0, 0)
	if len(v) != 1 || v[0].Action != ActionAlert {
		t.Fatalf("got %v", v)
	}
}

func TestHaltPausesDepositsNeverExits(t *testing.T) {
	v := Evaluate(Mandate{}, 0, true, 0, 0)
	if len(v) != 1 || v[0].Rule != RuleHalt || v[0].Action != ActionPauseDeposits {
		t.Fatalf("got %v", v)
	}
}

func TestStallOnlyAfterWindowAndOnlyIfYieldEverArrived(t *testing.T) {
	m := Mandate{StallWindowSecs: 100}
	if v := Evaluate(m, 0, false, 0, 1000); len(v) != 0 {
		t.Fatalf("never-earned owner must not trigger stall: %v", v)
	}
	if v := Evaluate(m, 0, false, 950, 1000); len(v) != 0 {
		t.Fatalf("inside window: %v", v)
	}
	v := Evaluate(m, 0, false, 800, 1000)
	if len(v) != 1 || v[0].Rule != RuleStall {
		t.Fatalf("got %v", v)
	}
}

func TestZeroMandateSwitchesRulesOff(t *testing.T) {
	if v := Evaluate(Mandate{}, 99999999, false, 1, 99999999); len(v) != 0 {
		t.Fatalf("got %v", v)
	}
}

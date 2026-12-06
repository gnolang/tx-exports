package venue

import "testing"

func TestRiskConfigValidation(t *testing.T) {
	valid := RiskConfig{
		MaxTradeBps:      2_500,
		MaxSlippageBps:   100,
		MaxDrawdownBps:   1_500,
		PerfFeeBps:       1_500,
		MinLeaderDeposit: 100_000,
	}
	if err := valid.Validate(); err != nil {
		t.Fatalf("expected valid config, got %v", err)
	}

	invalidCases := []RiskConfig{
		{MaxTradeBps: 499, MaxSlippageBps: 100, MaxDrawdownBps: 1500, PerfFeeBps: 1000, MinLeaderDeposit: 100_000},
		{MaxTradeBps: 5001, MaxSlippageBps: 100, MaxDrawdownBps: 1500, PerfFeeBps: 1000, MinLeaderDeposit: 100_000},
		{MaxTradeBps: 2500, MaxSlippageBps: 9, MaxDrawdownBps: 1500, PerfFeeBps: 1000, MinLeaderDeposit: 100_000},
		{MaxTradeBps: 2500, MaxSlippageBps: 501, MaxDrawdownBps: 1500, PerfFeeBps: 1000, MinLeaderDeposit: 100_000},
		{MaxTradeBps: 2500, MaxSlippageBps: 100, MaxDrawdownBps: 499, PerfFeeBps: 1000, MinLeaderDeposit: 100_000},
		{MaxTradeBps: 2500, MaxSlippageBps: 100, MaxDrawdownBps: 5001, PerfFeeBps: 1000, MinLeaderDeposit: 100_000},
		{MaxTradeBps: 2500, MaxSlippageBps: 100, MaxDrawdownBps: 1500, PerfFeeBps: -1, MinLeaderDeposit: 100_000},
		{MaxTradeBps: 2500, MaxSlippageBps: 100, MaxDrawdownBps: 1500, PerfFeeBps: 2501, MinLeaderDeposit: 100_000},
		{MaxTradeBps: 2500, MaxSlippageBps: 100, MaxDrawdownBps: 1500, PerfFeeBps: 1000, MinLeaderDeposit: 9_999},
	}
	for i, cfg := range invalidCases {
		if err := cfg.Validate(); err == nil {
			t.Fatalf("case %d: expected validation error", i)
		}
	}
}

func TestOperatorSpecValidation(t *testing.T) {
	human := OperatorSpec{
		Addr: address("g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp"),
		Kind: OperatorKindHuman,
	}
	if err := human.Validate(); err != nil {
		t.Fatalf("expected valid human operator, got %v", err)
	}

	botBad := OperatorSpec{
		Addr: address("g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp"),
		Kind: OperatorKindBot,
	}
	if err := botBad.Validate(); err == nil {
		t.Fatal("expected error for bot operator without PkgPath")
	}

	botGood := OperatorSpec{
		Addr:    address("g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp"),
		PkgPath: "gno.land/r/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/grid_bot",
		Kind:    OperatorKindBot,
	}
	if err := botGood.Validate(); err != nil {
		t.Fatalf("expected valid bot operator, got %v", err)
	}
}

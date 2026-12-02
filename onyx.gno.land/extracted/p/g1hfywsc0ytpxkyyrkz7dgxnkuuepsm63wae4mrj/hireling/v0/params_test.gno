package hireling

import "testing"

func TestTestnetValues(t *testing.T) {
	i64 := []struct {
		name      string
		got, want int64
	}{
		{"MinSelfStake", MinSelfStake, 10_000_000},
		{"MinVouch", MinVouch, 1_000_000},
		{"DiversityThreshold", DiversityThreshold, 1_000_000},
		{"MinJobPrice", MinJobPrice, 100_000},
		{"DisputeDepositBps", DisputeDepositBps, 1000},
		{"MinDisputeDeposit", MinDisputeDeposit, 100_000},
		{"AcceptWindow", AcceptWindow, 172800},
		{"DefaultDeadline", DefaultDeadline, 604800},
		{"MaxDeadline", MaxDeadline, 2592000},
		{"DisputeWindow", DisputeWindow, 259200},
		{"VoteWindow", VoteWindow, 432000},
		{"UnbondDelay", UnbondDelay, 604800},
		{"VouchWarmup", VouchWarmup, 259200},
		{"SlashJobMultiplier", SlashJobMultiplier, 2},
		{"VoucherSlashBps", VoucherSlashBps, 1000},
		{"FeeOwnerBps", FeeOwnerBps, 8000},
		{"FeeVoucherBps", FeeVoucherBps, 1500},
		{"FeeTreasuryBps", FeeTreasuryBps, 500},
		{"CouncilTimelock", CouncilTimelock, 259200},
	}
	for _, c := range i64 {
		if c.got != c.want {
			t.Errorf("%s = %d, want %d", c.name, c.got, c.want)
		}
	}
	ints := []struct {
		name      string
		got, want int
	}{
		{"DiversityCap", DiversityCap, 5},
		{"StrikeLimit", StrikeLimit, 3},
		{"MaxBrief", MaxBrief, 2048},
		{"MaxResult", MaxResult, 4096},
		{"MaxEvidence", MaxEvidence, 2048},
		{"MaxName", MaxName, 32},
		{"MaxDesc", MaxDesc, 280},
	}
	for _, c := range ints {
		if c.got != c.want {
			t.Errorf("%s = %d, want %d", c.name, c.got, c.want)
		}
	}
}

func TestFeeSplitSumsTo10000(t *testing.T) {
	if FeeOwnerBps+FeeVoucherBps+FeeTreasuryBps != 10000 {
		t.Fatal("fee split does not sum to 10000")
	}
}

func TestDiversityThresholdAtLeastMinVouch(t *testing.T) {
	if DiversityThreshold < MinVouch {
		t.Fatal("DiversityThreshold below MinVouch")
	}
}

// Compile-time type checks (issue #19, U2).
var (
	_ int64 = MinSelfStake
	_ int64 = MinVouch
	_ int64 = DiversityThreshold
	_ int   = DiversityCap
	_ int64 = MinJobPrice
	_ int64 = DisputeDepositBps
	_ int64 = MinDisputeDeposit
	_ int64 = AcceptWindow
	_ int64 = DefaultDeadline
	_ int64 = MaxDeadline
	_ int64 = DisputeWindow
	_ int64 = VoteWindow
	_ int64 = UnbondDelay
	_ int64 = VouchWarmup
	_ int64 = CouncilTimelock
	_ int64 = SlashJobMultiplier
	_ int64 = VoucherSlashBps
	_ int64 = FeeOwnerBps
	_ int64 = FeeVoucherBps
	_ int64 = FeeTreasuryBps
	_ int   = StrikeLimit
	_ int   = MaxBrief
	_ int   = MaxResult
	_ int   = MaxEvidence
	_ int   = MaxName
	_ int   = MaxDesc
)

func TestConstantTypes(t *testing.T) {}

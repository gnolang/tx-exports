package venue

import (
	"errors"

	"gno.land/p/nt/ufmt/v0"
)

const (
	// OperatorKindHuman denotes a Phase 1 human leader EOA.
	OperatorKindHuman = "HUMAN"
	// OperatorKindBot denotes a Phase 2 autonomous strategy realm (e.g. grid bot).
	OperatorKindBot = "BOT"

	// Bounded risk-guardrail constants enforced at vault creation.
	MinTradeBps         int64 = 500    // 5.00%
	MaxTradeBps         int64 = 5_000  // 50.00%
	MinSlippageBps      int64 = 10     // 0.10%
	MaxSlippageBps      int64 = 500    // 5.00%
	MinDrawdownBps      int64 = 500    // 5.00%
	MaxDrawdownBps      int64 = 5_000  // 50.00%
	MaxPerfFeeBps       int64 = 2_500  // 25.00%
	MinProtocolSkinBase int64 = 10_000 // 0.01 GNOT (in ugnot/wugnot)
)

// OperatorSpec identifies the authorized trading operator for a vault.
//
// Phase 1 sets Addr to the human Leader's EOA with Kind = OperatorKindHuman.
// Phase 2 sets Addr to chain.PackageAddress(botPkgPath) with Kind = OperatorKindBot,
// allowing an autonomous on-chain Grid Trading Bot realm to execute trades
// through the identical Vault custody and risk-guardrail layer.
type OperatorSpec struct {
	Addr    address
	PkgPath string
	Kind    string
}

// Validate ensures the OperatorSpec is well-formed.
func (o OperatorSpec) Validate() error {
	if !o.Addr.IsValid() || o.Addr == address("") {
		return errors.New("venue: invalid operator address")
	}
	switch o.Kind {
	case OperatorKindHuman:
		return nil
	case OperatorKindBot:
		if o.PkgPath == "" {
			return errors.New("venue: bot operator requires PkgPath")
		}
		return nil
	default:
		return ufmt.Errorf("venue: unknown operator kind %q", o.Kind)
	}
}

// RiskConfig holds bounded immutable safety parameters for a vault.
type RiskConfig struct {
	MaxTradeBps      int64
	MaxSlippageBps   int64
	MaxDrawdownBps   int64
	PerfFeeBps       int64
	MinLeaderDeposit int64
}

// Validate checks that every guardrail sits inside protocol safety bounds.
func (r RiskConfig) Validate() error {
	if r.MaxTradeBps < MinTradeBps || r.MaxTradeBps > MaxTradeBps {
		return ufmt.Errorf("venue: maxTradeBps %d outside [%d, %d]", r.MaxTradeBps, MinTradeBps, MaxTradeBps)
	}
	if r.MaxSlippageBps < MinSlippageBps || r.MaxSlippageBps > MaxSlippageBps {
		return ufmt.Errorf("venue: maxSlippageBps %d outside [%d, %d]", r.MaxSlippageBps, MinSlippageBps, MaxSlippageBps)
	}
	if r.MaxDrawdownBps < MinDrawdownBps || r.MaxDrawdownBps > MaxDrawdownBps {
		return ufmt.Errorf("venue: maxDrawdownBps %d outside [%d, %d]", r.MaxDrawdownBps, MinDrawdownBps, MaxDrawdownBps)
	}
	if r.PerfFeeBps < 0 || r.PerfFeeBps > MaxPerfFeeBps {
		return ufmt.Errorf("venue: perfFeeBps %d outside [0, %d]", r.PerfFeeBps, MaxPerfFeeBps)
	}
	if r.MinLeaderDeposit < MinProtocolSkinBase {
		return ufmt.Errorf("venue: minLeaderDeposit %d below protocol minimum %d", r.MinLeaderDeposit, MinProtocolSkinBase)
	}
	return nil
}

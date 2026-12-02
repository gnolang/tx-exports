package verdict6

import (
	"chain/banker"
	"chain/runtime"
	"math/overflow"
	"strconv"
	"strings"

	verdict "gno.land/p/g1pymrz428hx9fwat04ahwxe9y9hlvetjw7y0p2t/verdict2"
	wugnot "gno.land/r/gnoland/wugnot"
)

func readConfiguredState(config ResolverConfig) int64 {
	switch config.Kind {
	case ResolverBalance:
		return banker.NewReadonlyBanker().GetCoin(address(config.Target), "ugnot")
	case ResolverWrappedBalance:
		return wugnot.BalanceOf(address(config.Target))
	case ResolverSupply:
		return banker.NewReadonlyBanker().TotalCoin("ugnot")
	case ResolverWrappedSupply:
		return wugnot.TotalSupply()
	default:
		panic("unsupported resolver")
	}
}

func resolveOutcome(market Market) verdict.Outcome {
	if runtime.ChainHeight() < market.CloseHeight {
		panic("settlement not ready")
	}

	actual := readConfiguredState(market.Resolver)
	outcome := verdict.OutcomeNo
	if actual >= market.Resolver.TargetAmount {
		outcome = verdict.OutcomeYes
	}
	if outcome == verdict.OutcomeYes && market.YesPool == 0 {
		outcome = verdict.OutcomeInvalid
	}
	if outcome == verdict.OutcomeNo && market.NoPool == 0 {
		outcome = verdict.OutcomeInvalid
	}
	return outcome
}

func resolverDescription(market Market) string {
	var b strings.Builder
	b.WriteString("At settlement on or after block ")
	b.WriteString(strconv.FormatInt(market.CloseHeight, 10))
	b.WriteString(", resolves YES when ")

	switch market.Resolver.Kind {
	case ResolverBalance:
		b.WriteString(market.Resolver.Target)
		b.WriteString(" holds at least ")
		b.WriteString(formatResolverAmount(market.Resolver.Kind, market.Resolver.TargetAmount))
		b.WriteString(" GNOT.")
	case ResolverWrappedBalance:
		b.WriteString(market.Resolver.Target)
		b.WriteString(" holds at least ")
		b.WriteString(formatResolverAmount(market.Resolver.Kind, market.Resolver.TargetAmount))
		b.WriteString(" wrapped GNOT.")
	case ResolverSupply:
		b.WriteString("total GNOT supply is at least ")
		b.WriteString(formatResolverAmount(market.Resolver.Kind, market.Resolver.TargetAmount))
		b.WriteString(" GNOT.")
	case ResolverWrappedSupply:
		b.WriteString("total wrapped GNOT supply is at least ")
		b.WriteString(formatResolverAmount(market.Resolver.Kind, market.Resolver.TargetAmount))
		b.WriteString(" wrapped GNOT.")
	default:
		panic("unsupported resolver")
	}
	return b.String()
}

func formatResolverAmount(kind ResolverKind, amount int64) string {
	if kind == ResolverWrappedBalance || kind == ResolverWrappedSupply {
		return strconv.FormatInt(amount, 10)
	}
	formatted := strings.TrimRight(formatGnot(amount), "0")
	return strings.TrimSuffix(formatted, ".")
}

func totalPool(market Market) int64 {
	total, ok := overflow.Add64(market.YesPool, market.NoPool)
	if !ok {
		panic("pool overflow")
	}
	return total
}

func winningPoolFor(market Market, outcome verdict.Outcome) int64 {
	switch outcome {
	case verdict.OutcomeYes:
		return market.YesPool
	case verdict.OutcomeNo:
		return market.NoPool
	default:
		return 0
	}
}

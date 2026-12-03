package vinalize

import (
	"chain/banker"
	"chain/runtime"
	"math/overflow"
	"strconv"
	"strings"

	vinalize "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize"
	feed "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/feed"
	wugnot "gno.land/r/gnoland/wugnot"
	dao "gno.land/r/gov/dao"
	validators "gno.land/r/sys/validators/v0"
)

const (
	govStatusOpen     = 0
	govStatusDenied   = 1
	govStatusAccepted = 2
	govStatusMissing  = 3

	// Price markets refund instead of settling on data this many blocks old;
	// the relayer submits continuously, so a quiet feed cannot settle on an
	// outdated price.
	priceStalenessBlocks = 600
)

// The status markers are realm-emitted by GovDAO's own renderer, which escapes
// every user-supplied field, so proposal content cannot forge them.
func readGovProposalStatus(cur realm, pid string) int64 {
	// The live cur cannot be handed to another realm, so the read crosses.
	rendered := dao.Render(cross(cur), pid)
	switch {
	case strings.Contains(rendered, "- **PROPOSAL HAS BEEN ACCEPTED**"):
		return govStatusAccepted
	case strings.Contains(rendered, "- **PROPOSAL HAS BEEN DENIED**"):
		return govStatusDenied
	case strings.Contains(rendered, "- **Proposal is open for votes**"):
		return govStatusOpen
	default:
		return govStatusMissing
	}
}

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
	case ResolverValsetCount:
		return int64(len(validators.GetValidators()))
	default:
		panic("unsupported resolver")
	}
}

func resolveOutcome(cur realm, market Market) vinalize.Outcome {
	if runtime.ChainHeight() < market.CloseHeight {
		panic("settlement not ready")
	}

	var outcome vinalize.Outcome
	switch market.Resolver.Kind {
	case ResolverGovPasses, ResolverGovDenied:
		status := readGovProposalStatus(cur, market.Resolver.Target)
		switch {
		case status == govStatusOpen || status == govStatusMissing:
			outcome = vinalize.OutcomeInvalid
		case market.Resolver.Kind == ResolverGovPasses && status == govStatusAccepted:
			outcome = vinalize.OutcomeYes
		case market.Resolver.Kind == ResolverGovDenied && status == govStatusDenied:
			outcome = vinalize.OutcomeYes
		default:
			outcome = vinalize.OutcomeNo
		}
	case ResolverPriceAbove:
		value, _, observedHeight, ok := feed.GetPrice(market.Resolver.Target)
		if !ok || observedHeight < runtime.ChainHeight()-priceStalenessBlocks {
			outcome = vinalize.OutcomeInvalid
		} else if value >= market.Resolver.TargetAmount {
			outcome = vinalize.OutcomeYes
		} else {
			outcome = vinalize.OutcomeNo
		}
	case ResolverMatchWin:
		matchID, expected := splitMatchTarget(market.Resolver.Target)
		result, _, ok := feed.GetResult(matchID)
		if !ok {
			outcome = vinalize.OutcomeInvalid
		} else if result == expected {
			outcome = vinalize.OutcomeYes
		} else {
			outcome = vinalize.OutcomeNo
		}
	case ResolverExternalReport:
		switch market.ReportedOutcome {
		case "yes":
			outcome = vinalize.OutcomeYes
		case "no":
			outcome = vinalize.OutcomeNo
		default:
			outcome = vinalize.OutcomeInvalid
		}
	default:
		if readConfiguredState(market.Resolver) >= market.Resolver.TargetAmount {
			outcome = vinalize.OutcomeYes
		} else {
			outcome = vinalize.OutcomeNo
		}
	}
	if outcome == vinalize.OutcomeYes && market.YesPool == 0 {
		return vinalize.OutcomeInvalid
	}
	if outcome == vinalize.OutcomeNo && market.NoPool == 0 {
		return vinalize.OutcomeInvalid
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
	case ResolverGovPasses:
		b.WriteString("GovDAO proposal #")
		b.WriteString(market.Resolver.Target)
		b.WriteString(" has been ACCEPTED.")
	case ResolverGovDenied:
		b.WriteString("GovDAO proposal #")
		b.WriteString(market.Resolver.Target)
		b.WriteString(" has been DENIED.")
	case ResolverValsetCount:
		b.WriteString("the active validator set size is at least ")
		b.WriteString(strconv.FormatInt(market.Resolver.TargetAmount, 10))
		b.WriteString(".")
	case ResolverPriceAbove:
		b.WriteString("the feed price of ")
		b.WriteString(market.Resolver.Target)
		b.WriteString(" is at least ")
		b.WriteString(strconv.FormatInt(market.Resolver.TargetAmount, 10))
		b.WriteString(" scaled units, observed within ")
		b.WriteString(strconv.FormatInt(priceStalenessBlocks, 10))
		b.WriteString(" blocks of settlement.")
	case ResolverMatchWin:
		matchID, expected := splitMatchTarget(market.Resolver.Target)
		b.WriteString("the feed result for match ")
		b.WriteString(matchID)
		b.WriteString(" is ")
		b.WriteString(expected)
		b.WriteString(".")
	case ResolverExternalReport:
		b.WriteString("the linked resolver realm reports yes.")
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

func winningPoolFor(market Market, outcome vinalize.Outcome) int64 {
	switch outcome {
	case vinalize.OutcomeYes:
		return market.YesPool
	case vinalize.OutcomeNo:
		return market.NoPool
	default:
		return 0
	}
}

package vinalize

import (
	"strconv"
	"strings"

	vinalize "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize"
)

const (
	maxListLimit     = uint64(100)
	maxActivityLimit = uint64(50)
)

func activityCount(market Market) uint64 {
	return market.NextActivityID
}

func boundedLimit(limit, maximum uint64) uint64 {
	if limit == 0 || limit > maximum {
		return maximum
	}
	return limit
}

func jsonString(value string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range value {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if r < 0x20 {
				hex := strconv.FormatInt(int64(r), 16)
				b.WriteString(`\u00`)
				for len(hex) < 2 {
					hex = "0" + hex
				}
				b.WriteString(hex)
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}

func statusName(status MarketStatus) string {
	if status == MarketResolved {
		return "resolved"
	}
	return "open"
}

func outcomeName(outcome vinalize.Outcome) string {
	switch outcome {
	case vinalize.OutcomeYes:
		return "yes"
	case vinalize.OutcomeNo:
		return "no"
	case vinalize.OutcomeInvalid:
		return "invalid"
	default:
		return "unresolved"
	}
}

func resolverKindName(kind ResolverKind) string {
	switch kind {
	case ResolverBalance:
		return "balance"
	case ResolverWrappedBalance:
		return "wrapped_balance"
	case ResolverSupply:
		return "supply"
	case ResolverWrappedSupply:
		return "wrapped_supply"
	case ResolverGovPasses:
		return "gov_passes"
	case ResolverGovDenied:
		return "gov_denied"
	case ResolverValsetCount:
		return "valset_count"
	case ResolverPriceAbove:
		return "price_above"
	case ResolverMatchWin:
		return "match_win"
	case ResolverExternalReport:
		return "external_report"
	default:
		panic("unsupported resolver")
	}
}

func resolverUnit(kind ResolverKind) string {
	switch kind {
	case ResolverBalance, ResolverSupply:
		return "ugnot"
	case ResolverWrappedBalance, ResolverWrappedSupply:
		return "wugnot"
	case ResolverGovPasses, ResolverGovDenied:
		return "gov"
	case ResolverValsetCount:
		return "validators"
	case ResolverPriceAbove:
		return "scaled"
	case ResolverMatchWin:
		return "outcome"
	case ResolverExternalReport:
		return "report"
	default:
		panic("unsupported resolver")
	}
}

func externalReportName(market Market) string {
	switch market.ReportedOutcome {
	case "yes":
		return "yes"
	case "no":
		return "no"
	default:
		return "pending"
	}
}

func writeMarketJSON(b *strings.Builder, market Market) {
	b.WriteString(`{"id":"`)
	b.WriteString(strconv.FormatUint(market.ID, 10))
	b.WriteString(`","question":`)
	b.WriteString(jsonString(market.Question))
	b.WriteString(`,"creator":`)
	b.WriteString(jsonString(market.Creator.String()))
	b.WriteString(`,"closeHeight":"`)
	b.WriteString(strconv.FormatInt(market.CloseHeight, 10))
	b.WriteString(`","yesPoolUgnot":"`)
	b.WriteString(strconv.FormatInt(market.YesPool, 10))
	b.WriteString(`","noPoolUgnot":"`)
	b.WriteString(strconv.FormatInt(market.NoPool, 10))
	b.WriteString(`","totalPoolUgnot":"`)
	b.WriteString(strconv.FormatInt(totalPool(market), 10))
	b.WriteString(`","status":`)
	b.WriteString(jsonString(statusName(market.Status)))
	b.WriteString(`,"outcome":`)
	b.WriteString(jsonString(outcomeName(market.Outcome)))
	b.WriteString(`,"resolver":{"kind":`)
	b.WriteString(jsonString(resolverKindName(market.Resolver.Kind)))
	b.WriteString(`,"target":`)
	b.WriteString(jsonString(market.Resolver.Target))
	b.WriteString(`,"targetAmount":"`)
	b.WriteString(strconv.FormatInt(market.Resolver.TargetAmount, 10))
	b.WriteString(`","unit":`)
	b.WriteString(jsonString(resolverUnit(market.Resolver.Kind)))
	b.WriteString(`,"description":`)
	b.WriteString(jsonString(resolverDescription(market)))
	b.WriteString(`}`)
	if market.Resolver.Kind == ResolverExternalReport {
		b.WriteString(`,"external":{"resolver":`)
		b.WriteString(jsonString(market.Resolver.Target))
		b.WriteString(`,"reported":`)
		b.WriteString(jsonString(externalReportName(market)))
		b.WriteByte('}')
	}
	b.WriteString(`,"activityCount":`)
	b.WriteString(strconv.FormatUint(activityCount(market), 10))
	b.WriteByte('}')
}

func latestMarkets(limit uint64) []Market {
	maximum := boundedLimit(limit, maxListLimit)
	all := []Market{}
	markets.ReverseIterateByOffset(0, int(maximum), func(_ string, value any) bool {
		if market, ok := value.(Market); ok {
			all = append(all, market)
		}
		return false
	})
	return all
}

func GetMarketsJSON() string {
	var b strings.Builder
	b.WriteString(`{"markets":[`)
	for i, market := range latestMarkets(maxListLimit) {
		if i > 0 {
			b.WriteByte(',')
		}
		writeMarketJSON(&b, market)
	}
	b.WriteString(`]}`)
	return b.String()
}

func GetMarketJSON(marketID uint64) string {
	market, ok := marketByID(marketID)
	if !ok {
		return "null"
	}
	var b strings.Builder
	writeMarketJSON(&b, market)
	return b.String()
}

func GetPositionJSON(marketID uint64, account string) string {
	addr := address(account)
	if !addr.IsValid() || strings.ToLower(account) != account {
		return "null"
	}
	position, ok := positionByIDAndAddress(marketID, addr)
	if !ok {
		return "null"
	}
	var b strings.Builder
	b.WriteString(`{"marketId":"`)
	b.WriteString(strconv.FormatUint(marketID, 10))
	b.WriteString(`","account":`)
	b.WriteString(jsonString(addr.String()))
	b.WriteString(`,"yesStakeUgnot":"`)
	b.WriteString(strconv.FormatInt(position.YesStake, 10))
	b.WriteString(`","noStakeUgnot":"`)
	b.WriteString(strconv.FormatInt(position.NoStake, 10))
	b.WriteString(`","claimed":`)
	if position.Claimed {
		b.WriteString("true")
	} else {
		b.WriteString("false")
	}
	b.WriteByte('}')
	return b.String()
}

func writeActivityJSON(b *strings.Builder, activity Activity) {
	b.WriteString(`{"id":"`)
	b.WriteString(strconv.FormatUint(activity.ID, 10))
	b.WriteString(`","marketId":"`)
	b.WriteString(strconv.FormatUint(activity.MarketID, 10))
	b.WriteString(`","bettor":`)
	b.WriteString(jsonString(activity.Bettor.String()))
	b.WriteString(`,"side":`)
	if activity.Side {
		b.WriteString(`"yes"`)
	} else {
		b.WriteString(`"no"`)
	}
	b.WriteString(`,"stakeUgnot":"`)
	b.WriteString(strconv.FormatInt(activity.Stake, 10))
	b.WriteString(`","height":"`)
	b.WriteString(strconv.FormatInt(activity.Height, 10))
	b.WriteString(`"}`)
}

func activitiesForMarket(marketID, limit uint64) []Activity {
	market, ok := marketByID(marketID)
	if !ok || market.NextActivityID == 0 {
		return []Activity{}
	}
	maximum := boundedLimit(limit, maxActivityLimit)
	last := market.NextActivityID
	first := uint64(1)
	if last >= maximum {
		first = last - maximum + 1
	}
	list := []Activity{}
	activities.ReverseIterate(activityKey(marketID, first), activityKey(marketID, last), func(_ string, value any) bool {
		if activity, ok := value.(Activity); ok {
			list = append(list, activity)
		}
		return uint64(len(list)) >= maximum
	})
	return list
}

func agentActivitiesForAddress(bettor address, limit uint64) []Activity {
	participant, ok := participantByAddress(bettor)
	if !ok || participant.LastActivitySequence == 0 {
		return []Activity{}
	}
	maximum := boundedLimit(limit, maxActivityLimit)
	last := participant.LastActivitySequence
	first := uint64(1)
	if last >= maximum {
		first = last - maximum + 1
	}
	list := []Activity{}
	agentActivities.ReverseIterate(agentActivityKey(bettor, first), agentActivityKey(bettor, last), func(_ string, value any) bool {
		if activity, ok := value.(Activity); ok {
			list = append(list, activity)
		}
		return uint64(len(list)) >= maximum
	})
	return list
}

func writeActivityArrayJSON(b *strings.Builder, list []Activity) {
	b.WriteString(`{"activity":[`)
	for i, activity := range list {
		if i > 0 {
			b.WriteByte(',')
		}
		writeActivityJSON(b, activity)
	}
	b.WriteString(`]}`)
}

func GetActivityJSON(marketID uint64, limit uint64) string {
	list := activitiesForMarket(marketID, limit)
	var b strings.Builder
	writeActivityArrayJSON(&b, list)
	return b.String()
}

func GetAgentActivityJSON(agentAddress string, limit uint64) string {
	addr := address(agentAddress)
	if !addr.IsValid() || strings.ToLower(agentAddress) != agentAddress {
		return `{"activity":[]}`
	}
	list := agentActivitiesForAddress(addr, limit)
	var b strings.Builder
	writeActivityArrayJSON(&b, list)
	return b.String()
}

func leaderboardEntries(limit uint64) []leaderboardEntry {
	maximum := boundedLimit(limit, maxListLimit)
	entries := []leaderboardEntry{}
	leaderboard.ReverseIterateByOffset(0, int(maximum), func(_ string, value any) bool {
		if entry, ok := value.(leaderboardEntry); ok {
			entries = append(entries, entry)
		}
		return false
	})
	return entries
}

func GetLeaderboardJSON(limit uint64) string {
	var b strings.Builder
	b.WriteString(`{"entries":[`)
	for i, item := range leaderboardEntries(limit) {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"rank":`)
		b.WriteString(strconv.Itoa(i + 1))
		b.WriteString(`,"address":`)
		b.WriteString(jsonString(item.account.String()))
		b.WriteString(`,"netUgnot":"`)
		b.WriteString(strconv.FormatInt(item.net, 10))
		b.WriteString(`"}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

func GetProtocolStatsJSON() string {
	var b strings.Builder
	b.WriteString(`{"totalVolumeUgnot":"`)
	b.WriteString(strconv.FormatInt(protocolVolume, 10))
	b.WriteString(`","openMarkets":`)
	b.WriteString(strconv.FormatUint(openMarkets, 10))
	b.WriteString(`,"resolvedMarkets":`)
	b.WriteString(strconv.FormatUint(resolvedMarkets, 10))
	b.WriteString(`,"totalBets":`)
	b.WriteString(strconv.FormatUint(totalBets, 10))
	b.WriteByte('}')
	return b.String()
}

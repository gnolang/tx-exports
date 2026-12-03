package vinalize

import (
	"chain/runtime"
	"crypto/bech32"
	"strings"
	"unicode/utf8"

	vinalize "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize"
)

// The leading sentinel keeps this a non-crossing helper, allowing the live
// realm guard to be exercised with a synthetic realm in same-package tests.
func requireDirectUserCall(_ int, rlm realm) {
	if !rlm.IsCurrent() || !rlm.Previous().IsUserCall() {
		panic("direct user call required")
	}
}

func CreateMarket(cur realm, question string, closeHeight int64, resolverKind string, target string, targetAmount int64) uint64 {
	question = strings.TrimSpace(question)
	questionLength := utf8.RuneCountInString(question)
	if questionLength < 8 || questionLength > 160 {
		panic("invalid question")
	}
	if closeHeight <= runtime.ChainHeight() {
		panic("close height must be in the future")
	}

	var resolver ResolverConfig
	switch resolverKind {
	case "balance":
		resolver = ResolverConfig{Kind: ResolverBalance, Target: validatedResolverTarget(target), TargetAmount: targetAmount}
	case "wrapped_balance":
		resolver = ResolverConfig{Kind: ResolverWrappedBalance, Target: validatedResolverTarget(target), TargetAmount: targetAmount}
	case "supply":
		if target != "" {
			panic("invalid resolver target")
		}
		resolver = ResolverConfig{Kind: ResolverSupply, Target: "", TargetAmount: targetAmount}
	case "wrapped_supply":
		if target != "" {
			panic("invalid resolver target")
		}
		resolver = ResolverConfig{Kind: ResolverWrappedSupply, Target: "", TargetAmount: targetAmount}
	case "gov_passes", "gov_denied":
		if targetAmount != 0 {
			panic("invalid resolver threshold")
		}
		kind := ResolverGovPasses
		if resolverKind == "gov_denied" {
			kind = ResolverGovDenied
		}
		resolver = ResolverConfig{Kind: kind, Target: validatedGovProposalID(target), TargetAmount: 0}
	case "valset_count":
		if target != "" {
			panic("invalid resolver target")
		}
		if targetAmount < 1 || targetAmount > 1000 {
			panic("invalid resolver threshold")
		}
		resolver = ResolverConfig{Kind: ResolverValsetCount, Target: "", TargetAmount: targetAmount}
	case "price_above":
		if targetAmount <= 0 {
			panic("invalid resolver threshold")
		}
		resolver = ResolverConfig{Kind: ResolverPriceAbove, Target: validatedPriceSymbol(target), TargetAmount: targetAmount}
	case "match_win":
		if targetAmount != 0 {
			panic("invalid resolver threshold")
		}
		resolver = ResolverConfig{Kind: ResolverMatchWin, Target: validatedMatchTarget(target), TargetAmount: 0}
	case "external_report":
		if targetAmount != 0 {
			panic("invalid resolver threshold")
		}
		resolver = ResolverConfig{Kind: ResolverExternalReport, Target: validatedExternalResolverTarget(target), TargetAmount: 0}
	default:
		panic("invalid resolver")
	}
	if resolver.Kind != ResolverGovPasses && resolver.Kind != ResolverGovDenied && resolver.Kind != ResolverMatchWin && resolver.Kind != ResolverExternalReport && targetAmount <= 0 {
		panic("invalid resolver threshold")
	}

	if nextMarketID == ^uint64(0) {
		panic("market ID overflow")
	}
	if openMarkets == ^uint64(0) {
		panic("market count overflow")
	}
	nextMarketID++
	openMarkets++
	id := nextMarketID
	market := Market{
		ID:          id,
		Question:    question,
		Creator:     cur.Previous().Address(),
		CloseHeight: closeHeight,
		Status:      MarketOpen,
		Outcome:     vinalize.OutcomeUnresolved,
		Resolver:    resolver,
	}
	markets.Set(marketKey(id), market)
	return id
}

// Proposal IDs are plain decimals without leading zeros inside the range the
// GovDAO renderer accepts, so a settled read can never hit a parse error.
// The bare "0" is a legal first proposal ID in GovDAO stores.
func validatedGovProposalID(target string) string {
	if len(target) == 0 || len(target) > 6 || (len(target) > 1 && target[0] == '0') {
		panic("invalid resolver target")
	}
	for index := 0; index < len(target); index++ {
		if target[index] < '0' || target[index] > '9' {
			panic("invalid resolver target")
		}
	}
	return target
}

func validatedResolverTarget(target string) string {
	if len(target) != 40 {
		panic("invalid resolver target")
	}
	targetAddress := address(target)
	if !targetAddress.IsValid() || strings.ToLower(target) != target {
		panic("invalid resolver target")
	}
	hrp, data, version, err := bech32.DecodeGeneric(target)
	if err != nil || hrp != "g" || version != bech32.Version0 {
		panic("invalid resolver target")
	}
	canonical, err := bech32.Encode(hrp, data)
	if err != nil || canonical != target {
		panic("invalid resolver target")
	}
	return targetAddress.String()
}

// Symbol and match-target validation mirrors the feed realm's accepted
// character sets, so a created market can never hold a key the feed would
// never report. Match targets are "matchid:outcome" with both parts in the
// feed's lowercase charset.
func validatedPriceSymbol(target string) string {
	if len(target) < 1 || len(target) > 16 {
		panic("invalid resolver target")
	}
	for index := 0; index < len(target); index++ {
		c := target[index]
		if (c < 'A' || c > 'Z') && (c < '0' || c > '9') {
			panic("invalid resolver target")
		}
	}
	return target
}

func validatedMatchTarget(target string) string {
	separator := strings.Index(target, ":")
	if separator < 0 || !validFeedPart(target[:separator], 4, 64, true) || !validFeedPart(target[separator+1:], 1, 32, false) {
		panic("invalid resolver target")
	}
	return target
}

func validFeedPart(part string, minLength, maxLength int, digitsAllowed bool) bool {
	if len(part) < minLength || len(part) > maxLength {
		return false
	}
	for index := 0; index < len(part); index++ {
		c := part[index]
		if (c >= 'a' && c <= 'z') || c == '-' {
			continue
		}
		if digitsAllowed && c >= '0' && c <= '9' {
			continue
		}
		return false
	}
	return true
}

// splitMatchTarget divides a validated match resolver target into the feed
// match id and the expected outcome. Creation guarantees the separator.
func splitMatchTarget(target string) (string, string) {
	separator := strings.Index(target, ":")
	return target[:separator], target[separator+1:]
}

// An external resolver target names a realm package that any account can
// publish: gno.land/r/<account>[/<package>...]. Only shape is checked here;
// the chain rejects unknown paths when the resolver actually calls Report,
// and a silent resolver refunds the market as invalid at settlement.
func validatedExternalResolverTarget(target string) string {
	if !strings.HasPrefix(target, "gno.land/r/") || len(target) > 100 {
		panic("invalid resolver target")
	}
	segments := strings.Split(target[len("gno.land/r/"):], "/")
	if len(segments) < 2 {
		panic("invalid resolver target")
	}
	for index, segment := range segments {
		if len(segment) == 0 {
			panic("invalid resolver target")
		}
		for position := 0; position < len(segment); position++ {
			c := segment[position]
			if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || (index > 0 && c == '.') {
				continue
			}
			panic("invalid resolver target")
		}
	}
	return target
}

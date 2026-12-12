package seedbadge

import (
	"strconv"
	"strings"

	"gno.land/r/g1gpcv8awnkmwgfgkaf25tswxwwvd75tkmyasfeh/seedsquare"
)

// ClaimContributorBadge mints an on-chain badge after verifying the caller's
// round contribution cross-realm on seedsquare.
func ClaimContributorBadge(cur realm, roundID uint64) uint64 {
	caller := cur.Previous().Address()
	contrib := seedsquare.GetUserContribution(roundID, caller)
	if contrib < MinEarlySeedUgnot {
		panic("minimum 1 GNOT contribution required for badge")
	}

	dupKey := "contrib:" + strconv.FormatUint(roundID, 10) + ":" + caller.String()
	if claimedKeys.Has(dupKey) {
		panic("contributor badge already claimed for round")
	}

	tier := TierEarlySeed
	if contrib >= MinTavernPatronUgnot {
		tier = TierTavernPatron
	}

	rTitle := seedsquare.GetRoundTitle(roundID)
	if rTitle == "" {
		rTitle = "Round #" + strconv.FormatUint(roundID, 10)
	}

	badge := &Badge{
		RoundID:       roundID,
		Owner:         caller,
		Tier:          tier,
		RoundTitle:    rTitle,
		AmountDisplay: formatUgnot(contrib),
	}
	return storeBadge(dupKey, badge)
}

// ClaimBuilderBadge mints a Funded Builder badge after verifying cross-realm
// that the project received positive matching funds in roundID.
func ClaimBuilderBadge(cur realm, roundID, projectID uint64) uint64 {
	if !seedsquare.IsProjectFunded(roundID, projectID) {
		panic("project did not receive matching funds")
	}

	owner, payout, ok := seedsquare.GetProjectAddresses(roundID, projectID)
	if !ok {
		panic("project not found")
	}

	caller := cur.Previous().Address()
	if caller != owner && caller != payout {
		panic("caller is not project owner or payout address")
	}

	dupKey := "builder:" + strconv.FormatUint(roundID, 10) + ":" + strconv.FormatUint(projectID, 10)
	if claimedKeys.Has(dupKey) {
		panic("builder badge already claimed for project")
	}

	rTitle := seedsquare.GetRoundTitle(roundID)
	if rTitle == "" {
		rTitle = "Round #" + strconv.FormatUint(roundID, 10)
	}

	badge := &Badge{
		RoundID:       roundID,
		ProjectID:     projectID,
		Owner:         caller,
		Tier:          TierFundedBuilder,
		RoundTitle:    rTitle,
		AmountDisplay: "Project #" + strconv.FormatUint(projectID, 10),
	}
	return storeBadge(dupKey, badge)
}

// GetBadgesByOwnerJSON returns all badges owned by addr as JSON for ABCI qeval.
func GetBadgesByOwnerJSON(owner address) string {
	ids, ok := ownerBadges.Get(owner.String()).([]uint64)
	if !ok || len(ids) == 0 {
		return "[]"
	}

	var b strings.Builder
	b.WriteByte('[')
	for i, id := range ids {
		if i > 0 {
			b.WriteByte(',')
		}
		badge, exists := badgesByID.Get(badgeKey(id)).(*Badge)
		if !exists {
			continue
		}
		b.WriteString(`{"id":` + strconv.FormatUint(badge.ID, 10))
		b.WriteString(`,"roundId":` + strconv.FormatUint(badge.RoundID, 10))
		b.WriteString(`,"projectId":` + strconv.FormatUint(badge.ProjectID, 10))
		b.WriteString(`,"owner":"` + badge.Owner.String() + `"`)
		b.WriteString(`,"tier":"` + escapeJSON(badge.Tier) + `"`)
		b.WriteString(`,"roundTitle":"` + escapeJSON(badge.RoundTitle) + `"`)
		b.WriteString(`,"amountDisplay":"` + escapeJSON(badge.AmountDisplay) + `"}`)
	}
	b.WriteByte(']')
	return b.String()
}

func storeBadge(dupKey string, badge *Badge) uint64 {
	nextBadgeID++
	badge.ID = nextBadgeID
	claimedKeys.Set(dupKey, true)
	badgesByID.Set(badgeKey(badge.ID), badge)

	existing, _ := ownerBadges.Get(badge.Owner.String()).([]uint64)
	existing = append(existing, badge.ID)
	ownerBadges.Set(badge.Owner.String(), existing)
	return badge.ID
}

func formatUgnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	tenths := (ugnot % 1_000_000) / 100_000
	return strconv.FormatInt(whole, 10) + "." + strconv.FormatInt(tenths, 10) + " GNOT"
}

func escapeJSON(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	return s
}

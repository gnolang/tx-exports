package seedbadge

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/g1gpcv8awnkmwgfgkaf25tswxwwvd75tkmyasfeh/svgchart"
)

// Render serves the gnoweb badge gallery for all badges or a specific owner address.
func Render(path string) string {
	if strings.HasPrefix(path, "owner/") {
		owner := address(strings.TrimPrefix(path, "owner/"))
		return renderOwnerGallery(owner)
	}
	return renderAllBadges()
}

func renderAllBadges() string {
	var b strings.Builder
	b.WriteString("# SeedBadge — Cross-Realm Proof Gallery\n\n")
	b.WriteString("On-chain contributor and funded-builder badges verified directly against `seedsquare` state and rendered using `svgchart`.\n\n")
	b.WriteString("- Total Badges Minted: **" + strconv.FormatUint(nextBadgeID, 10) + "**\n")
	b.WriteString("- [Claim Contributor Badge (Round #1)](" + txlink.NewLink("ClaimContributorBadge").AddArgs("roundID", "1").URL() + ")\n\n")

	if nextBadgeID == 0 {
		b.WriteString("_No badges minted yet._\n")
		return b.String()
	}

	start := nextBadgeID
	limit := uint64(1)
	if start > 12 {
		limit = start - 11
	}
	for id := start; id >= limit; id-- {
		badge, ok := badgesByID.Get(badgeKey(id)).(*Badge)
		if !ok {
			continue
		}
		svg := svgchart.ContributorBadge(
			badge.RoundTitle,
			badge.Tier,
			badge.AmountDisplay,
			shortAddress(badge.Owner.String()),
		)
		b.WriteString(svgchart.FormatMarkdownEmbed("Badge #"+strconv.FormatUint(badge.ID, 10), svg) + "\n\n")
	}
	return b.String()
}

func renderOwnerGallery(owner address) string {
	ids, ok := ownerBadges.Get(owner.String()).([]uint64)
	if !ok || len(ids) == 0 {
		return "# SeedBadge Gallery\n\nNo badges found for `" + svgchart.EscapeXML(owner.String()) + "`.\n\n[Back to Gallery](:)"
	}

	var b strings.Builder
	b.WriteString("# Badges for `" + svgchart.EscapeXML(owner.String()) + "`\n\n")
	for _, id := range ids {
		badge, exists := badgesByID.Get(badgeKey(id)).(*Badge)
		if !exists {
			continue
		}
		svg := svgchart.ContributorBadge(
			badge.RoundTitle,
			badge.Tier,
			badge.AmountDisplay,
			shortAddress(badge.Owner.String()),
		)
		b.WriteString(svgchart.FormatMarkdownEmbed("Badge #"+strconv.FormatUint(badge.ID, 10), svg) + "\n\n")
	}
	b.WriteString("[Back to All Badges](:)\n")
	return b.String()
}

func shortAddress(addr string) string {
	if len(addr) <= 14 {
		return addr
	}
	return addr[:8] + "..." + addr[len(addr)-4:]
}

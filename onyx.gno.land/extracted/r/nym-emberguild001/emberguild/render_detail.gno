package emberguild

import (
	"strconv"
	"strings"

	"gno.land/p/nym-emberguild001/guildrules"
)

func renderQuestDetail(id uint64) string {
	var target *Quest
	for _, q := range quests {
		if q.ID == id {
			target = q
			break
		}
	}
	if target == nil {
		return "# 404 Quest Not Found\n\n[[Back to EmberGuild]](" + realmLink + ")"
	}
	idS := strconv.FormatUint(target.ID, 10)
	var b strings.Builder
	b.WriteString("# Quest #" + idS + ": " + guildrules.EscapeMD(target.Title) + "\n\n")
	b.WriteString("- **Status**: `" + target.Status + "` · **Category**: `" + target.Category + "` · **Reward**: **" + guildrules.FormatGnot(target.RewardUgnot) + "**\n")
	b.WriteString("- **Patron**: `" + target.Patron.String() + "` (" + guildrules.EscapeMD(getOrCreateProfile(target.Patron).Handle) + ")\n")
	if target.Hunter != "" {
		b.WriteString("- **Assigned Hunter**: `" + target.Hunter.String() + "` (" + guildrules.EscapeMD(getOrCreateProfile(target.Hunter).Handle) + ")\n")
		b.WriteString("- **Pitch**: " + guildrules.EscapeMD(target.Pitch) + "\n")
	}
	b.WriteString("\n### Summary\n" + guildrules.EscapeMD(target.Summary) + "\n\n")
	b.WriteString("### Acceptance Criteria\n" + guildrules.EscapeMD(target.Criteria) + "\n\n")
	if target.DeliverableURI != "" {
		b.WriteString("### Submitted Delivery\n- **URI**: " + guildrules.EscapeMD(target.DeliverableURI) + "\n- **Notes**: " + guildrules.EscapeMD(target.ProofSummary) + "\n\n")
	}
	if target.Status == StatusPaid {
		b.WriteString("### Settlement Review (" + strconv.Itoa(target.Rating) + "/5)\n> " + guildrules.EscapeMD(target.Review) + "\n\n")
	}
	b.WriteString("### Actions\n")
	b.WriteString("- [[Claim Quest]](" + realmLink + "$help&func=ClaimQuest&questID=" + idS + ") · ")
	b.WriteString("[[Submit Delivery]](" + realmLink + "$help&func=SubmitDelivery&questID=" + idS + ") · ")
	b.WriteString("[[Approve & Release Escrow]](" + realmLink + "$help&func=ApproveDelivery&questID=" + idS + ") · ")
	b.WriteString("[[Back to Board]](" + realmLink + ")\n")
	return b.String()
}

func renderJSONState() string {
	var b strings.Builder
	b.WriteString(`{"metrics":{"activeEscrowUgnot":` + strconv.FormatInt(totalEscrowed, 10) +
		`,"totalSettledUgnot":` + strconv.FormatInt(totalSettled, 10) +
		`,"hearthTreasuryUgnot":` + strconv.FormatInt(hearthTreasury, 10) +
		`,"totalToastTipsUgnot":` + strconv.FormatInt(totalToastTips, 10) +
		`,"questCount":` + strconv.Itoa(len(quests)) + `},"quests":[`)
	for i, q := range quests {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"id":` + strconv.FormatUint(q.ID, 10) +
			`,"patron":"` + q.Patron.String() + `","patronHandle":"` + guildrules.EscapeJSON(getOrCreateProfile(q.Patron).Handle) +
			`","hunter":"` + q.Hunter.String() + `","title":"` + guildrules.EscapeJSON(q.Title) +
			`","category":"` + guildrules.EscapeJSON(q.Category) + `","summary":"` + guildrules.EscapeJSON(q.Summary) +
			`","criteria":"` + guildrules.EscapeJSON(q.Criteria) + `","rewardUgnot":` + strconv.FormatInt(q.RewardUgnot, 10) +
			`,"status":"` + q.Status + `","pitch":"` + guildrules.EscapeJSON(q.Pitch) +
			`","deliverableUri":"` + guildrules.EscapeJSON(q.DeliverableURI) +
			`","proofSummary":"` + guildrules.EscapeJSON(q.ProofSummary) +
			`","review":"` + guildrules.EscapeJSON(q.Review) + `","rating":` + strconv.Itoa(q.Rating) +
			`,"createdHeight":` + strconv.FormatInt(q.CreatedHeight, 10) + `}`)
	}
	b.WriteString(`],"profiles":[`)
	for i, p := range profiles {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"address":"` + p.Addr.String() + `","handle":"` + guildrules.EscapeJSON(p.Handle) +
			`","specialty":"` + guildrules.EscapeJSON(p.Specialty) + `","bio":"` + guildrules.EscapeJSON(p.Bio) +
			`","tier":"` + profileTier(p) + `","questsPosted":` + strconv.Itoa(p.QuestsPosted) +
			`,"questsCompleted":` + strconv.Itoa(p.QuestsCompleted) + `,"earnedUgnot":` + strconv.FormatInt(p.EarnedUgnot, 10) +
			`,"sponsoredUgnot":` + strconv.FormatInt(p.SponsoredUgnot, 10) + `,"tipsReceived":` + strconv.FormatInt(p.TipsReceived, 10) +
			`,"avgRatingX10":` + strconv.Itoa(avgRatingX10(p)) + `}`)
	}
	b.WriteString(`],"toasts":[`)
	for i, t := range toasts {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"id":` + strconv.FormatUint(t.ID, 10) + `,"sender":"` + t.Sender.String() +
			`","senderHandle":"` + guildrules.EscapeJSON(getOrCreateProfile(t.Sender).Handle) +
			`","recipient":"` + t.Recipient.String() +
			`","recipientHandle":"` + guildrules.EscapeJSON(getOrCreateProfile(t.Recipient).Handle) +
			`","amountUgnot":` + strconv.FormatInt(t.Amount, 10) + `,"message":"` + guildrules.EscapeJSON(t.Message) +
			`","height":` + strconv.FormatInt(t.Height, 10) + `}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

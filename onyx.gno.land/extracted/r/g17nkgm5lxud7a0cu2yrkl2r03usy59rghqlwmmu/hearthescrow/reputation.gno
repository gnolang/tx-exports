package hearthescrow

import (
	"sort"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// GuildRank maps verified builder XP into soulbound guild tiers.
func GuildRank(xp int64) string {
	switch {
	case xp >= 2000:
		return "Tavern Legend"
	case xp >= 900:
		return "Grandmaster"
	case xp >= 400:
		return "Master"
	case xp >= 150:
		return "Journeyman"
	default:
		return "Apprentice"
	}
}

func ensureBuilderProfile(addr address) *BuilderProfile {
	key := addr.String()
	if bp, ok := builders.Get(key).(*BuilderProfile); ok && bp != nil {
		return bp
	}
	bp := &BuilderProfile{
		Address:      addr,
		RecentProofs: make([]MilestoneReceipt, 0),
	}
	builders.Set(key, bp)
	return bp
}

func ensureArbiterProfile(addr address) *ArbiterProfile {
	key := addr.String()
	if ap, ok := arbiters.Get(key).(*ArbiterProfile); ok && ap != nil {
		return ap
	}
	ap := &ArbiterProfile{Address: addr}
	arbiters.Set(key, ap)
	return ap
}

func recordMilestoneDelivery(q *Quest, m *Milestone, paidUgnot int64, questCompleted bool, xpDelta int64) {
	bp := ensureBuilderProfile(q.Builder)
	bp.XP += xpDelta
	bp.MilestonesShipped++
	bp.TotalEarnedUgnot += paidUgnot
	if questCompleted {
		bp.QuestsCompleted++
		bp.XP += 150
	}

	rec := MilestoneReceipt{
		QuestID:        q.ID,
		QuestTitle:     q.Title,
		MilestoneIndex: m.Index,
		MilestoneTitle: m.Title,
		Builder:        q.Builder,
		ProofURL:       m.ProofURL,
		CommitHash:     m.CommitHash,
		PaidUgnot:      paidUgnot,
		SettledHeight:  m.SettledHeight,
	}

	if len(bp.RecentProofs) >= MaxRecentProofs {
		bp.RecentProofs = append(bp.RecentProofs[1:], rec)
	} else {
		bp.RecentProofs = append(bp.RecentProofs, rec)
	}

	proofKey := ufmt.Sprintf("%d:%d", q.ID, m.Index)
	proofIndex.Set(proofKey, rec)
}

// ---------- Cross-Realm Read & Indexer API ----------

// QuestCount returns the total number of quests ever created on HearthEscrow.
func QuestCount() int {
	return quests.Size()
}

// GetBuilderStats exposes a builder's verified on-chain track record for other
// Gno realms (DAOs, grant committees, reputation gates).
func GetBuilderStats(addr address) (xp int64, rank string, milestones int, questsDone int, earnedUgnot int64) {
	bp, ok := builders.Get(addr.String()).(*BuilderProfile)
	if !ok || bp == nil {
		return 0, GuildRank(0), 0, 0, 0
	}
	return bp.XP, GuildRank(bp.XP), bp.MilestonesShipped, bp.QuestsCompleted, bp.TotalEarnedUgnot
}

// VerifyMilestoneProof allows any external Gno realm to verify on-chain whether
// a specific milestone delivery was settled and inspect its proof URL & commit hash.
func VerifyMilestoneProof(questID uint64, milestoneIdx int) (verified bool, builder address, proofURL string, commitHash string, paidUgnot int64) {
	proofKey := ufmt.Sprintf("%d:%d", questID, milestoneIdx)
	rec, ok := proofIndex.Get(proofKey).(MilestoneReceipt)
	if !ok {
		return false, "", "", "", 0
	}
	return true, rec.Builder, rec.ProofURL, rec.CommitHash, rec.PaidUgnot
}

type builderByRank []*BuilderProfile

func (b builderByRank) Len() int { return len(b) }
func (b builderByRank) Swap(i, j int) {
	b[i], b[j] = b[j], b[i]
}
func (b builderByRank) Less(i, j int) bool {
	if b[i].XP != b[j].XP {
		return b[i].XP > b[j].XP
	}
	if b[i].TotalEarnedUgnot != b[j].TotalEarnedUgnot {
		return b[i].TotalEarnedUgnot > b[j].TotalEarnedUgnot
	}
	return b[i].Address.String() < b[j].Address.String()
}

func sortedBuilders() []*BuilderProfile {
	list := make(builderByRank, 0, builders.Size())
	builders.Iterate("", "", func(_ string, v any) bool {
		list = append(list, v.(*BuilderProfile))
		return false
	})
	sort.Sort(list)
	return list
}

func jsonEscape(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return s
}

// GetProtocolSummaryJSON returns live protocol metrics & solvency status as JSON
// for direct vm/qeval consumption by frontends and monitoring tools.
func GetProtocolSummaryJSON() string {
	vaultBal, accounted, solvent := VerifySolvency()
	return ufmt.Sprintf(
		`{"vault":"%s","vault_ugnot":%d,"escrowed_ugnot":%d,"released_ugnot":%d,"refunded_ugnot":%d,"arbiter_fees_ugnot":%d,"solvent":%t,"quests_total":%d,"quests_open":%d,"quests_active":%d,"quests_completed":%d,"quests_cancelled":%d,"quests_expired":%d,"builders_total":%d}`,
		VaultAddress().String(),
		vaultBal,
		accounted,
		totalReleasedUgnot,
		totalRefundedUgnot,
		totalArbiterFeesUgnot,
		solvent,
		quests.Size(),
		openQuestCount,
		activeQuestCount,
		completedQuestCount,
		cancelledQuestCount,
		expiredQuestCount,
		builders.Size(),
	)
}

// GetQuestsJSON returns a reverse-chronological paginated JSON array of quests.
func GetQuestsJSON(offset int, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > MaxQuestsPerPage {
		limit = MaxQuestsPerPage
	}
	var b strings.Builder
	b.WriteByte('[')
	idx := 0
	emitted := 0
	quests.ReverseIterate("", "", func(_ string, v any) bool {
		if idx < offset {
			idx++
			return false
		}
		if emitted >= limit {
			return true
		}
		q := v.(*Quest)
		if emitted > 0 {
			b.WriteByte(',')
		}
		b.WriteString(questToJSON(q))
		idx++
		emitted++
		return false
	})
	b.WriteByte(']')
	return b.String()
}

// GetQuestJSON returns a single quest with milestones and applicants as JSON.
func GetQuestJSON(questID uint64) string {
	q := getQuestOrPanic(questID)
	return questToJSON(q)
}

func questToJSON(q *Quest) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf(
		`{"id":%d,"title":"%s","summary":"%s","category":"%s","status":"%s","patron":"%s","builder":"%s","arbiter":"%s","arbiter_fee_bps":%d,"review_window":%d,"deadline_height":%d,"created_height":%d,"total_funded_ugnot":%d,"remaining_escrow_ugnot":%d,"milestones":[`,
		q.ID,
		jsonEscape(q.Title),
		jsonEscape(q.Summary),
		jsonEscape(q.Category),
		q.Status.String(),
		q.Patron.String(),
		q.Builder.String(),
		q.Arbiter.String(),
		q.ArbiterFeeBps,
		q.ReviewWindowBlocks,
		q.DeadlineHeight,
		q.CreatedHeight,
		q.TotalFundedUgnot,
		q.RemainingEscrowUgnot,
	))
	for i, m := range q.Milestones {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(ufmt.Sprintf(
			`{"index":%d,"title":"%s","bps":%d,"escrow_ugnot":%d,"status":"%s","proof_url":"%s","commit_hash":"%s","submitted_height":%d,"settled_height":%d,"builder_paid_ugnot":%d}`,
			m.Index,
			jsonEscape(m.Title),
			m.Bps,
			m.EscrowUgnot,
			m.Status.String(),
			jsonEscape(m.ProofURL),
			jsonEscape(m.CommitHash),
			m.SubmittedHeight,
			m.SettledHeight,
			m.BuilderPaidUgnot,
		))
	}
	b.WriteString(`],"applicants_count":` + strconv.Itoa(len(q.Applications)) + `,"sponsors_count":` + strconv.Itoa(len(q.Contributors)) + `}`)
	return b.String()
}

// GetLeaderboardJSON returns top builders ordered by XP and verified ugnot earned.
func GetLeaderboardJSON(limit int) string {
	if limit <= 0 || limit > 50 {
		limit = 20
	}
	sorted := sortedBuilders()
	if len(sorted) > limit {
		sorted = sorted[:limit]
	}
	var b strings.Builder
	b.WriteByte('[')
	for i, bp := range sorted {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(ufmt.Sprintf(
			`{"address":"%s","rank":"%s","xp":%d,"milestones_shipped":%d,"quests_completed":%d,"earned_ugnot":%d,"disputes_won":%d,"disputes_lost":%d}`,
			bp.Address.String(),
			GuildRank(bp.XP),
			bp.XP,
			bp.MilestonesShipped,
			bp.QuestsCompleted,
			bp.TotalEarnedUgnot,
			bp.DisputesWon,
			bp.DisputesLost,
		))
	}
	b.WriteByte(']')
	return b.String()
}

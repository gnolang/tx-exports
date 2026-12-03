package sightline_v3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	minBountyUgnot          int64 = 100000 // 0.1 GNOT
	maxPromptChars                = 240
	maxEvidenceChars              = 240
	maxSubmissionsPerBounty       = 25
	defaultBountyDurationBlocks int64 = 100000
	maxBountyDurationBlocks     int64 = 5000000
)

var (
	// bounties maps zero-padded bounty ID -> *Bounty.
	bounties = avl.NewTree()

	nextBountyID         int64 = 1
	openBountyCount      int64
	totalBountyPoolUgnot int64
	totalBountyPaidUgnot int64
)

// PostBounty locks sent ugnot as an on-chain reward for investigating target.
// Callers must attach at least 100,000 ugnot (0.1 GNOT) via -send.
func PostBounty(cur realm, target address, prompt string, durationBlocks int64) int64 {
	caller := unsafe.OriginCaller()
	if !caller.IsValid() {
		panic("invalid caller address")
	}
	if !target.IsValid() {
		panic("invalid target address")
	}

	cleanPrompt := strings.TrimSpace(prompt)
	pLen := countRunes(cleanPrompt)
	if pLen < 1 || pLen > maxPromptChars {
		panic("bounty prompt must be between 1 and 240 characters")
	}

	sent := unsafe.OriginSend()
	amt := sent.AmountOf("ugnot")
	if amt < minBountyUgnot {
		panic("minimum bounty is 100000 ugnot (0.1 GNOT)")
	}

	if durationBlocks < 0 || durationBlocks > maxBountyDurationBlocks {
		panic("durationBlocks must be between 0 and 5000000")
	}
	if durationBlocks == 0 {
		durationBlocks = defaultBountyDurationBlocks
	}

	id := nextBountyID
	nextBountyID++
	height := runtime.ChainHeight()

	bty := &Bounty{
		ID:           id,
		Target:       target,
		Creator:      caller,
		Amount:       amt,
		Prompt:       cleanPrompt,
		Status:       "Open",
		CreatedBlock: height,
		DeadlineBlock: height + durationBlocks,
	}
	bounties.Set(bountyKey(id), bty)
	openBountyCount++
	totalBountyPoolUgnot += amt

	recordActivity("BOUNTY", target, caller, "Bounty #"+strconv.FormatInt(id, 10)+" ("+formatGnot(amt)+")", height)
	return id
}

// SubmitBountyIntel allows an analyst to submit an identification and evidence for an open bounty.
func SubmitBountyIntel(cur realm, bountyID int64, proposedName, category, evidence string) {
	caller := unsafe.OriginCaller()
	if !caller.IsValid() {
		panic("invalid caller address")
	}

	bty := mustGetBounty(bountyID)
	if bty.Status != "Open" {
		panic("bounty is not open")
	}
	if caller == bty.Creator {
		panic("bounty creator cannot submit against own bounty")
	}
	if bty.DeadlineBlock > 0 && runtime.ChainHeight() > bty.DeadlineBlock {
		panic("bounty deadline has passed")
	}
	if len(bty.Submissions) >= maxSubmissionsPerBounty {
		panic("maximum submissions reached for this bounty")
	}

	cleanName := strings.TrimSpace(proposedName)
	nLen := countRunes(cleanName)
	if nLen < 1 || nLen > maxNameChars {
		panic("proposed name must be between 1 and 40 characters")
	}
	if !IsValidCategory(category) {
		panic("invalid category")
	}

	cleanEvidence := strings.TrimSpace(evidence)
	eLen := countRunes(cleanEvidence)
	if eLen < 1 || eLen > maxEvidenceChars {
		panic("evidence must be between 1 and 240 characters")
	}

	height := runtime.ChainHeight()
	subID := int64(len(bty.Submissions) + 1)
	bty.Submissions = append(bty.Submissions, &BountySubmission{
		ID:           subID,
		Hunter:       caller,
		ProposedName: cleanName,
		Category:     category,
		Evidence:     cleanEvidence,
		BlockHeight:  height,
	})

	recordActivity("SUBMIT", bty.Target, caller, "Bounty #"+strconv.FormatInt(bountyID, 10)+" -> "+cleanName, height)
}

// ApproveBounty lets the bounty creator select a winning submission, automatically paying out
// the escrowed ugnot to the hunter and publishing the label to the Sightline registry.
func ApproveBounty(cur realm, bountyID int64, submissionID int64) {
	caller := unsafe.OriginCaller()
	if !caller.IsValid() {
		panic("invalid caller address")
	}

	bty := mustGetBounty(bountyID)
	if bty.Status != "Open" {
		panic("bounty is not open")
	}
	if caller != bty.Creator {
		panic("only the bounty creator can approve a submission")
	}

	var winnerSub *BountySubmission
	for i := 0; i < len(bty.Submissions); i++ {
		if bty.Submissions[i].ID == submissionID {
			winnerSub = bty.Submissions[i]
			break
		}
	}
	if winnerSub == nil {
		panic("submission not found")
	}

	height := runtime.ChainHeight()
	bty.Status = "Resolved"
	bty.Winner = winnerSub.Hunter
	bty.ResolvedBlock = height

	openBountyCount--
	totalBountyPoolUgnot -= bty.Amount
	totalBountyPaidUgnot += bty.Amount

	// Transfer escrowed ugnot from realm balance to the winning analyst.
	realmAddr := unsafe.CurrentRealm().Address()
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(realmAddr, winnerSub.Hunter, chain.NewCoins(chain.NewCoin("ugnot", bty.Amount)))

	// Publish or enrich the target address in the Sightline registry.
	targetKey := bty.Target.String()
	noteText := winnerSub.Evidence
	if countRunes(noteText) > maxNoteChars {
		noteText = string([]rune(noteText)[:maxNoteChars])
	}

	if raw := entities.Get(targetKey); raw == nil {
		ent := &Entity{
			Address:      bty.Target,
			Name:         winnerSub.ProposedName,
			Category:     winnerSub.Category,
			Note:         noteText,
			Author:       winnerSub.Hunter,
			Endorsements: 1,
			Flags:        0,
			BlockHeight:  height,
			TrustHistory: []int64{0, 1},
		}
		entities.Set(targetKey, ent)
		totalEndorsements++
		recordAnalystLabel(winnerSub.Hunter)
		recordAnalystEndorsement(winnerSub.Hunter)
		appendEntityNote(ent, winnerSub.Hunter, "Resolved Bounty #"+strconv.FormatInt(bountyID, 10)+": "+noteText, height)
	} else {
		ent := raw.(*Entity)
		appendEntityNote(ent, winnerSub.Hunter, "Resolved Bounty #"+strconv.FormatInt(bountyID, 10)+": "+noteText, height)
	}

	recordAnalystBountyWin(winnerSub.Hunter, bty.Amount)
	recordActivity("RESOLVED", bty.Target, winnerSub.Hunter, "Bounty #"+strconv.FormatInt(bountyID, 10)+" paid "+formatGnot(bty.Amount), height)
}

// CancelBounty refunds an open bounty to its creator if no submissions have been posted yet.
func CancelBounty(cur realm, bountyID int64) {
	caller := unsafe.OriginCaller()
	if !caller.IsValid() {
		panic("invalid caller address")
	}

	bty := mustGetBounty(bountyID)
	if bty.Status != "Open" {
		panic("bounty is not open")
	}
	if caller != bty.Creator {
		panic("only the bounty creator can cancel this bounty")
	}
	expired := bty.DeadlineBlock > 0 && runtime.ChainHeight() > bty.DeadlineBlock
	if len(bty.Submissions) > 0 && !expired {
		panic("cannot cancel bounty with existing submissions before deadline")
	}

	height := runtime.ChainHeight()
	bty.Status = "Cancelled"
	bty.ResolvedBlock = height

	openBountyCount--
	totalBountyPoolUgnot -= bty.Amount

	realmAddr := unsafe.CurrentRealm().Address()
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(realmAddr, bty.Creator, chain.NewCoins(chain.NewCoin("ugnot", bty.Amount)))

	recordActivity("CANCELLED", bty.Target, caller, "Bounty #"+strconv.FormatInt(bountyID, 10)+" refunded", height)
}

// ListBountiesJSON returns bounties filtered by status ("Open", "Resolved", "Cancelled", or "") as JSON.
func ListBountiesJSON(statusFilter string, limit int) string {
	if limit <= 0 {
		return "[]"
	}
	if limit > maxPageLimit {
		limit = maxPageLimit
	}
	filter := strings.TrimSpace(statusFilter)

	var b strings.Builder
	b.Grow(256)
	b.WriteByte('[')

	first := true
	shown := 0
	bounties.ReverseIterate("", "", func(key string, value any) bool {
		if shown >= limit {
			return true
		}
		bty := value.(*Bounty)
		if filter != "" && bty.Status != filter {
			return false
		}
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(encodeBountyJSON(bty))
		shown++
		return false
	})

	b.WriteByte(']')
	return b.String()
}

func encodeBountyJSON(bty *Bounty) string {
	var b strings.Builder
	b.Grow(280)
	b.WriteString(`{"id":`)
	b.WriteString(strconv.FormatInt(bty.ID, 10))
	b.WriteString(`,"target":"`)
	b.WriteString(escapeJSON(bty.Target.String()))
	b.WriteString(`","creator":"`)
	b.WriteString(escapeJSON(bty.Creator.String()))
	b.WriteString(`","amountUgnot":`)
	b.WriteString(strconv.FormatInt(bty.Amount, 10))
	b.WriteString(`,"prompt":"`)
	b.WriteString(escapeJSON(bty.Prompt))
	b.WriteString(`","status":"`)
	b.WriteString(bty.Status)
	b.WriteString(`","winner":"`)
	if bty.Winner.IsValid() {
		b.WriteString(escapeJSON(bty.Winner.String()))
	}
	b.WriteString(`","submissionCount":`)
	b.WriteString(strconv.Itoa(len(bty.Submissions)))
	b.WriteString(`,"createdBlock":`)
	b.WriteString(strconv.FormatInt(bty.CreatedBlock, 10))
	b.WriteString(`,"deadlineBlock":`)
	b.WriteString(strconv.FormatInt(bty.DeadlineBlock, 10))
	b.WriteByte('}')
	return b.String()
}

func mustGetBounty(id int64) *Bounty {
	if id <= 0 {
		panic("invalid bounty ID")
	}
	raw := bounties.Get(bountyKey(id))
	if raw == nil {
		panic("bounty not found")
	}
	return raw.(*Bounty)
}

func bountyKey(id int64) string {
	s := strconv.FormatInt(id, 10)
	if len(s) >= 10 {
		return s
	}
	return strings.Repeat("0", 10-len(s)) + s
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := (ugnot % 1000000) / 10000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac, 10)
	if frac < 10 {
		fracStr = "0" + fracStr
	}
	return strconv.FormatInt(whole, 10) + "." + strings.TrimRight(fracStr, "0") + " GNOT"
}
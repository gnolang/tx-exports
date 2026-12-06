// Package tavernescrow implements a trustless Gno.land realm for multi-contributor
// quest bounties with verifiable basis-point (10,000 bps = 100%) atomic ugnot splits.
package tavernescrow

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	StatusOpen      = "OPEN"
	StatusSubmitted = "SUBMITTED"
	StatusSettled   = "SETTLED"
	StatusCancelled = "CANCELLED"
	TotalBPS        = int64(10000)
)

type SplitShare struct {
	Contributor address
	Bps         int64
	PaidUgnot   int64
}

type Quest struct {
	ID             int64
	Sponsor        address
	Title          string
	SpecURI        string
	TotalUgnot     int64
	Status         string
	CreatedAt      time.Time
	Deadline       time.Time
	Splits         []SplitShare
	DeliverableURI string
	ProofHash      string
	SubmittedBy    address
}

var (
	nextQuestID int64 = 1
	questList   []*Quest
	questByID   = make(map[int64]*Quest)
)

func CreateQuest(cur realm, title, specURI string, deadlineSeconds int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls (maketx call) allowed")
	}
	cleanTitle := strings.TrimSpace(title)
	if cleanTitle == "" {
		panic("quest title must not be empty")
	}
	if deadlineSeconds <= 0 {
		panic("deadlineSeconds must be positive")
	}

	sent := unsafe.OriginSend()
	ugnotAmt := int64(0)
	for _, c := range sent {
		if c.Denom == "ugnot" && c.Amount > 0 {
			ugnotAmt += c.Amount
		}
	}
	if ugnotAmt <= 0 {
		panic("CreateQuest requires non-zero ugnot coin send")
	}

	now := time.Now()
	q := &Quest{
		ID:         nextQuestID,
		Sponsor:    cur.Previous().Address(),
		Title:      cleanTitle,
		SpecURI:    strings.TrimSpace(specURI),
		TotalUgnot: ugnotAmt,
		Status:     StatusOpen,
		CreatedAt:  now,
		Deadline:   now.Add(time.Duration(deadlineSeconds) * time.Second),
	}
	questList = append(questList, q)
	questByID[q.ID] = q
	nextQuestID++
	return q.ID
}

func SetSplit(cur realm, questID int64, addrsCSV, bpsCSV string) {
	q := mustQuest(questID)
	caller := cur.Previous().Address()
	if caller != q.Sponsor {
		panic("only quest sponsor can set splits")
	}
	if q.Status != StatusOpen && q.Status != StatusSubmitted {
		panic("cannot update splits after settlement or cancellation")
	}

	rawAddrs := strings.Split(addrsCSV, ",")
	rawBps := strings.Split(bpsCSV, ",")
	if len(rawAddrs) == 0 || len(rawAddrs) != len(rawBps) {
		panic("addresses and basis points length mismatch")
	}

	seen := make(map[address]bool)
	var sumBps int64
	splits := make([]SplitShare, 0, len(rawAddrs))
	for i := range rawAddrs {
		addr := address(strings.TrimSpace(rawAddrs[i]))
		if !addr.IsValid() {
			panic("invalid contributor address")
		}
		if seen[addr] {
			panic("duplicate contributor address")
		}
		seen[addr] = true

		bpsVal, err := strconv.Atoi(strings.TrimSpace(rawBps[i]))
		if err != nil || bpsVal <= 0 {
			panic("basis points must be positive integer")
		}
		sumBps += int64(bpsVal)
		splits = append(splits, SplitShare{
			Contributor: addr,
			Bps:         int64(bpsVal),
		})
	}
	if sumBps != TotalBPS {
		panic("basis points must sum to exactly 10000")
	}
	q.Splits = splits
}

func SubmitWork(cur realm, questID int64, deliverableURI, proofHash string) {
	q := mustQuest(questID)
	if q.Status != StatusOpen && q.Status != StatusSubmitted {
		panic("quest is not accepting deliverables")
	}
	uri := strings.TrimSpace(deliverableURI)
	hash := strings.TrimSpace(proofHash)
	if uri == "" || hash == "" {
		panic("deliverableURI and proofHash are required")
	}
	caller := cur.Previous().Address()
	if len(q.Splits) > 0 && !hasContributor(q, caller) && caller != q.Sponsor {
		panic("caller is not listed in quest contributor splits")
	}
	q.DeliverableURI = uri
	q.ProofHash = hash
	q.SubmittedBy = caller
	q.Status = StatusSubmitted
}

func ApproveAndSplit(cur realm, questID int64) string {
	q := mustQuest(questID)
	caller := cur.Previous().Address()
	if caller != q.Sponsor {
		panic("only sponsor can approve and settle quest")
	}
	if q.Status != StatusOpen && q.Status != StatusSubmitted {
		panic("quest already finalized")
	}
	if len(q.Splits) == 0 {
		panic("contributor splits must be configured before settlement")
	}

	// Checks-effects-interactions: finalize state before banker transfers.
	q.Status = StatusSettled

	payouts := make([]int64, len(q.Splits))
	var distributed int64
	for i, s := range q.Splits {
		amt := (q.TotalUgnot * s.Bps) / TotalBPS
		payouts[i] = amt
		distributed += amt
	}
	// Guarantee exact conservation of integer ugnot with remainder dust going to index 0.
	dust := q.TotalUgnot - distributed
	if dust > 0 {
		payouts[0] += dust
	}

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	parts := make([]string, 0, len(q.Splits))
	for i := range q.Splits {
		q.Splits[i].PaidUgnot = payouts[i]
		if payouts[i] > 0 {
			banker_.SendCoins(realmAddr, q.Splits[i].Contributor, chain.Coins{{Denom: "ugnot", Amount: payouts[i]}})
		}
		parts = append(parts, q.Splits[i].Contributor.String()+"="+strconv.FormatInt(payouts[i], 10)+"ugnot")
	}
	return strings.Join(parts, ";")
}

func CancelExpired(cur realm, questID int64) int64 {
	q := mustQuest(questID)
	caller := cur.Previous().Address()
	if caller != q.Sponsor {
		panic("only sponsor can cancel expired quest")
	}
	if q.Status != StatusOpen && q.Status != StatusSubmitted {
		panic("quest already finalized")
	}
	if !time.Now().After(q.Deadline) {
		panic("quest deadline has not expired yet")
	}

	q.Status = StatusCancelled
	refund := q.TotalUgnot
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), q.Sponsor, chain.Coins{{Denom: "ugnot", Amount: refund}})
	return refund
}

func Render(path string) string {
	clean := strings.TrimSpace(path)
	if strings.HasPrefix(clean, "quest/") {
		idStr := strings.TrimPrefix(clean, "quest/")
		idVal, err := strconv.Atoi(idStr)
		if err != nil {
			return "# Quest Not Found\n\nInvalid quest ID: `" + idStr + "`"
		}
		q, ok := questByID[int64(idVal)]
		if !ok {
			return "# Quest #" + idStr + " Not Found\n"
		}
		return renderQuestDetail(q)
	}

	var activeUgnot int64
	var settledUgnot int64
	for _, q := range questList {
		if q.Status == StatusOpen || q.Status == StatusSubmitted {
			activeUgnot += q.TotalUgnot
		} else if q.Status == StatusSettled {
			settledUgnot += q.TotalUgnot
		}
	}

	var b strings.Builder
	b.WriteString("# TavernEscrow — Trustless Quest & Tip-Split Realm\n\n")
	b.WriteString("Atomic `ugnot` escrow with verified `10,000 bps` multi-contributor payouts on Gno.land.\n\n")
	b.WriteString("- **Total Quests:** " + strconv.Itoa(len(questList)) + "\n")
	b.WriteString("- **Active Escrowed Vault:** " + strconv.FormatInt(activeUgnot, 10) + " `ugnot`\n")
	b.WriteString("- **Settled Disbursed:** " + strconv.FormatInt(settledUgnot, 10) + " `ugnot`\n\n")

	if len(questList) == 0 {
		b.WriteString("_No quests created yet. Call `CreateQuest(title, specURI, deadlineSeconds)` with attached `ugnot`._\n")
		return b.String()
	}

	b.WriteString("| ID | Title | Vault (`ugnot`) | Status | Contributors |\n")
	b.WriteString("| --- | --- | ---: | --- | ---: |\n")
	for _, q := range questList {
		idStr := strconv.FormatInt(q.ID, 10)
		b.WriteString("| [#" + idStr + "](:quest/" + idStr + ") | " + q.Title + " | " + strconv.FormatInt(q.TotalUgnot, 10) + " | `" + q.Status + "` | " + strconv.Itoa(len(q.Splits)) + " |\n")
	}
	return b.String()
}

func renderQuestDetail(q *Quest) string {
	var b strings.Builder
	b.WriteString("# Quest #" + strconv.FormatInt(q.ID, 10) + ": " + q.Title + "\n\n")
	b.WriteString("- **Status:** `" + q.Status + "`\n")
	b.WriteString("- **Sponsor:** `" + q.Sponsor.String() + "`\n")
	b.WriteString("- **Escrowed Vault:** `" + strconv.FormatInt(q.TotalUgnot, 10) + " ugnot`\n")
	b.WriteString("- **Spec URI:** " + q.SpecURI + "\n")
	if q.DeliverableURI != "" {
		b.WriteString("- **Deliverable:** " + q.DeliverableURI + " (`" + q.ProofHash + "`)\n")
	}
	b.WriteString("\n## Contributor Splits (10,000 bps = 100%)\n\n")
	if len(q.Splits) == 0 {
		b.WriteString("_Splits not configured yet._\n")
		return b.String()
	}
	b.WriteString("| Contributor | Share (`bps`) | Paid (`ugnot`) |\n")
	b.WriteString("| --- | ---: | ---: |\n")
	for _, s := range q.Splits {
		b.WriteString("| `" + s.Contributor.String() + "` | " + strconv.FormatInt(s.Bps, 10) + " | " + strconv.FormatInt(s.PaidUgnot, 10) + " |\n")
	}
	return b.String()
}

func mustQuest(questID int64) *Quest {
	q, ok := questByID[questID]
	if !ok {
		panic("quest not found")
	}
	return q
}

func hasContributor(q *Quest, addr address) bool {
	for _, s := range q.Splits {
		if s.Contributor == addr {
			return true
		}
	}
	return false
}

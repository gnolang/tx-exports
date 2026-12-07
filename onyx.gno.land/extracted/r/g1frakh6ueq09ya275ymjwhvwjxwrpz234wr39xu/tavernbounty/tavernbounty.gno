package tavernbounty

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"
	"time"
)

const (
	StatusOpen      = "OPEN"
	StatusSubmitted = "SUBMITTED"
	StatusCompleted = "COMPLETED"
	StatusCancelled = "CANCELLED"
)

type Bounty struct {
	ID          int
	Title       string
	Category    string
	Description string
	Creator     address
	RewardUgnot int64
	Status      string
	Hunter      address
	Proof       string
	CreatedAt   int64
	UpdatedAt   int64
}

type HunterStat struct {
	Addr        address
	Completed   int
	EarnedUgnot int64
}

var (
	bounties    []*Bounty
	nextID      = 1
	totalPaid   int64
	totalEscrow int64
	hunterStats []*HunterStat
)

// PostBounty creates a new bounty and escrows the sent ugnot reward in the realm.
// Attach ugnot coins with -send (e.g. 1000000ugnot).
func PostBounty(cur realm, title, category, description string) int {
	title = strings.TrimSpace(title)
	category = strings.TrimSpace(strings.ToLower(category))
	description = strings.TrimSpace(description)

	if title == "" || len(title) > 80 {
		panic("title must be 1..80 characters")
	}
	if !isValidCategory(category) {
		panic("category must be one of: code, art, lore, test, docs")
	}
	if description == "" || len(description) > 400 {
		panic("description must be 1..400 characters")
	}

	sent := banker.OriginSend()
	reward := sent.AmountOf("ugnot")
	if reward <= 0 {
		panic("must send > 0 ugnot as bounty reward")
	}

	caller := runtime.OriginCaller()
	now := time.Now().Unix()

	b := &Bounty{
		ID:          nextID,
		Title:       title,
		Category:    category,
		Description: description,
		Creator:     caller,
		RewardUgnot: reward,
		Status:      StatusOpen,
		CreatedAt:   now,
		UpdatedAt:   now,
	}
	nextID++
	bounties = append(bounties, b)
	totalEscrow += reward

	chain.Emit(
		"BountyPosted",
		"id", strconv.Itoa(b.ID),
		"creator", string(caller),
		"category", category,
		"reward_ugnot", strconv.FormatInt(reward, 10),
	)
	return b.ID
}

// SubmitProof lets any hunter submit proof of work for an OPEN bounty.
func SubmitProof(cur realm, id int, proof string) {
	b := mustGetBounty(id)
	if b.Status != StatusOpen {
		panic("bounty is not OPEN")
	}
	caller := runtime.OriginCaller()
	if caller == b.Creator {
		panic("creator cannot claim own bounty")
	}
	proof = strings.TrimSpace(proof)
	if proof == "" || len(proof) > 240 {
		panic("proof must be 1..240 characters")
	}

	b.Hunter = caller
	b.Proof = proof
	b.Status = StatusSubmitted
	b.UpdatedAt = time.Now().Unix()

	chain.Emit(
		"ProofSubmitted",
		"id", strconv.Itoa(b.ID),
		"hunter", string(caller),
	)
}

// RejectProof lets the bounty creator reject a submitted proof and reopen the bounty.
func RejectProof(cur realm, id int) {
	b := mustGetBounty(id)
	if b.Status != StatusSubmitted {
		panic("bounty has no pending submission")
	}
	caller := runtime.OriginCaller()
	if caller != b.Creator {
		panic("only bounty creator can reject proof")
	}

	b.Hunter = ""
	b.Proof = ""
	b.Status = StatusOpen
	b.UpdatedAt = time.Now().Unix()

	chain.Emit("ProofRejected", "id", strconv.Itoa(b.ID))
}

// ApproveAndPay lets the bounty creator approve the submitted proof and release escrowed ugnot to the hunter.
func ApproveAndPay(cur realm, id int) {
	b := mustGetBounty(id)
	if b.Status != StatusSubmitted {
		panic("bounty must be in SUBMITTED state")
	}
	caller := runtime.OriginCaller()
	if caller != b.Creator {
		panic("only bounty creator can approve and pay")
	}

	realmAddr := runtime.CurrentRealm().Address()
	bnk := banker.NewBanker(banker.BankerTypeRealmSend)
	bnk.SendCoins(realmAddr, b.Hunter, chain.NewCoins(chain.NewCoin("ugnot", b.RewardUgnot)))

	b.Status = StatusCompleted
	b.UpdatedAt = time.Now().Unix()
	totalEscrow -= b.RewardUgnot
	totalPaid += b.RewardUgnot
	recordHunterWin(b.Hunter, b.RewardUgnot)

	chain.Emit(
		"BountyPaid",
		"id", strconv.Itoa(b.ID),
		"hunter", string(b.Hunter),
		"reward_ugnot", strconv.FormatInt(b.RewardUgnot, 10),
	)
}

// CancelBounty lets the creator cancel an OPEN bounty and receive a full ugnot refund.
func CancelBounty(cur realm, id int) {
	b := mustGetBounty(id)
	if b.Status != StatusOpen {
		panic("only OPEN bounties can be cancelled")
	}
	caller := runtime.OriginCaller()
	if caller != b.Creator {
		panic("only bounty creator can cancel")
	}

	realmAddr := runtime.CurrentRealm().Address()
	bnk := banker.NewBanker(banker.BankerTypeRealmSend)
	bnk.SendCoins(realmAddr, b.Creator, chain.NewCoins(chain.NewCoin("ugnot", b.RewardUgnot)))

	b.Status = StatusCancelled
	b.UpdatedAt = time.Now().Unix()
	totalEscrow -= b.RewardUgnot

	chain.Emit(
		"BountyCancelled",
		"id", strconv.Itoa(b.ID),
		"creator", string(b.Creator),
	)
}

func isValidCategory(c string) bool {
	return c == "code" || c == "art" || c == "lore" || c == "test" || c == "docs"
}

func mustGetBounty(id int) *Bounty {
	if id < 1 || id > len(bounties) {
		panic("bounty not found")
	}
	return bounties[id-1]
}

func recordHunterWin(addr address, reward int64) {
	for _, s := range hunterStats {
		if s.Addr == addr {
			s.Completed++
			s.EarnedUgnot += reward
			return
		}
	}
	hunterStats = append(hunterStats, &HunterStat{
		Addr:        addr,
		Completed:   1,
		EarnedUgnot: reward,
	})
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := (ugnot % 1000000) / 10000
	if frac < 10 {
		return strconv.FormatInt(whole, 10) + ".0" + strconv.FormatInt(frac, 10) + " GNOT"
	}
	return strconv.FormatInt(whole, 10) + "." + strconv.FormatInt(frac, 10) + " GNOT"
}

func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# TavernBounty\n\n")
	sb.WriteString("On-chain micro-bounty & quest board with native **GNOT escrow** for the Gnome Tavern.\n\n")

	openCount, subCount, doneCount := 0, 0, 0
	for _, b := range bounties {
		switch b.Status {
		case StatusOpen:
			openCount++
		case StatusSubmitted:
			subCount++
		case StatusCompleted:
			doneCount++
		}
	}

	sb.WriteString("## Board Stats\n\n")
	sb.WriteString("| Open | Submitted | Completed | Escrowed | Total Paid |\n")
	sb.WriteString("| :---: | :---: | :---: | :---: | :---: |\n")
	sb.WriteString("| " + strconv.Itoa(openCount) + " | " + strconv.Itoa(subCount) + " | " + strconv.Itoa(doneCount) + " | " + formatGnot(totalEscrow) + " | " + formatGnot(totalPaid) + " |\n\n")

	sb.WriteString("## Quests\n\n")
	if len(bounties) == 0 {
		sb.WriteString("_No quests posted yet. Call `PostBounty` with attached `ugnot` to post the first quest!_\n\n")
	} else {
		sb.WriteString("| # | Title | Category | Reward | Status | Creator | Hunter |\n")
		sb.WriteString("| :---: | :--- | :---: | :---: | :---: | :--- | :--- |\n")
		for i := len(bounties) - 1; i >= 0; i-- {
			b := bounties[i]
			hunter := "—"
			if b.Hunter != "" {
				hunter = shortAddr(b.Hunter)
			}
			sb.WriteString("| " + strconv.Itoa(b.ID) + " | **" + b.Title + "** | `" + b.Category + "` | " + formatGnot(b.RewardUgnot) + " | `" + b.Status + "` | " + shortAddr(b.Creator) + " | " + hunter + " |\n")
		}
		sb.WriteString("\n")
	}

	if len(hunterStats) > 0 {
		sb.WriteString("## Top Hunters\n\n")
		sb.WriteString("| Hunter | Completed | Total Earned |\n")
		sb.WriteString("| :--- | :---: | :---: |\n")
		for _, s := range hunterStats {
			sb.WriteString("| " + shortAddr(s.Addr) + " | " + strconv.Itoa(s.Completed) + " | " + formatGnot(s.EarnedUgnot) + " |\n")
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Quick CLI\n\n")
	sb.WriteString("```bash\n")
	sb.WriteString("# Post a quest with 5 GNOT escrow\n")
	sb.WriteString("gnokey maketx call -pkgpath gno.land/r/g1frakh6ueq09ya275ymjwhvwjxwrpz234wr39xu/tavernbounty -func PostBounty -args \"Fix README\" -args \"docs\" -args \"Add quickstart\" -send 5000000ugnot ...\n")
	sb.WriteString("```\n")
	return sb.String()
}

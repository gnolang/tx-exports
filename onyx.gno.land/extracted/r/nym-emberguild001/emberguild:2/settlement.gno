package emberguild

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nym-emberguild001/guildrules"
)

// ApproveDelivery releases escrowed GNOT to the hunter and records reputation.
func ApproveDelivery(cur realm, questID uint64, rating int, review string) {
	if !cur.Previous().IsUserCall() {
		panic("emberguild: direct EOA call required")
	}
	caller := cur.Previous().Address()
	q := findQuest(questID)
	if q.Patron != caller {
		panic("emberguild: only quest patron can approve settlement")
	}
	if q.Status != StatusSubmitted {
		panic("emberguild: quest has no submitted delivery to approve")
	}
	if rating < 1 || rating > 5 {
		panic("emberguild: rating must be between 1 and 5")
	}
	hunterNet, fee := guildrules.SplitPayout(q.RewardUgnot, HearthFeeBps)
	q.Status = StatusPaid
	q.Rating = rating
	q.Review = cleanText(review, 200)
	q.UpdatedHeight = runtime.ChainHeight()

	totalEscrowed -= q.RewardUgnot
	totalSettled += hunterNet
	hearthTreasury += fee

	hp := getOrCreateProfile(q.Hunter)
	hp.QuestsCompleted++
	hp.EarnedUgnot += hunterNet
	hp.RatingSum += rating
	hp.RatingCount++

	vault := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if vault.GetCoin(cur.Address(), "ugnot") < hunterNet {
		panic("emberguild: insufficient escrow vault balance")
	}
	vault.SendCoins(cur.Address(), q.Hunter, chain.NewCoins(chain.NewCoin("ugnot", hunterNet)))
	chain.Emit("QuestSettled", "id", strconv.FormatUint(questID, 10), "hunter", q.Hunter.String(), "payout", strconv.FormatInt(hunterNet, 10))
}

// CancelOpenQuest refunds 100% of escrowed GNOT back to the patron before claim.
func CancelOpenQuest(cur realm, questID uint64) {
	if !cur.Previous().IsUserCall() {
		panic("emberguild: direct EOA call required")
	}
	caller := cur.Previous().Address()
	q := findQuest(questID)
	if q.Patron != caller {
		panic("emberguild: only patron can cancel quest")
	}
	if q.Status != StatusOpen {
		panic("emberguild: only OPEN quests can be cancelled unilaterally")
	}
	q.Status = StatusCancelled
	q.UpdatedHeight = runtime.ChainHeight()
	totalEscrowed -= q.RewardUgnot

	vault := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	vault.SendCoins(cur.Address(), q.Patron, chain.Coins{{"ugnot", q.RewardUgnot}})
	chain.Emit("QuestCancelled", "id", strconv.FormatUint(questID, 10), "refund", strconv.FormatInt(q.RewardUgnot, 10))
}

// ToastRound sends a direct tavern ale tip in GNOT to an artisan and posts a toast.
func ToastRound(cur realm, recipient address, message string) {
	if !cur.Previous().IsUserCall() {
		panic("emberguild: direct EOA call required for toast tip")
	}
	sender := cur.Previous().Address()
	if !recipient.IsValid() || sender == recipient {
		panic("emberguild: valid distinct recipient address required")
	}
	tip := unsafe.OriginSend().AmountOf("ugnot")
	if tip < 10000 {
		panic("emberguild: minimum toast tip is 10000 ugnot (0.01 GNOT)")
	}
	msg := cleanText(message, 160)
	if msg == "" {
		msg = "Cheers from the EmberGuild hearth!"
	}
	id := uint64(len(toasts) + 1)
	toasts = append(toasts, &ToastEntry{
		ID:        id,
		Sender:    sender,
		Recipient: recipient,
		Amount:    tip,
		Message:   msg,
		Height:    runtime.ChainHeight(),
	})
	totalToastTips += tip
	rp := getOrCreateProfile(recipient)
	rp.TipsReceived += tip

	vault := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	vault.SendCoins(cur.Address(), recipient, chain.Coins{{"ugnot", tip}})
	chain.Emit("TavernToast", "id", strconv.FormatUint(id, 10), "from", sender.String(), "to", recipient.String(), "tip", strconv.FormatInt(tip, 10))
}

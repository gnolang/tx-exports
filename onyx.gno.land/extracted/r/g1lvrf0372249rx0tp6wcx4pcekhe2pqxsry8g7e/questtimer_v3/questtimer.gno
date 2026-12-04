package questtimer_v3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	bellringer "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v2"
	"strconv"
	"time"
)

const QUEST_TIP int64 = 5000

type Quest struct {
	BellID    string
	Title     string
	Poster    address
	Reward    int64
	Deadline  time.Time
	Status    string
	Completer address
}

var quest Quest

// PostQuest escrows the reward and a fixed 5000ugnot keeper tip.
func PostQuest(cur realm, title string, deadline time.Time, reward int64) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("quest posting must be a direct user call")
	}
	return postQuest(cur, title, deadline, reward)
}

func postQuest(cur realm, title string, deadline time.Time, reward int64) string {
	if quest.Status == "Open" {
		panic("complete or expire the active quest before posting another")
	}
	if reward <= 0 || reward > 1000000000000 {
		panic("reward must be between 1 and 1000000000000 ugnot")
	}
	if !deadline.After(time.Now()) {
		panic("deadline must be in the future")
	}
	total := reward + QUEST_TIP
	if unsafe.OriginSend().AmountOf("ugnot") != total ||
		unsafe.OriginSend().String() != chain.NewCoins(chain.NewCoin("ugnot", total)).String() {
		panic("attach exactly reward + 5000ugnot")
	}

	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), chain.PackageAddress("gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v2"), chain.NewCoins(chain.NewCoin("ugnot", QUEST_TIP)))
	bellID := bellringer.ScheduleFromRealm(cross(cur), title, deadline, cur.PkgPath(), "Expire", QUEST_TIP)
	quest = Quest{
		BellID: bellID, Title: title, Poster: unsafe.OriginCaller(),
		Reward: reward, Deadline: deadline, Status: "Open",
	}
	chain.Emit("QuestPosted", "bellID", bellID, "poster", quest.Poster.String(), "reward", strconv.FormatInt(reward, 10))
	return bellID
}

// PostQuestIn takes a relative deadline delay for simple gnoweb forms.
func PostQuestIn(cur realm, title string, deadlineDelaySeconds int64, reward int64) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("quest posting must be a direct user call")
	}
	if deadlineDelaySeconds < 30 || deadlineDelaySeconds > 604800 {
		panic("deadline delay must be between 30 seconds and 7 days")
	}
	return postQuest(cur, title, time.Now().Add(time.Duration(deadlineDelaySeconds)*time.Second), reward)
}

// Complete lets the first caller claim the reward before the deadline.
// The original poster receives the keeper tip back from Bellringer.
func Complete(cur realm) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("Complete must be called directly by a user")
	}
	completeQuest(cur)
}

func completeQuest(cur realm) {
	if quest.Status != "Open" || !canCompleteQuest(quest.Status, quest.Deadline, time.Now()) {
		panic("quest is not open or its deadline has passed")
	}
	// Bellringer refunds the tip to this realm (the scheduler); forward it
	// to the poster who funded it.
	bellringer.CancelFromRealm(cross(cur), quest.BellID)
	completer := unsafe.OriginCaller()
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), quest.Poster, chain.NewCoins(chain.NewCoin("ugnot", QUEST_TIP)))
	bank.SendCoins(cur.Address(), completer, chain.NewCoins(chain.NewCoin("ugnot", quest.Reward)))
	quest.Status = "Completed"
	quest.Completer = completer
	chain.Emit("QuestCompleted", "bellID", quest.BellID, "completer", completer.String())
}

// Expire is the public target action. It rings Bellringer, then refunds the poster.
func Expire(cur realm) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("Expire must be triggered by a keeper/user transaction")
	}
	expireQuest(cur)
}

func expireQuest(cur realm) {
	if quest.Status != "Open" || !canExpireQuest(quest.Status, quest.Deadline, time.Now()) {
		panic("quest is not due or is already settled")
	}
	bellringer.Ring(cross(cur), quest.BellID)
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), quest.Poster, chain.NewCoins(chain.NewCoin("ugnot", quest.Reward)))
	quest.Status = "Expired"
	chain.Emit("QuestExpired", "bellID", quest.BellID, "poster", quest.Poster.String())
}

func canCompleteQuest(status string, deadline time.Time, now time.Time) bool {
	return status == "Open" && now.Before(deadline)
}

func canExpireQuest(status string, deadline time.Time, now time.Time) bool {
	return status == "Open" && !now.Before(deadline)
}

func GetQuest() Quest {
	return quest
}

func Render(path string) string {
	out := "# Quest Timer\n\nPost a GNOT reward with a deadline. The first completion before the deadline claims it; otherwise the keeper triggers Expire and the poster is refunded.\n\n"
	out += "- Status: **" + quest.Status + "**\n"
	out += "- Bell ID: " + quest.BellID + "\n"
	out += "- Quest: " + quest.Title + "\n"
	out += "- Poster: " + quest.Poster.String() + "\n"
	out += "- Reward: " + strconv.FormatInt(quest.Reward, 10) + " ugnot\n"
	out += "- Deadline: " + quest.Deadline.String() + "\n"
	if quest.Completer != "" {
		out += "- Completer: " + quest.Completer.String() + "\n"
	}
	out += "\nCall PostQuestIn with reward + 5000ugnot attached. Complete before the deadline to receive the reward and cancel the bell (keeper tip refunded to poster). Otherwise Expire rings the bell and returns the reward to the poster."
	return out
}

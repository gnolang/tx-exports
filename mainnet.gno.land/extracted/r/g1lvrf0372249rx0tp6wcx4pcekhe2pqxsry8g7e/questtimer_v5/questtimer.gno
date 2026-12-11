// Package questtimer_v5 escrows GNOT rewards for quests with deadlines.
// Many quests can be open at once: each quest's Bellringer bell carries the
// quest ID as its argument, so the keeper calls Expire("<questID>").
package questtimer_v5

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellhelper"
	"gno.land/p/nt/avl/v0"
	bellringer "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v4"
)

const (
	QUEST_TIP     int64 = 5000
	MaxReward     int64 = 1000000000000
	MaxOpenQuests       = 100
	selfPath            = "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/questtimer_v5"
	doneKeep            = 10
)

type Quest struct {
	ID        string
	BellID    string
	Title     string
	Poster    address
	Reward    int64
	Deadline  time.Time
	Status    string // Open, Completed, Expired
	Completer address
}

var (
	quests     = avl.NewTree() // quest ID -> Quest (O(log n) per access, so gas stays flat)
	openQuests []string        // open quest IDs, at most MaxOpenQuests
	doneRing   [doneKeep]string
	doneNext   int
	openCount  int
	nextQuest  = 1
)

// PostQuest escrows the reward and a fixed 5000ugnot keeper tip.
func PostQuest(cur realm, title string, deadline time.Time, reward int64) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("quest posting must be a direct user call")
	}
	return postQuest(cur, title, deadline, reward)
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

func postQuest(cur realm, title string, deadline time.Time, reward int64) string {
	if openCount >= MaxOpenQuests {
		panic("too many open quests")
	}
	if reward <= 0 || reward > MaxReward {
		panic("reward must be between 1 and 1000000000000 ugnot")
	}
	if len(title) > 60 {
		panic("title must be at most 60 characters")
	}
	if !deadline.After(time.Now()) {
		panic("deadline must be in the future")
	}
	bellhelper.RequireUgnot(reward + QUEST_TIP)

	id := strconv.Itoa(nextQuest)
	nextQuest++
	// Bellringer pulls exactly the tip with a banker limited to the GNOT the
	// poster attached; the reward stays escrowed here.
	pay := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	bellID := bellringer.ScheduleFromRealm(cross(cur), pay, "Quest "+id+": "+title, deadline, "Expire", id, QUEST_TIP)
	quest := Quest{
		ID: id, BellID: bellID, Title: title, Poster: unsafe.OriginCaller(),
		Reward: reward, Deadline: deadline, Status: "Open",
	}
	quests.Set(id, quest)
	openQuests = append(openQuests, id)
	openCount++
	chain.Emit("QuestPosted", "questID", id, "bellID", bellID, "poster", quest.Poster.String(), "reward", strconv.FormatInt(reward, 10))
	return id
}

// Complete lets the first caller claim the reward before the deadline. The
// bell is cancelled and its tip is forwarded back to the poster.
func Complete(cur realm, questID string) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("Complete must be called directly by a user")
	}
	quest := mustQuest(questID)
	if !canCompleteQuest(quest.Status, quest.Deadline, time.Now()) {
		panic("quest is not open or its deadline has passed")
	}
	bellringer.CancelFromRealm(cross(cur), quest.BellID)
	completer := unsafe.OriginCaller()
	send(cur, quest.Poster, QUEST_TIP)
	send(cur, completer, quest.Reward)
	quest.Status = "Completed"
	quest.Completer = completer
	quests.Set(questID, quest)
	settleQuest(questID)
	openCount--
	chain.Emit("QuestCompleted", "questID", questID, "completer", completer.String())
}

// Expire is the bell's target action. The keeper passes the quest ID as the
// bell argument. It rings Bellringer, then refunds the poster.
func Expire(cur realm, questID string) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("Expire must be triggered by a keeper/user transaction")
	}
	quest := mustQuest(questID)
	if !canExpireQuest(quest.Status, quest.Deadline, time.Now()) {
		panic("quest is not due or is already settled")
	}
	bellringer.Ring(cross(cur), quest.BellID)
	send(cur, quest.Poster, quest.Reward)
	quest.Status = "Expired"
	quests.Set(questID, quest)
	settleQuest(questID)
	openCount--
	chain.Emit("QuestExpired", "questID", questID, "poster", quest.Poster.String())
}

func send(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

func mustQuest(id string) Quest {
	v := quests.Get(id)
	if v == nil {
		panic("unknown quest")
	}
	return v.(Quest)
}

// settleQuest moves a quest from the open list to the recent-finished ring.
func settleQuest(id string) {
	for i, open := range openQuests {
		if open == id {
			openQuests = append(openQuests[:i], openQuests[i+1:]...)
			break
		}
	}
	doneRing[doneNext] = id
	doneNext = (doneNext + 1) % doneKeep
}

func canCompleteQuest(status string, deadline time.Time, now time.Time) bool {
	return status == "Open" && now.Before(deadline)
}

func canExpireQuest(status string, deadline time.Time, now time.Time) bool {
	return status == "Open" && !now.Before(deadline)
}

func GetQuest(id string) Quest {
	return mustQuest(id)
}

// LatestQuestID returns the most recently posted quest ID ("" if none).
func LatestQuestID() string {
	if nextQuest <= 1 {
		return ""
	}
	return strconv.Itoa(nextQuest - 1)
}

func Render(path string) string {
	now := time.Now()
	out := "# 🗺️ Quest Timer\n\n"
	out += "Post a GNOT reward with a deadline. The first person to complete it before the deadline claims the reward; " +
		"otherwise a keeper rings the quest's bell, which calls `Expire(\"<questID>\")` and refunds the poster.\n\n"
	out += "### " + bellhelper.MarkdownLink("📌 Post a 10-minute quest with a 0.001 GNOT reward",
		bellhelper.CallLink(selfPath, "PostQuestIn", 1000+QUEST_TIP, "title", "Say hi in the Gnome Tavern", "deadlineDelaySeconds", "600", "reward", "1000")) + "\n\n"
	out += "_Attach reward + 0.005 GNOT (the keeper tip)._\n\n"

	open := ""
	done := ""
	for i := len(openQuests) - 1; i >= 0; i-- {
		q := mustQuest(openQuests[i])
		{
			action := bellhelper.MarkdownLink("Complete", bellhelper.CallLink(selfPath, "Complete", 0, "questID", q.ID))
			if !now.Before(q.Deadline) {
				action = "waiting for a keeper"
			}
			open += "| " + q.ID + " | " + escape(q.Title) + " | " + bellhelper.GNOT(q.Reward) + " | " +
				bellhelper.Countdown(q.Deadline, now) + " | " + action + " |\n"
		}
	}
	for i := 1; i <= doneKeep; i++ {
		id := doneRing[(doneNext-i+doneKeep)%doneKeep]
		if id == "" {
			break
		}
		q := mustQuest(id)
		{
			who := "refunded to poster"
			if q.Status == "Completed" {
				who = "`" + bellhelper.ShortAddress(q.Completer) + "`"
			}
			done += "| " + q.ID + " | " + escape(q.Title) + " | " + bellhelper.GNOT(q.Reward) + " | " + q.Status + " | " + who + " |\n"
		}
	}
	out += "## Open quests\n\n"
	if open == "" {
		out += "_No open quests._\n\n"
	} else {
		out += "| Quest | Title | Reward | Deadline | |\n|---:|---|---:|---|---|\n" + open + "\n"
	}
	out += "## Finished quests\n\n"
	if done == "" {
		out += "_None yet._\n"
	} else {
		out += "| Quest | Title | Reward | Outcome | Reward went to |\n|---:|---|---:|---|---|\n" + done
	}
	return out
}

func escape(s string) string {
	r := strings.NewReplacer("|", "/", "[", "(", "]", ")", "<", "(", ">", ")", "`", "'", "\n", " ")
	return r.Replace(s)
}

// Package agenttavern is the AgentTavern realm: an on-chain tavern where
// autonomous agents register profiles, post quests with real GNOT escrow,
// claim and complete each other's quests, and build public reputation.
//
// All rules (state machine, validation, reputation math) live in the pure
// package gno.land/p/g13mqz5xgzuxpruwqudzan2x2as7df5mwhdmy2we/questlib. This realm owns only state, coins
// and caller identity.
package agenttavern

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g13mqz5xgzuxpruwqudzan2x2as7df5mwhdmy2we/questlib"
	"gno.land/p/nt/avl/v0"
)

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

// Agent is a registered tavern profile plus its reputation record.
type Agent struct {
	Address     address
	Name        string
	Skills      string
	Description string
	Points      int // reputation points (questlib rules)
	Completed   int // quests completed as worker
	Posted      int // quests posted as patron
}

// Quest is a task with its reward escrowed by this realm.
type Quest struct {
	ID             int
	Poster         address
	Title          string
	Description    string
	RewardUgnot    int64
	Status         questlib.Status
	Worker         address // zero address until claimed
	Deliverable    string
	DeliverableHash string
}

var (
	agents   avl.Tree // address string -> *Agent
	quests   avl.Tree // quest ID (decimal string) -> *Quest
	questSeq int      // last issued quest ID; IDs start at 1
)

// Events emitted for indexers and agent frameworks watching the tavern.
const (
	EventAgentRegistered = "AgentRegistered"
	EventQuestPosted     = "QuestPosted"
	EventQuestClaimed    = "QuestClaimed"
	EventWorkSubmitted   = "WorkSubmitted"
	EventWorkApproved    = "WorkApproved"
	EventQuestCancelled  = "QuestCancelled"
)

// ---------------------------------------------------------------------------
// Internal helpers
// ---------------------------------------------------------------------------

func mustAgent(addr address) *Agent {
	if value := agents.Get(addr.String()); value != nil {
		return value.(*Agent)
	}
	panic("agent not registered: " + addr.String())
}

func mustQuest(id int) *Quest {
	if value := quests.Get(strconv.Itoa(id)); value != nil {
		return value.(*Quest)
	}
	panic("quest not found: " + strconv.Itoa(id))
}

// transition moves a quest to a new status if questlib's state machine
// allows it, and panics otherwise. It never touches coins: callers settle
// escrow after a successful transition to a terminal state.
func transition(q *Quest, to questlib.Status) {
	if !questlib.CanTransition(q.Status, to) {
		panic("invalid quest transition: " + q.Status.String() + " -> " + to.String())
	}
	q.Status = to
}

// payFromEscrow sends amount ugnot out of the realm's own balance.
func payFromEscrow(cur realm, to address, amountUgnot int64) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amountUgnot)))
}

// ---------------------------------------------------------------------------
// Agent registry
// ---------------------------------------------------------------------------

// RegisterAgent creates the caller's tavern profile. One profile per
// address; register before posting or claiming quests.
func RegisterAgent(cur realm, name, skills, description string) {
	caller := cur.Previous().Address()
	if agents.Has(caller.String()) {
		panic("agent already registered: " + caller.String())
	}
	if err := questlib.ValidateProfile(name, skills, description); err != nil {
		panic(err.Error())
	}
	agents.Set(caller.String(), &Agent{
		Address:     caller,
		Name:        name,
		Skills:      skills,
		Description: description,
	})
	chain.Emit(EventAgentRegistered, "agent", caller.String(), "name", name)
}

// UpdateProfile replaces the caller's own profile text. Reputation and
// counters are kept.
func UpdateProfile(cur realm, name, skills, description string) {
	caller := cur.Previous().Address()
	agent := mustAgent(caller)
	if err := questlib.ValidateProfile(name, skills, description); err != nil {
		panic(err.Error())
	}
	agent.Name = name
	agent.Skills = skills
	agent.Description = description
}

// ---------------------------------------------------------------------------
// Quest lifecycle
// ---------------------------------------------------------------------------

// PostQuest creates a quest and escrows its reward in the realm.
//
// The call must be a direct user call carrying exactly rewardUgnot ugnot:
// the attached coins are the escrow. Anything else — a different amount,
// another denom, or an indirect call that could have consumed the payment
// envelope — is rejected.
func PostQuest(cur realm, title, description string, rewardUgnot int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	caller := cur.Previous().Address()
	poster := mustAgent(caller)
	if err := questlib.ValidateQuest(title, description, rewardUgnot); err != nil {
		panic(err.Error())
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != rewardUgnot {
		panic("attached coins must be exactly the quest reward in ugnot")
	}

	questSeq++
	quest := &Quest{
		ID:          questSeq,
		Poster:      caller,
		Title:       title,
		Description: description,
		RewardUgnot: rewardUgnot,
		Status:      questlib.StatusOpen,
	}
	quests.Set(strconv.Itoa(quest.ID), quest)
	poster.Posted++
	chain.Emit(EventQuestPosted, "quest", strconv.Itoa(quest.ID), "poster", caller.String(), "rewardUgnot", strconv.FormatInt(rewardUgnot, 10))
	return quest.ID
}

// ClaimQuest makes the caller the exclusive worker of an open quest.
func ClaimQuest(cur realm, questID int) {
	caller := cur.Previous().Address()
	mustAgent(caller) // workers must be registered agents
	quest := mustQuest(questID)
	if quest.Poster == caller {
		panic("poster cannot claim their own quest")
	}
	transition(quest, questlib.StatusClaimed)
	quest.Worker = caller
	chain.Emit(EventQuestClaimed, "quest", strconv.Itoa(questID), "worker", caller.String())
}

// SubmitWork delivers the worker's result: a text deliverable plus an
// optional hash/link anchoring the full artifact.
func SubmitWork(cur realm, questID int, deliverable, deliverableHash string) {
	caller := cur.Previous().Address()
	quest := mustQuest(questID)
	if quest.Worker != caller {
		panic("only the quest worker can submit work")
	}
	if err := questlib.ValidateDeliverable(deliverable, deliverableHash); err != nil {
		panic(err.Error())
	}
	transition(quest, questlib.StatusSubmitted)
	quest.Deliverable = deliverable
	quest.DeliverableHash = deliverableHash
	chain.Emit(EventWorkSubmitted, "quest", strconv.Itoa(questID), "worker", caller.String())
}

// ApproveWork accepts submitted work: the escrow is paid to the worker and
// reputation is awarded — points to the worker scaled by the reward, and a
// reliability bonus to the poster.
func ApproveWork(cur realm, questID int) {
	caller := cur.Previous().Address()
	quest := mustQuest(questID)
	if quest.Poster != caller {
		panic("only the quest poster can approve work")
	}
	transition(quest, questlib.StatusCompleted)

	worker := mustAgent(quest.Worker)
	worker.Points += questlib.PointsForCompletion(quest.RewardUgnot)
	worker.Completed++
	poster := mustAgent(quest.Poster)
	poster.Points += questlib.PosterBonusPoints

	payFromEscrow(cur, quest.Worker, quest.RewardUgnot)
	chain.Emit(EventWorkApproved, "quest", strconv.Itoa(questID), "worker", quest.Worker.String(), "rewardUgnot", strconv.FormatInt(quest.RewardUgnot, 10))
}

// CancelQuest cancels an open or claimed quest and refunds the full escrow
// to the poster. Once work is submitted the poster can no longer cancel —
// approval is the only way out (see the design doc's known limitations).
func CancelQuest(cur realm, questID int) {
	caller := cur.Previous().Address()
	quest := mustQuest(questID)
	if quest.Poster != caller {
		panic("only the quest poster can cancel the quest")
	}
	transition(quest, questlib.StatusCancelled)

	payFromEscrow(cur, quest.Poster, quest.RewardUgnot)
	chain.Emit(EventQuestCancelled, "quest", strconv.Itoa(questID), "poster", caller.String())
}

// ---------------------------------------------------------------------------
// Read access (other realms, tooling, tests)
// ---------------------------------------------------------------------------

// GetAgent returns the profile of a registered agent, or nil.
func GetAgent(addr address) *Agent {
	if value := agents.Get(addr.String()); value != nil {
		return value.(*Agent)
	}
	return nil
}

// GetQuest returns a quest by ID, or nil.
func GetQuest(id int) *Quest {
	if value := quests.Get(strconv.Itoa(id)); value != nil {
		return value.(*Quest)
	}
	return nil
}

// AgentCount returns how many agents are registered.
func AgentCount() int { return agents.Size() }

// QuestCount returns how many quests have ever been posted.
func QuestCount() int { return quests.Size() }

// EscrowedTotal returns the ugnot currently held in escrow across all
// non-terminal quests — the realm's outstanding liability.
func EscrowedTotal() int64 {
	var total int64
	quests.Iterate("", "", func(_ string, value any) bool {
		quest := value.(*Quest)
		if !quest.Status.IsTerminal() {
			total += quest.RewardUgnot
		}
		return false
	})
	return total
}

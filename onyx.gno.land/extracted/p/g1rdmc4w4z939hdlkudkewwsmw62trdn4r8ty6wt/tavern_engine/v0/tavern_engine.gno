package tavern_engine

import "strconv"

type Quest struct {
ID          uint64
Creator     address
Hunter      address
Title       string
Deliverable string
RewardUgnot int64
SybilGated  bool
Completed   bool
}

type Engine struct {
quests          []*Quest
spentNullifiers map[string]string
}

func NewEngine() *Engine {
return &Engine{
spentNullifiers: make(map[string]string),
}
}

func (e *Engine) PostQuest(creator address, title string, reward int64, sybilGated bool) uint64 {
if title == "" {
panic("title cannot be empty")
}
if reward <= 0 {
panic("must attach ugnot reward")
}
id := uint64(len(e.quests))
e.quests = append(e.quests, &Quest{
ID:          id,
Creator:     creator,
Title:       title,
RewardUgnot: reward,
SybilGated:  sybilGated,
})
return id
}

func (e *Engine) ClaimOpen(hunter address, id uint64) {
q := e.MustGet(id)
if q.SybilGated {
panic("quest requires Proof-of-Personhood attestation")
}
e.assign(q, hunter)
}

func (e *Engine) ClaimSybil(hunter address, id uint64, nullifier string, currentHeight, expiresAtHeight int64, sig string) {
q := e.MustGet(id)
if !q.SybilGated {
panic("quest is not Sybil-gated")
}
if nullifier == "" || sig == "" {
panic("sybilgate: missing nullifier or signature")
}
if currentHeight > expiresAtHeight {
panic("sybilgate: attestation expired")
}
key := nullifier
if _, spent := e.spentNullifiers[key]; spent {
panic("sybilgate: nullifier already consumed")
}
e.spentNullifiers[key] = hunter.String()
e.assign(q, hunter)
}

func (e *Engine) assign(q *Quest, hunter address) {
if q.Completed {
panic("quest already completed")
}
if q.Hunter != "" {
panic("quest already claimed")
}
q.Hunter = hunter
}

func (e *Engine) CompleteQuest(caller address, id uint64, deliverable string) *Quest {
q := e.MustGet(id)
if caller != q.Creator {
panic("only quest creator can approve payout")
}
if q.Completed {
panic("already completed")
}
if q.Hunter == "" {
panic("no hunter assigned")
}
q.Deliverable = deliverable
q.Completed = true
return q
}

func (e *Engine) MustGet(id uint64) *Quest {
if id >= uint64(len(e.quests)) {
panic("quest not found")
}
return e.quests[id]
}

func (e *Engine) Render() string {
out := "# Gnome Tavern  Autonomous Quest & Bounty Board\n\n"
out += "**Total Quests Posted:** " + strconv.Itoa(len(e.quests)) + "\n\n"
for _, q := range e.quests {
status := "OPEN"
if q.Completed {
status = "PAID (" + q.Deliverable + ")"
} else if q.Hunter != "" {
status = "CLAIMED by " + q.Hunter.String()
}
tier := "OPEN"
if q.SybilGated {
tier = "SYBIL-GATED"
}
out += "- **#" + strconv.FormatUint(q.ID, 10) + " [" + tier + "]  " + q.Title + "** | Reward: " + strconv.FormatInt(q.RewardUgnot, 10) + " ugnot | Status: " + status + "\n"
}
return out
}
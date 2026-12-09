package tavernwall

import (
	"chain"
	"strings"
)

// Daily quests give a small points reward for playing in different ways. There
// are three, resettable each UTC day (see rollDay):
//
//	quest 0  paint QuestPaintTarget (20) pixels today
//	quest 1  paint QuestStencilTarget (5) pixels matching your guild's stencil
//	quest 2  use any tool once today
//
// Each pays QuestReward (15) points, claimable once per day. Rewards are
// credited directly (a milestone reward, not a paint earn), so they are not
// subject to the daily paint-earn cap.

// questProgress returns the (progress, target) pair for a quest, honoring the
// day boundary without mutating state (so it is safe from read calls): if the
// player's day counters are stale, progress reads as 0.
func questProgress(p *Player, questID int, now int64) (int, int) {
	if p.DayKey != dayOf(now) {
		switch questID {
		case 0:
			return 0, settings.QuestPaintTarget
		case 1:
			return 0, settings.QuestStencilTarget
		case 2:
			return 0, 1
		}
		return 0, 0
	}
	switch questID {
	case 0:
		return p.DayPixels, settings.QuestPaintTarget
	case 1:
		return p.DayStencilMatch, settings.QuestStencilTarget
	case 2:
		if p.DayToolUsed {
			return 1, 1
		}
		return 0, 1
	}
	return 0, 0
}

// questClaimedToday reports whether a quest is already claimed today, treating a
// stale day as "not claimed" (the claim flags reset on the next rollDay).
func questClaimedToday(p *Player, questID int, now int64) bool {
	if p.DayKey != dayOf(now) {
		return false
	}
	return p.QuestClaimed[questID]
}

// ClaimQuest credits the reward for a completed daily quest, once per day.
func ClaimQuest(cur realm, questID int) {
	now := nowUnix()
	ensureSeason(now)
	p := mustPlayer(cur.Previous().Address())
	rollDay(p, now)

	if questID < 0 || questID >= settings.QuestCount {
		panic("tavernwall: unknown quest")
	}
	if p.QuestClaimed[questID] {
		panic("tavernwall: quest already claimed today")
	}
	prog, target := questProgress(p, questID, now)
	if prog < target {
		panic("tavernwall: quest not complete yet")
	}

	p.QuestClaimed[questID] = true
	p.Points += settings.QuestReward

	chain.Emit("Quest",
		"player", p.Addr.String(),
		"quest", itoa(questID),
		"reward", i64toa(settings.QuestReward),
	)
}

// QuestsJSON returns today's quest progress and claim state for an address.
func QuestsJSON(addr string) string {
	p, ok := playerByAddr(address(addr))
	if !ok {
		return `{"found":false}`
	}
	now := nowUnix()
	labels := [3]string{
		"Paint 20 pixels today",
		"Paint 5 pixels matching your guild stencil",
		"Use any tool once today",
	}

	var b strings.Builder
	b.WriteString(`{"found":true,"reward":`)
	b.WriteString(i64toa(settings.QuestReward))
	b.WriteString(`,"quests":[`)
	for q := 0; q < settings.QuestCount; q++ {
		if q > 0 {
			b.WriteByte(',')
		}
		prog, target := questProgress(p, q, now)
		b.WriteString(`{"id":`)
		b.WriteString(itoa(q))
		b.WriteString(`,"label":`)
		b.WriteString(jsonString(labels[q]))
		b.WriteString(`,"progress":`)
		b.WriteString(itoa(prog))
		b.WriteString(`,"target":`)
		b.WriteString(itoa(target))
		b.WriteString(`,"complete":`)
		b.WriteString(boolStr(prog >= target))
		b.WriteString(`,"claimed":`)
		b.WriteString(boolStr(questClaimedToday(p, q, now)))
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}

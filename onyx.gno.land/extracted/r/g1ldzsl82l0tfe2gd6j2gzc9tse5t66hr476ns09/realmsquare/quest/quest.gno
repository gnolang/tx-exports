// Package quest runs the daily GM check-in and the quest board of
// Realm Square, an unofficial Korean fan community for gno.land.
//
// CheckIn is meant to be the easiest repeatable on-chain action for a
// newcomer: once per day (Korea time), with a streak counter.
package quest

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/r/g1ldzsl82l0tfe2gd6j2gzc9tse5t66hr476ns09/realmsquare/members"
)

const kstOffset = 9 * 3600

type Streak struct {
	Addr    address
	LastDay int64 // days since epoch, Korea time
	Current int
	Best    int
	Total   int
	Days    *avl.Tree // dayKey -> true, every day checked in
}

type Quest struct {
	ID      string
	TitleKo string
	TitleEn string
	Active  bool
	Claims  *avl.Tree // address -> "pending" | "done"
}

var (
	streaks  = avl.NewTree() // address -> *Streak
	dayCount = avl.NewTree() // day -> int
	quests   = avl.NewTree() // id -> *Quest
	admins   = avl.NewTree()
)

func init() {
	admins.Set(unsafe.OriginCaller().String(), true)
}

// Today returns the current day number in Korea time (UTC+9).
func Today() int64 { return (time.Now().Unix() + kstOffset) / 86400 }

// CheckIn records today's GM for the caller and returns the current streak.
func CheckIn(cur realm) int {
	caller := cur.Previous().Address()
	assertMember(caller)
	today := Today()
	s := findStreak(caller)
	if s == nil {
		s = &Streak{Addr: caller, LastDay: -1, Days: avl.NewTree()}
		streaks.Set(caller.String(), s)
	}
	if s.LastDay == today {
		panic("already checked in today / 오늘은 이미 출석했습니다")
	}
	if s.LastDay == today-1 {
		s.Current++
	} else {
		s.Current = 1
	}
	if s.Current > s.Best {
		s.Best = s.Current
	}
	s.Total++
	s.LastDay = today
	key := dayKey(today)
	s.Days.Set(key, true)
	n := 0
	if v := dayCount.Get(key); v != nil {
		n = v.(int)
	}
	dayCount.Set(key, n+1)
	chain.Emit("CheckIn", "addr", caller.String(), "streak", strconv.Itoa(s.Current))
	return s.Current
}

// StreakOf returns current streak, best streak and total check-ins.
func StreakOf(addr address) (int, int, int) {
	s := findStreak(addr)
	if s == nil {
		return 0, 0, 0
	}
	cur := s.Current
	if s.LastDay < Today()-1 {
		cur = 0 // streak broken
	}
	return cur, s.Best, s.Total
}

// CheckInsBetween counts the caller's check-in days in [fromDay, toDay]
// (Korea-time day numbers). Contests use it as a verifiable activity score.
func CheckInsBetween(addr address, fromDay, toDay int64) int {
	s := findStreak(addr)
	if s == nil || toDay < fromDay {
		return 0
	}
	n := 0
	s.Days.Iterate(dayKey(fromDay), dayKey(toDay+1), func(_ string, _ any) bool {
		n++
		return false
	})
	return n
}

// DayOf converts a unix time to a Korea-time day number.
func DayOf(unix int64) int64 { return (unix + kstOffset) / 86400 }

func CountOn(day int64) int {
	if v := dayCount.Get(dayKey(day)); v != nil {
		return v.(int)
	}
	return 0
}

// --- quest board ---

// AddQuest (admin) creates or re-activates a quest.
func AddQuest(cur realm, id, titleKo, titleEn string) {
	assertAdmin(cur.Previous().Address())
	assertID(id)
	if v := quests.Get(id); v != nil {
		q := v.(*Quest)
		q.TitleKo, q.TitleEn, q.Active = titleKo, titleEn, true
		return
	}
	quests.Set(id, &Quest{ID: id, TitleKo: clean(titleKo), TitleEn: clean(titleEn), Active: true, Claims: avl.NewTree()})
}

func CloseQuest(cur realm, id string) {
	assertAdmin(cur.Previous().Address())
	mustQuest(id).Active = false
}

// Claim marks a quest as done by the caller; an admin confirms it.
func Claim(cur realm, id string) {
	caller := cur.Previous().Address()
	assertMember(caller)
	q := mustQuest(id)
	if !q.Active {
		panic("quest closed / 종료된 퀘스트입니다")
	}
	if q.Claims.Has(caller.String()) {
		panic("already claimed / 이미 신청했습니다")
	}
	q.Claims.Set(caller.String(), "pending")
	chain.Emit("QuestClaimed", "addr", caller.String(), "quest", id)
}

// Confirm (admin) approves a claim after checking it off-chain or on-chain.
func Confirm(cur realm, id string, addr address) {
	assertAdmin(cur.Previous().Address())
	q := mustQuest(id)
	if !q.Claims.Has(addr.String()) {
		panic("no claim / 신청 내역이 없습니다")
	}
	q.Claims.Set(addr.String(), "done")
	chain.Emit("QuestConfirmed", "addr", addr.String(), "quest", id)
}

func QuestStatus(id string, addr address) string {
	v := quests.Get(id)
	if v == nil {
		return ""
	}
	s := v.(*Quest).Claims.Get(addr.String())
	if s == nil {
		return ""
	}
	return s.(string)
}

// --- admin ---

func AddAdmin(cur realm, addr address) {
	assertAdmin(cur.Previous().Address())
	admins.Set(addr.String(), true)
}

func RemoveAdmin(cur realm, addr address) {
	caller := cur.Previous().Address()
	assertAdmin(caller)
	if addr == caller {
		panic("cannot remove yourself")
	}
	admins.Remove(addr.String())
}

// --- render ---

func Render(path string) string {
	if strings.HasPrefix(path, "u/") {
		addr := address(strings.TrimPrefix(path, "u/"))
		c, b, t := StreakOf(addr)
		return header("출석 / Check-in") + ufmt.Sprintf("`%s`\n\n- 연속 출석 / Streak: %d\n- 최고 기록 / Best: %d\n- 누적 출석 / Total: %d\n", addr.String(), c, b, t)
	}
	today := Today()
	out := header("출석·퀘스트 / Check-in & Quests")
	out += ufmt.Sprintf("**오늘 출석 / Checked in today:** %d (KST)\n\n", CountOn(today))
	out += "### 연속 출석 랭킹 / Streak ranking\n\n"
	top := topStreaks(10)
	if len(top) == 0 {
		out += "아직 출석 기록이 없습니다. / No check-ins yet.\n\n"
	}
	for i, s := range top {
		c, _, _ := StreakOf(s.Addr)
		name := members.Nickname(s.Addr)
		out += ufmt.Sprintf("%d. %s%s · %d일 연속 / %d days\n", i+1, medal(i), name, c, c)
	}
	out += "\n### 퀘스트 / Quests\n\n"
	if quests.Size() == 0 {
		out += "등록된 퀘스트가 없습니다. / No quests yet.\n"
	}
	quests.Iterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		state := "진행 중 / open"
		if !q.Active {
			state = "종료 / closed"
		}
		done := 0
		q.Claims.Iterate("", "", func(_ string, s any) bool {
			if s.(string) == "done" {
				done++
			}
			return false
		})
		out += ufmt.Sprintf("- **%s** / %s (`%s`) · %s · 완료 %d명 / %d done\n", q.TitleKo, q.TitleEn, q.ID, state, done, done)
		return false
	})
	return out
}

func topStreaks(n int) []*Streak {
	today := Today()
	var list []*Streak
	streaks.Iterate("", "", func(_ string, v any) bool {
		s := v.(*Streak)
		if s.LastDay >= today-1 {
			list = append(list, s)
		}
		return false
	})
	// simple selection sort; lists are small
	for i := 0; i < len(list) && i < n; i++ {
		best := i
		for j := i + 1; j < len(list); j++ {
			if list[j].Current > list[best].Current {
				best = j
			}
		}
		list[i], list[best] = list[best], list[i]
	}
	if len(list) > n {
		list = list[:n]
	}
	return list
}

func header(title string) string {
	return "# Realm Square (렐름 스퀘어) · " + title + "\n\n> 비공식 팬 커뮤니티 · 투자 조언이 아니며 모든 판단은 본인 책임입니다.\n> Unofficial fan community · Not investment advice.\n\n"
}

func medal(i int) string {
	switch i {
	case 0:
		return "🥇 "
	case 1:
		return "🥈 "
	case 2:
		return "🥉 "
	}
	return ""
}

// --- helpers ---

func findStreak(addr address) *Streak {
	v := streaks.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Streak)
}

func mustQuest(id string) *Quest {
	v := quests.Get(id)
	if v == nil {
		panic("unknown quest / 없는 퀘스트입니다")
	}
	return v.(*Quest)
}

func assertMember(addr address) {
	if !members.IsMember(addr) {
		panic("register first / 먼저 회원 등록을 해 주세요")
	}
}

func assertAdmin(addr address) {
	if !admins.Has(addr.String()) {
		panic("admin only / 관리자만 할 수 있습니다")
	}
}

func assertID(id string) {
	if len(id) < 2 || len(id) > 32 {
		panic("invalid id")
	}
	for _, c := range id {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			panic("invalid id")
		}
	}
}

func clean(s string) string {
	s = strings.TrimSpace(s)
	for _, c := range []string{"\n", "\r", "[", "]", "(", ")", "<", ">", "`", "|"} {
		s = strings.ReplaceAll(s, c, " ")
	}
	if len([]rune(s)) > 80 {
		s = string([]rune(s)[:80])
	}
	return s
}

func dayKey(d int64) string {
	s := strconv.FormatInt(d, 10)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

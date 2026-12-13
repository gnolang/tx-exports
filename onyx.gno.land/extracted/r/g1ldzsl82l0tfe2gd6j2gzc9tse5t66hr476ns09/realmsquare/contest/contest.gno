// Package contest records Realm Square's on-chain activity contests.
//
// Who joined, who was excluded and the final ranking are all stored here,
// so anyone can check a contest result without trusting the website.
// Scores are computed off-chain by the website from the public indexer
// (active days, distinct realms used, capped net swap volume) and the
// final ranking is published by an admin with PublishResult.
package contest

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

const (
	StatusReady  = "ready"  // 준비: 참가 신청 가능
	StatusLive   = "live"   // 진행 중
	StatusPaused = "paused" // 보류
	StatusEnded  = "ended"  // 종료: 집계 중
	StatusFinal  = "final"  // 결과 확정 (변경 불가)

	defaultReward = "보상 미정 / Reward TBD"
	maxResults    = 100
)

type Result struct {
	Rank  int
	Addr  address
	Score string
}

type Contest struct {
	ID           int
	Title        string
	ScoreRule    string
	RewardNote   string
	StartsAt     int64 // unix seconds
	EndsAt       int64
	Status       string
	Participants *avl.Tree // address -> joined unix time
	Excluded     *avl.Tree // address -> reason
	Results      []Result
	FinalizedAt  int64
}

var (
	contests = avl.NewTree() // zero-padded id -> *Contest
	admins   = avl.NewTree()
)

func init() {
	admins.Set(unsafe.OriginCaller().String(), true)
}

// --- admin ---

// Create (admin) makes a new contest in the "ready" state and returns its id.
func Create(cur realm, title, scoreRule string, startsAt, endsAt int64) int {
	assertAdmin(cur.Previous().Address())
	title = clean(title, 60)
	if title == "" {
		panic("title required")
	}
	if endsAt <= startsAt {
		panic("end must be after start / 종료 시각이 시작 시각보다 뒤여야 합니다")
	}
	c := &Contest{
		ID:           contests.Size() + 1,
		Title:        title,
		ScoreRule:    clean(scoreRule, 200),
		RewardNote:   defaultReward,
		StartsAt:     startsAt,
		EndsAt:       endsAt,
		Status:       StatusReady,
		Participants: avl.NewTree(),
		Excluded:     avl.NewTree(),
	}
	contests.Set(key(c.ID), c)
	chain.Emit("ContestCreated", "id", strconv.Itoa(c.ID))
	return c.ID
}

// SetStatus (admin) moves a contest between ready / live / paused / ended.
// "final" can only be reached through PublishResult.
func SetStatus(cur realm, id int, status string) {
	assertAdmin(cur.Previous().Address())
	c := mustGet(id)
	if c.Status == StatusFinal {
		panic("result already final / 결과가 확정된 대회입니다")
	}
	switch status {
	case StatusReady, StatusLive, StatusPaused, StatusEnded:
	default:
		panic("invalid status")
	}
	c.Status = status
	chain.Emit("ContestStatus", "id", strconv.Itoa(id), "status", status)
}

// SetReward (admin) sets the reward description shown to everyone.
func SetReward(cur realm, id int, note string) {
	assertAdmin(cur.Previous().Address())
	c := mustGet(id)
	if c.Status == StatusFinal {
		panic("result already final / 결과가 확정된 대회입니다")
	}
	note = clean(note, 120)
	if note == "" {
		note = defaultReward
	}
	c.RewardNote = note
}

// Exclude (admin) removes a participant from the ranking, with a public reason.
func Exclude(cur realm, id int, addr address, reason string) {
	assertAdmin(cur.Previous().Address())
	c := mustGet(id)
	if c.Status == StatusFinal {
		panic("result already final / 결과가 확정된 대회입니다")
	}
	if !c.Participants.Has(addr.String()) {
		panic("not a participant / 참가자가 아닙니다")
	}
	reason = clean(reason, 80)
	if reason == "" {
		reason = "규칙 위반 / rule violation"
	}
	c.Excluded.Set(addr.String(), reason)
	chain.Emit("ContestExcluded", "id", strconv.Itoa(id), "addr", addr.String())
}

// PublishResult (admin) writes the final ranking and locks the contest.
// ranking is "addr:score,addr:score,..." in rank order (1st first).
func PublishResult(cur realm, id int, ranking string) {
	assertAdmin(cur.Previous().Address())
	c := mustGet(id)
	if c.Status != StatusEnded {
		panic("end the contest first / 대회를 먼저 종료해 주세요")
	}
	parts := strings.Split(strings.TrimSpace(ranking), ",")
	if len(parts) == 0 || len(parts) > maxResults || parts[0] == "" {
		panic("ranking must have 1-100 entries")
	}
	seen := map[string]bool{}
	results := []Result{}
	for i, p := range parts {
		kv := strings.Split(strings.TrimSpace(p), ":")
		if len(kv) != 2 {
			panic("bad entry: " + p)
		}
		a, score := kv[0], kv[1]
		if seen[a] {
			panic("duplicate address: " + a)
		}
		seen[a] = true
		if !c.Participants.Has(a) {
			panic("not a participant: " + a)
		}
		if c.Excluded.Has(a) {
			panic("excluded participant: " + a)
		}
		assertScore(score)
		results = append(results, Result{Rank: i + 1, Addr: address(a), Score: score})
	}
	c.Results = results
	c.Status = StatusFinal
	c.FinalizedAt = time.Now().Unix()
	chain.Emit("ContestFinal", "id", strconv.Itoa(id), "winners", strconv.Itoa(len(results)))
}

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

// --- participants ---

// Join registers the caller (a Realm Square member) in a contest.
func Join(cur realm, id int) {
	caller := cur.Previous().Address()
	if !members.IsMember(caller) {
		panic("register first / 먼저 회원 등록을 해 주세요")
	}
	c := mustGet(id)
	if reason := closedReason(c); reason != "" {
		panic(reason)
	}
	if c.Excluded.Has(caller.String()) {
		panic("excluded / 제외된 참가자입니다")
	}
	if c.Participants.Has(caller.String()) {
		panic("already joined / 이미 참가했습니다")
	}
	c.Participants.Set(caller.String(), time.Now().Unix())
	chain.Emit("ContestJoined", "id", strconv.Itoa(id), "addr", caller.String())
}

// Leave withdraws the caller while the contest is still open.
func Leave(cur realm, id int) {
	caller := cur.Previous().Address()
	c := mustGet(id)
	if c.Status != StatusReady && c.Status != StatusLive {
		panic("cannot leave now / 지금은 참가 취소를 할 수 없습니다")
	}
	if c.Excluded.Has(caller.String()) {
		panic("excluded / 제외된 참가자입니다")
	}
	if _, removed := c.Participants.Remove(caller.String()); !removed {
		panic("not a participant / 참가자가 아닙니다")
	}
	chain.Emit("ContestLeft", "id", strconv.Itoa(id), "addr", caller.String())
}

// --- read helpers for the website ---

func Count() int { return contests.Size() }

func StatusOf(id int) string { return mustGet(id).Status }

func IsParticipant(id int, addr address) bool {
	c := mustGet(id)
	return c.Participants.Has(addr.String()) && !c.Excluded.Has(addr.String())
}

// ParticipantsPage returns comma-separated participant addresses.
func ParticipantsPage(id, offset, limit int) string {
	c := mustGet(id)
	if limit <= 0 || limit > 200 {
		limit = 200
	}
	out := []string{}
	c.Participants.IterateByOffset(offset, limit, func(k string, _ any) bool {
		out = append(out, k)
		return false
	})
	return strings.Join(out, ",")
}

// --- render ---

func Render(path string) string {
	if strings.HasPrefix(path, "c/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "c/"))
		if err != nil || contests.Get(key(id)) == nil {
			return header("대회 / Contest") + "없는 대회입니다. / Contest not found.\n"
		}
		return renderContest(mustGet(id))
	}
	out := header("대회 / Contests")
	if contests.Size() == 0 {
		return out + "아직 대회가 없습니다. / No contests yet.\n"
	}
	out += "| # | 대회 / Contest | 상태 / Status | 참가 / Joined | 기간 (KST) |\n|---|---|---|---|---|\n"
	contests.ReverseIterate("", "", func(_ string, v any) bool {
		c := v.(*Contest)
		out += ufmt.Sprintf("| %d | [%s](:c/%d) | %s | %d | %s ~ %s |\n", c.ID, c.Title, c.ID, statusLabel(c.Status), active(c), kst(c.StartsAt), kst(c.EndsAt))
		return false
	})
	return out
}

func renderContest(c *Contest) string {
	out := header("대회 / Contest")
	out += ufmt.Sprintf("## #%d %s\n\n", c.ID, c.Title)
	out += ufmt.Sprintf("- 상태 / Status: **%s**\n", statusLabel(c.Status))
	out += ufmt.Sprintf("- 기간 / Period (KST): %s ~ %s\n", kst(c.StartsAt), kst(c.EndsAt))
	out += ufmt.Sprintf("- 점수 기준 / Scoring: %s\n", c.ScoreRule)
	out += ufmt.Sprintf("- 커뮤니티 이벤트 보상 / Community reward: %s\n", c.RewardNote)
	out += ufmt.Sprintf("- 참가자 / Participants: %d (제외 / excluded %d)\n\n", active(c), c.Excluded.Size())
	if c.Status == StatusFinal {
		out += "### 확정 결과 / Final result\n\n| 순위 / Rank | 참가자 / Player | 점수 / Score |\n|---|---|---|\n"
		for _, r := range c.Results {
			out += ufmt.Sprintf("| %s%d | %s | %s |\n", medal(r.Rank), r.Rank, name(r.Addr), r.Score)
		}
		out += ufmt.Sprintf("\n확정 시각 / Finalized: %s (KST)\n", kstTime(c.FinalizedAt))
		return out
	}
	out += "### 참가자 / Participants\n\n"
	n := 0
	c.Participants.Iterate("", "", func(k string, _ any) bool {
		if c.Excluded.Has(k) {
			return false
		}
		out += "- " + name(address(k)) + "\n"
		n++
		return n >= 50
	})
	if n == 0 {
		out += "아직 참가자가 없습니다. / No participants yet.\n"
	}
	return out
}

func header(title string) string {
	return "# Realm Square (렐름 스퀘어) · " + title + "\n\n> 비공식 팬 커뮤니티 · 투자 조언이 아니며 모든 판단은 본인 책임입니다.\n> Unofficial fan community · Not investment advice.\n\n"
}

func statusLabel(s string) string {
	switch s {
	case StatusReady:
		return "준비 / Ready"
	case StatusLive:
		return "진행 중 / Live"
	case StatusPaused:
		return "보류 / Paused"
	case StatusEnded:
		return "종료·집계 중 / Ended"
	case StatusFinal:
		return "결과 확정 / Final"
	}
	return s
}

func medal(rank int) string {
	switch rank {
	case 1:
		return "🥇 "
	case 2:
		return "🥈 "
	case 3:
		return "🥉 "
	}
	return ""
}

func name(a address) string {
	n := members.Nickname(a)
	s := a.String()
	short := s
	if len(s) > 12 {
		short = s[:8] + "…" + s[len(s)-4:]
	}
	if n == "" {
		return "`" + short + "`"
	}
	return n + " `" + short + "`"
}

func active(c *Contest) int {
	n := 0
	c.Participants.Iterate("", "", func(k string, _ any) bool {
		if !c.Excluded.Has(k) {
			n++
		}
		return false
	})
	return n
}

// --- helpers ---

func closedReason(c *Contest) string {
	switch c.Status {
	case StatusPaused:
		return "contest paused / 대회가 보류 중입니다"
	case StatusEnded, StatusFinal:
		return "contest ended / 종료된 대회입니다"
	}
	if time.Now().Unix() >= c.EndsAt {
		return "contest ended / 종료된 대회입니다"
	}
	return ""
}

func mustGet(id int) *Contest {
	v := contests.Get(key(id))
	if v == nil {
		panic("unknown contest / 없는 대회입니다")
	}
	return v.(*Contest)
}

func assertAdmin(addr address) {
	if !admins.Has(addr.String()) {
		panic("admin only / 관리자만 할 수 있습니다")
	}
}

func assertScore(s string) {
	if len(s) == 0 || len(s) > 24 {
		panic("bad score: " + s)
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c == '.') {
			panic("bad score: " + s)
		}
	}
}

func clean(s string, max int) string {
	s = strings.TrimSpace(s)
	for _, c := range []string{"\n", "\r", "[", "]", "(", ")", "<", ">", "`", "|"} {
		s = strings.ReplaceAll(s, c, " ")
	}
	if len([]rune(s)) > max {
		s = string([]rune(s)[:max])
	}
	return s
}

func kst(unix int64) string { return time.Unix(unix+9*3600, 0).UTC().Format("2006-01-02") }

func kstTime(unix int64) string { return time.Unix(unix+9*3600, 0).UTC().Format("2006-01-02 15:04") }

func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}

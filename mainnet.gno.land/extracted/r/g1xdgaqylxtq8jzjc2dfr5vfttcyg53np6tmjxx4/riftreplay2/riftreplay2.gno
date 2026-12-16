// Package riftreplay2: Rift Runner "Ranked Rift" board with replays (v2: boss-time floor, network-neutral text).
//
// Every ranked run is played on the same day seed for everyone, with a fixed
// 60-tick simulation. The client records the inputs, and SubmitRanked stores the
// full replay next to the score. Anyone can load the replay and run the same
// simulation again to reproduce the score (the game has a "Check" button).
//
// What this realm itself enforces:
//   - the day must be today or yesterday by chain time, and the replay must carry
//     the seed this realm derives for that day (no hand-picked seeds)
//   - the run must have been opened on-chain (StartRun) and the claimed time must
//     fit the real chain time (+30 s slack); kills must fit a maximum kill rate
//   - one best run per address per day; the replay of that run is kept and public
//   - a boss clear time must be 13:00 (780 s) or later, when the boss first appears
//
// The replay itself is re-simulated in the browser, not in this realm.
//
// This realm pays no prizes.
package riftreplay2

import (
	"chain/runtime"
	"errors"
	"strconv"
	"strings"
	"time"
)

const (
	MaxPerDay  = 2000
	MaxName    = 16
	MaxTime    = int64(3600)
	MaxKills   = int64(200_000)
	MaxPts     = int64(99_999)
	MaxReplay  = 24000
	MinReplay  = 40
	SlackSec   = int64(30)
	MaxRun     = int64(3 * 3600)
	KillRate   = int64(40)
	ReplayKind = "rift-runner/"
	BossMin    = int64(780) // when the boss first appears (BOSS_T in the game)
)

var (
	ErrNoRun    = errors.New("no open run: call StartRun first")
	ErrExpired  = errors.New("run expired")
	ErrTooLong  = errors.New("claimed time is longer than the real run")
	ErrTooMany  = errors.New("kills too high for the time")
	ErrRange    = errors.New("value out of range")
	ErrName     = errors.New("bad name")
	ErrFull     = errors.New("board is full for this day")
	ErrDay      = errors.New("day must be today or yesterday (UTC, chain time)")
	ErrReplay   = errors.New("replay size out of range")
	ErrSeed     = errors.New("replay does not carry this day's seed")
	ErrResult   = errors.New("replay result (res) does not match the submitted score")
	ErrReplayCh = errors.New("replay contains characters that are not allowed")
)

type Entry struct {
	Addr   string
	Name   string
	Day    int64
	Score  int64
	Sec    int64
	Kills  int64
	Boss   int64
	Win    bool
	At     int64
	Replay string
}

var (
	boards  = map[int64]map[string]*Entry{} // day -> addr -> best run
	days    []int64                         // days that have runs, oldest first
	runs    = map[string]int64{}            // addr -> chain time the run was opened
	started = int64(0)
	total   = int64(0)
)

// SeedOf: the seed every player gets on that day (FNV-1a 32-bit of "rift-runner/<day>").
func SeedOf(day int64) int64 {
	h := uint32(2166136261)
	s := ReplayKind + strconv.FormatInt(day, 10)
	for i := 0; i < len(s); i++ {
		h ^= uint32(s[i])
		h *= 16777619
	}
	return int64(h)
}

func dayOf(t time.Time) int64 {
	t = t.UTC()
	return int64(t.Year()*10000 + int(t.Month())*100 + t.Day())
}

func dayOK(day int64, now time.Time) bool {
	return day == dayOf(now) || day == dayOf(now.Add(-24*time.Hour))
}

// Score: boss clear time first (faster is better), then survival time, then kills.
func Score(sec, kills, boss int64) int64 {
	s := int64(0)
	if boss > 0 {
		s = (MaxTime + 1 - boss) * 1_000_000_000
	}
	s += sec * 100_000
	if kills > MaxPts {
		kills = MaxPts
	}
	return s + kills
}

func cleanName(s string) (string, error) {
	s = strings.TrimSpace(s)
	if s == "" {
		s = "Pilot"
	}
	var b strings.Builder
	n := 0
	for _, r := range s {
		if r < 32 || r == '|' || r == '\\' || r == '"' || r == '<' || r == '>' {
			return "", ErrName
		}
		n++
		if n > MaxName {
			return "", ErrName
		}
		b.WriteRune(r)
	}
	return b.String(), nil
}

func checkReplay(day int64, replay string) error {
	if len(replay) < MinReplay || len(replay) > MaxReplay {
		return ErrReplay
	}
	for i := 0; i < len(replay); i++ {
		c := replay[i]
		if c < 32 || c > 126 || c == '<' || c == '>' || c == '\\' {
			return ErrReplayCh
		}
	}
	// 머리말은 맨 앞에서만 읽음: {"v":N,"seed":S,"day":D,  (v2: 문자열 아무 곳에 있기만 하면 되던 v1 검사를 막음)
	if !strings.HasPrefix(replay, "{\"v\":") {
		return ErrSeed
	}
	i := 5
	for i < len(replay) && replay[i] >= '0' && replay[i] <= '9' {
		i++
	}
	if i == 5 || !strings.HasPrefix(replay[i:], ",\"seed\":"+strconv.FormatInt(SeedOf(day), 10)+",\"day\":"+strconv.FormatInt(day, 10)+",") {
		return ErrSeed
	}
	return nil
}

// num: s 에서 key 뒤의 숫자(소수 가능)를 읽음
func num(s, key string) (string, bool) {
	k := strings.Index(s, key)
	if k < 0 {
		return "", false
	}
	j := k + len(key)
	e := j
	for e < len(s) && (s[e] >= '0' && s[e] <= '9' || s[e] == '.' || s[e] == '-') {
		e++
	}
	return s[j:e], e > j
}

// checkResult: 리플레이의 결과 칸("res")이 제출한 점수와 같아야 함. 점수와 리플레이를 한 묶음으로 만들어,
// 브라우저에서 다시 돌린 결과(Check)로 누구나 그 점수를 반박할 수 있게 함.
func checkResult(replay string, sec, kills, boss int64, win bool) error {
	k := strings.Index(replay, "\"res\":{\"win\":")
	if k < 0 {
		return ErrResult
	}
	r := replay[k+len("\"res\":{\"win\":"):]
	if e := strings.IndexByte(r, '}'); e >= 0 {
		r = r[:e]
	}
	w := strings.HasPrefix(r, "true")
	if !w && !strings.HasPrefix(r, "false") {
		return ErrResult
	}
	ts, ok1 := num(r, ",\"t\":")
	ks, ok2 := num(r, ",\"kills\":")
	bs, ok3 := num(r, ",\"boss\":")
	if !ok1 || !ok2 || !ok3 {
		return ErrResult
	}
	t := floorStr(ts)
	b := floorStr(bs)
	if bs != "0" && strings.Contains(bs, ".") && fracHalf(bs) {
		b++ // 게임은 Math.round 로 보스 시각을 냄
	}
	if b > t {
		b = t
	}
	kk, _ := strconv.ParseInt(ks, 10, 64)
	if w != win || t != sec || kk != kills || b != boss {
		return ErrResult
	}
	return nil
}

func floorStr(s string) int64 {
	if d := strings.IndexByte(s, '.'); d >= 0 {
		s = s[:d]
	}
	n, _ := strconv.ParseInt(s, 10, 64)
	return n
}

func fracHalf(s string) bool {
	d := strings.IndexByte(s, '.')
	return d >= 0 && d+1 < len(s) && s[d+1] >= '5'
}

func checkRun(addr string, sec, kills, now int64) error {
	st, ok := runs[addr]
	if !ok {
		return ErrNoRun
	}
	if now-st > MaxRun {
		delete(runs, addr)
		return ErrExpired
	}
	if sec > now-st+SlackSec {
		return ErrTooLong
	}
	if kills > sec*KillRate+100 {
		return ErrTooMany
	}
	delete(runs, addr)
	return nil
}

func submit(addr, name string, day, sec, kills, boss int64, win bool, replay string, now int64) (bool, error) {
	if sec < 0 || sec > MaxTime || kills < 0 || kills > MaxKills || boss < 0 || boss > sec || (boss > 0 && boss < BossMin) {
		return false, ErrRange
	}
	nm, err := cleanName(name)
	if err != nil {
		return false, err
	}
	if err := checkReplay(day, replay); err != nil {
		return false, err
	}
	if err := checkResult(replay, sec, kills, boss, win); err != nil {
		return false, err
	}
	b := boards[day]
	if b == nil {
		b = map[string]*Entry{}
		boards[day] = b
		days = append(days, day)
	}
	sc := Score(sec, kills, boss)
	old := b[addr]
	if old == nil && len(b) >= MaxPerDay {
		return false, ErrFull
	}
	total++
	if old != nil && old.Score >= sc {
		old.Name = nm
		return false, nil
	}
	b[addr] = &Entry{addr, nm, day, sc, sec, kills, boss, win, now, replay}
	return true, nil
}

func before(a, b *Entry) bool {
	if a.Score != b.Score {
		return a.Score > b.Score
	}
	if a.At != b.At {
		return a.At < b.At
	}
	return a.Addr < b.Addr
}

func sorted(day int64) []*Entry {
	b := boards[day]
	out := make([]*Entry, 0, len(b))
	for _, e := range b {
		out = append(out, e)
	}
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && before(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// StartRun: open a ranked run (chain time is recorded).
func StartRun(cur realm) int64 {
	runtime.AssertOriginCall()
	now := time.Now().Unix()
	runs[resolve(direct(cur))] = now
	started++
	return now
}

// SubmitRanked: store the score and its replay. Panics if a rule above is broken.
func SubmitRanked(cur realm, name string, day, sec, kills, boss int64, win bool, replay string) bool {
	runtime.AssertOriginCall()
	addr := resolve(direct(cur))
	nowT := time.Now()
	if !dayOK(day, nowT) {
		panic(ErrDay.Error())
	}
	if err := checkRun(addr, sec, kills, nowT.Unix()); err != nil {
		panic(err.Error())
	}
	ok, err := submit(addr, name, day, sec, kills, boss, win, replay, nowT.Unix())
	if err != nil {
		panic(err.Error())
	}
	return ok
}

func line(rank int, e *Entry) string {
	w := "0"
	if e.Win {
		w = "1"
	}
	return strconv.Itoa(rank) + "|" + e.Addr + "|" + e.Name + "|" + strconv.FormatInt(e.Score, 10) + "|" +
		strconv.FormatInt(e.Sec, 10) + "|" + strconv.FormatInt(e.Kills, 10) + "|" + w + "|" + strconv.FormatInt(e.Boss, 10) + "|" + strconv.Itoa(len(e.Replay))
}

// Top: best n runs of a day, one per line: rank|addr|name|score|sec|kills|win|boss|replayBytes
func Top(day int64, n int) string {
	if n < 1 {
		n = 1
	}
	if n > 50 {
		n = 50
	}
	var b strings.Builder
	for i, e := range sorted(day) {
		if i >= n {
			break
		}
		b.WriteString(line(i+1, e))
		b.WriteString("\n")
	}
	return b.String()
}

// ReplayOf: the stored replay of that address's best run on that day ("" if none).
func ReplayOf(day int64, addr string) string {
	if b := boards[day]; b != nil {
		if e := b[addr]; e != nil {
			return e.Replay
		}
	}
	return ""
}

// Days: days with runs, newest first, as day:count lines.
func Days() string {
	var b strings.Builder
	for i := len(days) - 1; i >= 0 && i >= len(days)-30; i-- {
		b.WriteString(strconv.FormatInt(days[i], 10) + ":" + strconv.Itoa(len(boards[days[i]])) + "\n")
	}
	return b.String()
}

func Today() int64           { return dayOf(time.Now()) }
func RunOf(addr string) int64 { return runs[addr] }
func Started() int64          { return started }
func Submitted() int64        { return total }

func Render(_ string) string {
	d := Today()
	var b strings.Builder
	b.WriteString("# Rift Runner · Ranked Rift\n\n")
	b.WriteString("Same seed for everyone each day (seed " + strconv.FormatInt(SeedOf(d), 10) + " today) · fixed 60-tick simulation · every score is stored with its full replay, so anyone can re-run it and reproduce the result · runs opened on-chain and checked against chain time · boss clear time 13:00 or later · the replay is re-run in the browser (Check button), not in this realm · anyone can Challenge a run, the admin can Void it within 7 days with a public reason · this realm pays no prizes.\n\n")
	b.WriteString("Today " + strconv.FormatInt(d, 10) + "\n\n| # | pilot | boss clear | time | kills | replay |\n|---|---|---|---|---|---|\n")
	for i, e := range sorted(d) {
		if i >= 20 {
			break
		}
		bc := "-"
		if e.Boss > 0 {
			bc = strconv.FormatInt(e.Boss/60, 10) + ":" + pad(e.Boss%60)
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + e.Name + " (" + e.Addr[:8] + "…) | " + bc + " | " +
			strconv.FormatInt(e.Sec/60, 10) + ":" + pad(e.Sec%60) + " | " + strconv.FormatInt(e.Kills, 10) + " | " + strconv.Itoa(len(e.Replay)) + " B |\n")
	}
	return b.String() + renderDisputes(d)
}

func pad(n int64) string {
	if n < 10 {
		return "0" + strconv.FormatInt(n, 10)
	}
	return strconv.FormatInt(n, 10)
}

// Package riftrank: GNOME SURVIVAL 랭킹 v2 (Onyx 테스트넷).
//
// v1(gnomerank)과 달리, 출격할 때 StartRun으로 체인에 "출격 시각"을 남기고
// 끝날 때 Submit하면 체인 시간과 비교해 말이 안 되는 기록을 거절합니다.
//   - 주장한 생존 시간 <= 실제 지난 체인 시간 + 여유 30초
//   - 처치 수 <= 생존 초 x 40 + 100 (최대 처치 속도)
//   - 출격 기록은 1회용, 3시간이 지나면 만료
// 주소마다 최고 기록 1개만 남깁니다. 상금·보상 없음 · 현금 가치 없음.
package riftrank

import (
	"chain/runtime"
	"errors"
	"strconv"
	"strings"
	"time"
)

const (
	MaxPlayers = 3000
	MaxName    = 16
	MaxScore   = int64(10_000_000)
	MaxStage   = 5
	MaxTime    = int64(3600)
	MaxKills   = int64(200_000)
)

const (
	SlackSec = int64(30)
	MaxRun   = int64(3 * 3600)
	KillRate = int64(40)
)

var (
	ErrNoRun    = errors.New("no open run: call StartRun first")
	ErrExpired  = errors.New("run expired")
	ErrTooLong  = errors.New("claimed time is longer than the real run")
	ErrTooMany  = errors.New("kills too high for the time")
	ErrRange = errors.New("value out of range")
	ErrName  = errors.New("bad name")
	ErrFull  = errors.New("board is full")
)

type Entry struct {
	Addr  string
	Name  string
	Score int64
	Stage int
	Sec   int64
	Kills int64
	Win   bool
	At    int64
}

var best = map[string]*Entry{}

// 열린 출격: 주소 -> 체인 기준 시작 시각(초)
var runs = map[string]int64{}
var started = int64(0)

func startRun(addr string, now int64) {
	runs[addr] = now
	started++
}

// 체인 시간으로 기록이 말이 되는지 확인 (통과하면 출격 기록은 닫힘)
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

func cleanName(s string) (string, error) {
	s = strings.TrimSpace(s)
	if s == "" {
		s = "Pilot"
	}
	var b strings.Builder
	n := 0
	for _, r := range s {
		if r < 32 || r == '\t' || r == '|' || r == '\\' || r == '"' || r == '<' || r == '>' {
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

// 점수 공식(게임과 동일): 성계*50000 + 클리어 20000 + 생존초*10 + 처치
func Score(stage int, sec, kills int64, win bool) int64 {
	s := int64(stage)*50000 + sec*10 + kills
	if win {
		s += 20000
	}
	return s
}

func submit(addr, name string, stage int, sec, kills int64, win bool, now int64) (bool, error) {
	if stage < 0 || stage > MaxStage || sec < 0 || sec > MaxTime || kills < 0 || kills > MaxKills {
		return false, ErrRange
	}
	nm, err := cleanName(name)
	if err != nil {
		return false, err
	}
	sc := Score(stage, sec, kills, win)
	if sc > MaxScore {
		return false, ErrRange
	}
	old := best[addr]
	if old == nil && len(best) >= MaxPlayers {
		return false, ErrFull
	}
	if old != nil && old.Score >= sc {
		old.Name = nm
		return false, nil
	}
	best[addr] = &Entry{addr, nm, sc, stage, sec, kills, win, now}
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

func sorted() []*Entry {
	out := make([]*Entry, 0, len(best))
	for _, e := range best {
		out = append(out, e)
	}
	// 삽입 정렬 (점수 높은 순 → 먼저 등록한 순 → 주소순)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && before(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// StartRun: 출격할 때 호출. 체인 시간으로 출격 시각을 남깁니다.
func StartRun(cur realm) int64 {
	runtime.AssertOriginCall()
	now := time.Now().Unix()
	startRun(cur.Previous().Address().String(), now)
	return now
}

// RunOf: 열린 출격의 시작 시각 (없으면 0)
func RunOf(addr string) int64 { return runs[addr] }

func Started() int64 { return started }

// Submit: StartRun 이후의 기록만 받습니다. 체인 시간 검사를 통과하면 등록.
func Submit(cur realm, name string, stage int, sec, kills int64, win bool) bool {
	runtime.AssertOriginCall()
	addr := cur.Previous().Address().String()
	now := time.Now().Unix()
	if err := checkRun(addr, sec, kills, now); err != nil {
		panic(err.Error())
	}
	ok, err := submit(addr, name, stage, sec, kills, win, now)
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
		strconv.Itoa(e.Stage) + "|" + strconv.FormatInt(e.Sec, 10) + "|" + strconv.FormatInt(e.Kills, 10) + "|" + w
}

// Top: 상위 n개, 한 줄에 rank|addr|name|score|stage|sec|kills|win
func Top(n int) string {
	if n < 1 {
		n = 1
	}
	if n > 50 {
		n = 50
	}
	all := sorted()
	var b strings.Builder
	for i, e := range all {
		if i >= n {
			break
		}
		b.WriteString(line(i+1, e))
		b.WriteString("\n")
	}
	return b.String()
}

// RankOf: 내 순위 한 줄(없으면 빈 문자열)
func RankOf(addr string) string {
	for i, e := range sorted() {
		if e.Addr == addr {
			return line(i+1, e)
		}
	}
	return ""
}

func Count() int { return len(best) }

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# GNOME SURVIVAL · Rift Runner leaderboard v2 (Onyx testnet)\n\n")
	b.WriteString("Runs are opened on-chain (StartRun) and checked against chain time on Submit · one best run per address · no prizes, no cash value.\n\n")
	b.WriteString("| # | pilot | score | sector | time | kills |\n|---|---|---|---|---|---|\n")
	for i, e := range sorted() {
		if i >= 20 {
			break
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + e.Name + " (" + e.Addr[:8] + "…) | " + strconv.FormatInt(e.Score, 10) +
			" | " + strconv.Itoa(e.Stage+1) + " | " + strconv.FormatInt(e.Sec/60, 10) + ":" + pad(e.Sec%60) + " | " + strconv.FormatInt(e.Kills, 10) + " |\n")
	}
	return b.String()
}

func pad(n int64) string {
	if n < 10 {
		return "0" + strconv.FormatInt(n, 10)
	}
	return strconv.FormatInt(n, 10)
}

// Package gnomerank: GNOME SURVIVAL 해커톤 데모 랭킹 (Onyx 테스트넷).
//
// 주소마다 가장 높은 기록 1개만 남깁니다. 점수는 게임이 보낸 값(자기 신고)이라
// 데모용 순위표입니다. 상금·보상 없음 · 현금 가치 없음.
package gnomerank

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

var (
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

// Submit: 서명한 지갑 주소의 기록으로 등록. 더 높을 때만 바뀜(이름은 항상 갱신).
func Submit(cur realm, name string, stage int, sec, kills int64, win bool) bool {
	runtime.AssertOriginCall()
	ok, err := submit(cur.Previous().Address().String(), name, stage, sec, kills, win, time.Now().Unix())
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
	b.WriteString("# GNOME SURVIVAL · Rift Runner leaderboard (Onyx testnet demo)\n\n")
	b.WriteString("Self-reported scores · one best run per address · no prizes, no cash value.\n\n")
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

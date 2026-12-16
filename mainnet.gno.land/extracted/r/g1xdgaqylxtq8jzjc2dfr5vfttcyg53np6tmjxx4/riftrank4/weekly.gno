package riftrank4

// 주간 랭킹과 상금 (v4에서 realm 안으로 옮김).
//
//   - 한 주는 일요일 13:00 UTC(한국 22:00)에 끝납니다. 주마다 주소별 최고 기록 1개.
//   - 누구나 FundWeek 로 이번 주(또는 다음 주) 상금을 넣을 수 있습니다. 넣은 돈은 꺼낼 수 없습니다.
//   - 주가 끝나고 DisputeSec(24시간) 동안은 누구나 Challenge 로 수상한 기록을 신고할 수 있고,
//     관리자는 Void 로 그 주 기록을 지울 수 있습니다 (지운 이유는 화면에 남음).
//   - 이의제기 기간이 지나면 누구나 Payout 을 부를 수 있고, 상위 10명에게 정해진 비율로 바로 보냅니다.
//     10명이 안 되면 남은 몫은 지금 진행 중인 주의 상금으로 넘어갑니다.

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"
)

const (
	WeekSec    = int64(7 * 24 * 3600)
	WeekAnchor = int64(3*24*3600 + 13*3600) // 1970-01-04(일) 13:00 UTC: 주 경계
	DisputeSec = int64(24 * 3600)
	MaxReason  = 140
	MaxChall   = 50
)

// 상위 10명 몫 (1만 분의 1): 25% 20% 15% 10% 7.5% 7.5% 5% 5% 2.5% 2.5%
var Shares = []int64{2500, 2000, 1500, 1000, 750, 750, 500, 500, 250, 250}

var (
	ErrWeek     = errors.New("week out of range")
	ErrNoFunds  = errors.New("nothing was sent")
	ErrNotAdmin = errors.New("admin only")
	ErrTooSoon  = errors.New("week or dispute window not over yet")
	ErrPaid     = errors.New("week already paid out")
	ErrNoEntry  = errors.New("no entry for that address in that week")
	ErrReason   = errors.New("reason must be 1-140 characters")
)

var (
	admin     string
	weekBest  = map[int64]map[string]*Entry{} // 주 번호 -> 주소 -> 그 주 최고 기록
	prize     = map[int64]int64{}             // 주 번호 -> 상금 (ugnot)
	paid      = map[int64]string{}            // 주 번호 -> 지급 내역 "addr:ugnot,..."
	voided    = map[int64][]string{}          // 주 번호 -> "addr: reason"
	challs    = map[int64][]string{}          // 주 번호 -> "by -> addr: reason"
	totalPaid = int64(0)
)

func init() { admin = unsafe.OriginCaller().String() }

func weekOf(now int64) int64       { return (now - WeekAnchor) / WeekSec }
func weekEnd(w int64) int64        { return WeekAnchor + (w+1)*WeekSec }
func payoutOpen(w, now int64) bool { return now >= weekEnd(w)+DisputeSec }

// recordWeek: submit 이 받은 기록을 그 주 표에도 넣음 (그 주 최고 기록만)
func recordWeek(e *Entry) {
	w := weekOf(e.At)
	b := weekBest[w]
	if b == nil {
		b = map[string]*Entry{}
		weekBest[w] = b
	}
	if old := b[e.Addr]; old != nil && old.Score >= e.Score {
		return
	}
	b[e.Addr] = e
}

func weekSorted(w int64) []*Entry {
	out := []*Entry{}
	for _, e := range weekBest[w] {
		out = append(out, e)
	}
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && before(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func fundWeek(w, amt, now int64) error {
	if amt <= 0 {
		return ErrNoFunds
	}
	if w < weekOf(now) || w > weekOf(now)+4 {
		return ErrWeek
	}
	prize[w] += amt
	return nil
}

func reason(s string) (string, error) {
	s = strings.TrimSpace(s)
	if s == "" || len(s) > MaxReason || strings.ContainsAny(s, "|\n<>") {
		return "", ErrReason
	}
	return s, nil
}

func challenge(by string, w int64, addr, why string, now int64) error {
	if _, ok := paid[w]; ok {
		return ErrPaid
	}
	if weekBest[w][addr] == nil {
		return ErrNoEntry
	}
	r, err := reason(why)
	if err != nil {
		return err
	}
	if len(challs[w]) >= MaxChall {
		return ErrWeek
	}
	challs[w] = append(challs[w], by+" -> "+addr+": "+r)
	return nil
}

func void(by string, w int64, addr, why string, now int64) error {
	if by != admin {
		return ErrNotAdmin
	}
	if _, ok := paid[w]; ok || payoutOpen(w, now) {
		return ErrPaid // 이의제기 기간이 끝나면 아무도 바꿀 수 없음
	}
	if weekBest[w][addr] == nil {
		return ErrNoEntry
	}
	r, err := reason(why)
	if err != nil {
		return err
	}
	if best[addr] == weekBest[w][addr] {
		delete(best, addr) // 전체 순위표에서도 같은 기록이면 지움
	}
	delete(weekBest[w], addr)
	voided[w] = append(voided[w], addr+": "+r)
	return nil
}

// payout: 보낼 목록을 정하고 장부를 닫음. 실제 송금은 Payout 이 함.
func payout(w, now int64) ([]string, []int64, error) {
	if _, ok := paid[w]; ok {
		return nil, nil, ErrPaid
	}
	if !payoutOpen(w, now) {
		return nil, nil, ErrTooSoon
	}
	pot := prize[w]
	var to []string
	var amt []int64
	sent := int64(0)
	var log strings.Builder
	for i, e := range weekSorted(w) {
		if i >= len(Shares) {
			break
		}
		a := pot * Shares[i] / 10_000
		if a <= 0 {
			continue
		}
		to = append(to, e.Addr)
		amt = append(amt, a)
		sent += a
		log.WriteString(e.Addr + ":" + strconv.FormatInt(a, 10) + ",")
	}
	paid[w] = log.String()
	prize[w] = 0
	if rest := pot - sent; rest > 0 {
		prize[weekOf(now)] += rest // 남은 몫은 진행 중인 주로
	}
	totalPaid += sent
	return to, amt, nil
}

// ---------- 서명이 필요한 호출 ----------

// FundWeek: 함께 보낸 GNOT를 week 주의 상금에 넣음 (0 = 이번 주). 누구나 가능, 되돌릴 수 없음.
func FundWeek(cur realm, week int64) {
	runtime.AssertOriginCall()
	now := time.Now().Unix()
	if week == 0 {
		week = weekOf(now)
	}
	must(fundWeek(week, unsafe.OriginSend().AmountOf("ugnot"), now))
}

// Challenge: week 주의 addr 기록이 수상하면 이유와 함께 신고 (누구나). 화면에 공개됨.
func Challenge(cur realm, week int64, addr, why string) {
	runtime.AssertOriginCall()
	must(challenge(direct(cur), week, addr, why, time.Now().Unix()))
}

// Void: 관리자만, 이의제기 기간이 끝나기 전에만. 그 주 기록을 지우고 이유를 남김.
func Void(cur realm, week int64, addr, why string) {
	runtime.AssertOriginCall()
	must(void(direct(cur), week, addr, why, time.Now().Unix()))
}

// Payout: 주가 끝나고 24시간 뒤 누구나 호출. 상위 10명에게 상금을 보냄.
func Payout(cur realm, week int64) string {
	runtime.AssertOriginCall()
	to, amt, err := payout(week, time.Now().Unix())
	must(err)
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for i := range to {
		bk.SendCoins(cur.Address(), address(to[i]), chain.Coins{{"ugnot", amt[i]}})
	}
	return paid[week]
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// ---------- 조회 ----------

func WeekNow() int64            { return weekOf(time.Now().Unix()) }
func WeekEnd(week int64) int64  { return weekEnd(week) }
func Prize(week int64) int64    { return prize[week] }
func PaidOut(week int64) string { return paid[week] }
func Admin() string             { return admin }

// WeekTop: week 주 상위 n개, 한 줄에 rank|addr|name|score|stage|sec|kills|win|boss|mini
func WeekTop(week int64, n int) string {
	var b strings.Builder
	for i, e := range weekSorted(week) {
		if i >= n || i >= 50 {
			break
		}
		b.WriteString(line(i+1, e) + "\n")
	}
	return b.String()
}

func g3(u int64) string {
	s := strconv.FormatInt(u%1_000_000/1000, 10)
	for len(s) < 3 {
		s = "0" + s
	}
	return strconv.FormatInt(u/1_000_000, 10) + "." + s
}

func renderWeek(now int64) string {
	w := weekOf(now)
	var b strings.Builder
	b.WriteString("## This week (week " + strconv.FormatInt(w, 10) + ")\n\n")
	b.WriteString("Prize: **" + g3(prize[w]) + " GNOT** held by this realm · ends " + time.Unix(weekEnd(w), 0).UTC().Format("2006-01-02 15:04") + " UTC · after a 24 h dispute window anyone can call Payout and the top 10 are paid automatically (25 / 20 / 15 / 10 / 7.5 / 7.5 / 5 / 5 / 2.5 / 2.5 %).\n\n")
	b.WriteString("| # | pilot | boss clear | time | kills+mini |\n|---|---|---|---|---|\n")
	for i, e := range weekSorted(w) {
		if i >= 10 {
			break
		}
		bc := "-"
		if e.Boss > 0 {
			bc = strconv.FormatInt(e.Boss/60, 10) + ":" + pad(e.Boss%60)
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + e.Name + " (" + e.Addr[:8] + "…) | " + bc + " | " + strconv.FormatInt(e.Sec/60, 10) + ":" + pad(e.Sec%60) + " | " + strconv.FormatInt(e.Kills+e.Mini, 10) + " |\n")
	}
	if p := w - 1; len(weekBest[p]) > 0 || prize[p] > 0 || paid[p] != "" {
		b.WriteString("\n### Last week (week " + strconv.FormatInt(p, 10) + ")\n\n")
		switch {
		case paid[p] != "":
			b.WriteString("Paid: " + paid[p] + "\n")
		case payoutOpen(p, now):
			b.WriteString("Dispute window over: anyone can call Payout(" + strconv.FormatInt(p, 10) + ").\n")
		default:
			b.WriteString("Dispute window open until " + time.Unix(weekEnd(p)+DisputeSec, 0).UTC().Format("2006-01-02 15:04") + " UTC: Challenge(week, addr, reason) to report a run.\n")
		}
		for _, c := range challs[p] {
			b.WriteString("- challenge: " + c + "\n")
		}
		for _, v := range voided[p] {
			b.WriteString("- voided by admin: " + v + "\n")
		}
	}
	return b.String()
}

// Package riftreward: GNOME SURVIVAL 플레이 보상 (Onyx 테스트넷 · 테스트 GNOT 전용).
//
// 게임 안의 "G"는 테스트 GNOT를 표시하는 단위입니다. 1 G = 1,000,000 ugnot.
// 보상은 운영자가 미리 넣어 둔 보상 풀에서만 나가고, 세 겹의 한도로 묶여 있습니다.
//   - 주간 전체 할당(WeekPool): 한 주에 모든 지갑에 나가는 합계 상한. 다 쓰이면 그 주에는 더 나오지 않음.
//   - 지갑별 주간 한도(WalletWeek), 한 판 한도(RunCap)
//   - 체인 시간 한도: 출격(StartRun)부터 실제로 흐른 체인 시간 1분당 RatePerMin 까지만 인정
//
// 모은 보상은 MinWithdraw 이상일 때 지갑으로 출금할 수 있습니다.
// 해커톤 데모 · 테스트 GNOT는 현금 가치 없음 · 메인넷 미지원.
package riftreward2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"time"
)

const (
	G           = int64(1_000_000)
	WeekPool    = 20 * G       // 주간 전체 할당
	WalletWeek  = G / 2        // 지갑당 한 주 0.5 G
	RunCap      = G / 10       // 한 판 최대 0.1 G
	RatePerMin  = int64(10000) // 체인 시간 1분당 0.01 G
	MinWithdraw = 1 * G        // 1 G 이상 모이면 출금
	WeekSec     = int64(7 * 24 * 3600)
	SlackSec    = int64(30)
	MaxRun      = int64(3 * 3600)
)

var (
	ErrNoRun    = errors.New("no open run: call StartRun first")
	ErrExpired  = errors.New("run expired")
	ErrTooLong  = errors.New("claimed time is longer than the real run")
	ErrRange    = errors.New("value out of range")
	ErrTooSmall = errors.New("balance below the withdraw minimum")
	ErrNoFunds  = errors.New("nothing was sent")
)

var (
	pool       = int64(0)           // 아직 배정되지 않은 보상 풀
	earned     = map[string]int64{} // 주소 → 모은 보상 (출금 가능)
	runs       = map[string]int64{} // 주소 → 열린 출격의 시작 시각
	week       = int64(0)           // 현재 주 번호
	weekUsed   = int64(0)           // 이번 주에 배정된 합계
	wWeek      = map[string]int64{} // 주소 → 마지막으로 받은 주 번호
	wUsed      = map[string]int64{} // 주소 → 그 주에 받은 합계
	totalPaid  = int64(0)           // 지금까지 출금된 합계
	totalGiven = int64(0)           // 지금까지 배정된 합계
)

func weekOf(now int64) int64 { return now / WeekSec }

func roll(now int64) {
	w := weekOf(now)
	if w != week {
		week = w
		weekUsed = 0
	}
}

func min64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}

func walletLeft(addr string, now int64) int64 {
	if wWeek[addr] != weekOf(now) {
		return WalletWeek
	}
	left := WalletWeek - wUsed[addr]
	if left < 0 {
		return 0
	}
	return left
}

func weekLeft(now int64) int64 {
	if weekOf(now) != week {
		return min64(WeekPool, pool)
	}
	left := WeekPool - weekUsed
	if left < 0 {
		left = 0
	}
	return min64(left, pool)
}

func fund(ugnot int64) error {
	if ugnot <= 0 {
		return ErrNoFunds
	}
	pool += ugnot
	return nil
}

func startRun(addr string, now int64) { runs[addr] = now }

// claim: 한도 안에서 배정된 금액을 돌려줌. 한도가 다 찼으면 0 (오류 아님).
func claim(addr string, sec, want, now int64) (int64, error) {
	if sec < 0 || sec > MaxRun || want < 0 || want > 100*G {
		return 0, ErrRange
	}
	st, ok := runs[addr]
	if !ok {
		return 0, ErrNoRun
	}
	if now-st > MaxRun {
		delete(runs, addr)
		return 0, ErrExpired
	}
	if sec > now-st+SlackSec {
		return 0, ErrTooLong
	}
	delete(runs, addr)
	roll(now)
	amt := min64(want, sec*RatePerMin/60)
	amt = min64(amt, RunCap)
	amt = min64(amt, walletLeft(addr, now))
	amt = min64(amt, weekLeft(now))
	if amt <= 0 {
		return 0, nil
	}
	if wWeek[addr] != week {
		wWeek[addr] = week
		wUsed[addr] = 0
	}
	wUsed[addr] += amt
	weekUsed += amt
	pool -= amt
	earned[addr] += amt
	totalGiven += amt
	return amt, nil
}

func takeAll(addr string) (int64, error) {
	bal := earned[addr]
	if bal < MinWithdraw {
		return 0, ErrTooSmall
	}
	earned[addr] = 0
	totalPaid += bal
	return bal, nil
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// caller: 폰 대리 열쇠면 주인 주소로 해석 (link.gno)
func caller(cur realm) string { return resolve(direct(cur)) }

// ---------- 서명이 필요한 호출 ----------

// Fund: 함께 보낸 테스트 GNOT를 보상 풀에 넣음 (누구나 가능, 되돌릴 수 없음).
func Fund(cur realm) {
	runtime.AssertOriginCall()
	must(fund(unsafe.OriginSend().AmountOf("ugnot")))
}

// StartRun: 출격할 때 호출. 체인 시간으로 출격 시각을 남김.
func StartRun(cur realm) int64 {
	runtime.AssertOriginCall()
	now := time.Now().Unix()
	startRun(caller(cur), now)
	return now
}

// Claim: 판이 끝난 뒤 호출. sec=생존 초, want=게임에서 주운 G(ugnot). 배정된 금액을 돌려줌.
func Claim(cur realm, sec, want int64) int64 {
	runtime.AssertOriginCall()
	amt, err := claim(caller(cur), sec, want, time.Now().Unix())
	must(err)
	return amt
}

// Withdraw: 모은 보상이 MinWithdraw 이상이면 전액을 내 지갑으로 보냄.
func Withdraw(cur realm) int64 {
	runtime.AssertOriginCall()
	who := direct(cur)
	if isPhone(who) {
		panic(ErrPhoneOnly.Error())
	}
	amt, err := takeAll(who)
	must(err)
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), address(who), chain.Coins{{"ugnot", amt}})
	return amt
}

// ---------- 조회 ----------

func EarnedOf(addr string) int64 { return earned[addr] }
func RunOf(addr string) int64    { return runs[addr] }
func Pool() int64                { return pool }
func WeekLeft() int64            { return weekLeft(time.Now().Unix()) }
func WalletLeft(addr string) int64 {
	return walletLeft(addr, time.Now().Unix())
}

// Info: "earned|walletLeft|weekLeft|pool|run" (ugnot, 마지막은 열린 출격 시각)
func Info(addr string) string {
	now := time.Now().Unix()
	f := func(n int64) string { return strconv.FormatInt(n, 10) }
	return f(earned[addr]) + "|" + f(walletLeft(addr, now)) + "|" + f(weekLeft(now)) + "|" + f(pool) + "|" + f(runs[addr])
}

func g3(u int64) string {
	s := strconv.FormatInt(u%G/1000, 10)
	for len(s) < 3 {
		s = "0" + s
	}
	return strconv.FormatInt(u/G, 10) + "." + s
}

func Render(_ string) string {
	now := time.Now().Unix()
	return "# GNOME SURVIVAL · play rewards (Onyx testnet demo)\n\n" +
		"Test GNOT only · no cash value · mainnet not supported. 1 G = 1,000,000 ugnot.\n\n" +
		"- Weekly allocation: " + g3(WeekPool) + " G for all wallets · left this week: " + g3(weekLeft(now)) + " G\n" +
		"- Per wallet: " + g3(WalletWeek) + " G / week · per run: " + g3(RunCap) + " G · " + g3(RatePerMin) + " G per minute of chain time\n" +
		"- Withdraw when you hold " + g3(MinWithdraw) + " G or more\n" +
		"- Reward pool: " + g3(pool) + " G · allocated so far: " + g3(totalGiven) + " G · withdrawn: " + g3(totalPaid) + " G\n"
}

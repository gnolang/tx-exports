package riftreplay2

// 이의제기: 리플레이를 브라우저에서 다시 돌려 점수가 안 맞으면 누구나 Challenge 로 신고.
// 관리자는 그날부터 VoidDays 안에만 Void 로 그 기록을 지울 수 있고, 이유는 화면에 남음.

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strings"
)

const (
	VoidDays  = int64(7)
	MaxReason = 140
	MaxChall  = 100
)

var (
	ErrNotAdmin = errors.New("admin only")
	ErrNoEntry  = errors.New("no run for that address on that day")
	ErrReason   = errors.New("reason must be 1-140 characters")
	ErrLate     = errors.New("too late to void this day")
)

var (
	admin  string
	challs = map[int64][]string{} // 날 -> "by -> addr: reason"
	voided = map[int64][]string{} // 날 -> "addr: reason"
)

func init() { admin = unsafe.OriginCaller().String() }

func reason(s string) (string, error) {
	s = strings.TrimSpace(s)
	if s == "" || len(s) > MaxReason || strings.ContainsAny(s, "|\n<>") {
		return "", ErrReason
	}
	return s, nil
}

func challenge(by string, day int64, addr, why string) error {
	if boards[day][addr] == nil {
		return ErrNoEntry
	}
	r, err := reason(why)
	if err != nil {
		return err
	}
	if len(challs[day]) >= MaxChall {
		return ErrRange
	}
	challs[day] = append(challs[day], by+" -> "+addr+": "+r)
	return nil
}

func void(by string, day int64, addr, why string, today int64) error {
	if by != admin {
		return ErrNotAdmin
	}
	if dayNum(today)-dayNum(day) > VoidDays {
		return ErrLate
	}
	if boards[day][addr] == nil {
		return ErrNoEntry
	}
	r, err := reason(why)
	if err != nil {
		return err
	}
	delete(boards[day], addr)
	voided[day] = append(voided[day], addr+": "+r)
	return nil
}

// dayNum: YYYYMMDD 를 대략적인 날 수로 (VoidDays 비교용, 달마다 31일로 셈: 늦게 막는 쪽으로 넉넉함)
func dayNum(d int64) int64 { return (d/10000)*372 + (d/100%100)*31 + d%100 }

// Challenge: day 날 addr 의 기록을 이유와 함께 신고 (누구나). 화면에 공개됨.
func Challenge(cur realm, day int64, addr, why string) {
	runtime.AssertOriginCall()
	if err := challenge(cur.Previous().Address().String(), day, addr, why); err != nil {
		panic(err.Error())
	}
}

// Void: 관리자만, 그날부터 7일 안에. 기록을 지우고 이유를 남김.
func Void(cur realm, day int64, addr, why string) {
	runtime.AssertOriginCall()
	if err := void(cur.Previous().Address().String(), day, addr, why, Today()); err != nil {
		panic(err.Error())
	}
}

func Challenges(day int64) string { return strings.Join(challs[day], "\n") }
func Voided(day int64) string     { return strings.Join(voided[day], "\n") }
func Admin() string               { return admin }

func renderDisputes(day int64) string {
	var b strings.Builder
	for _, c := range challs[day] {
		b.WriteString("- challenge: " + c + "\n")
	}
	for _, v := range voided[day] {
		b.WriteString("- voided by admin: " + v + "\n")
	}
	if b.Len() == 0 {
		return ""
	}
	return "\n### Disputes today\n\n" + b.String()
}

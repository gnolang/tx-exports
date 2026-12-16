package sealledger2

// v2 지킴이: 하루 상한, 48시간 이의제기, 관리자 무효(이유 공개), 팀 지갑 표시.
// 체인은 전투를 볼 수 없어서 기록은 여전히 게임이 보낸 '주장'이다. 그래서
//   - 한 지갑이 하루에 쓸 수 있는 양을 묶고 (게임 없이 99종을 한꺼번에 선점하는 것을 막음)
//   - 첫 봉인사·첫 격파는 48시간 동안 '확인 중'으로 두고, 그동안 누구나 신고, 관리자는 무효로 할 수 있게 하고
//   - 팀(개발) 지갑은 경쟁에서 빼서 표시만 한다.

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"
)

const (
	MaxSealsDay  = 60 // 한 지갑 하루 봉인 기록
	MaxNewDay    = 15 // 한 지갑 하루 새 종 (경쟁에 들어가는 것)
	MaxClearsDay = 3  // 한 지갑 하루 보스 격파 기록
	ChallengeSec = int64(48 * 3600)
	MaxReason    = 140
	MaxDisputes  = 200
)

var (
	ErrDaily    = errors.New("daily limit reached, try again tomorrow (UTC)")
	ErrNotAdmin = errors.New("admin only")
	ErrReason   = errors.New("reason must be 1-140 characters")
	ErrNoRecord = errors.New("no such record")
	ErrFinal    = errors.New("the 48 hour challenge window is over")
)

var (
	admin    string
	team     = map[string]bool{}  // 팀 지갑
	perDay   = map[string]int{}   // "addr|kind|day" -> 그날 쓴 수
	disputes = []string{}         // 공개 기록: 신고·무효
)

func init() { admin = unsafe.OriginCaller().String() }

func daily(addr string, at int64, kind string, max int) error {
	k := addr + "|" + kind + "|" + strconv.FormatInt(at/86400, 10)
	if perDay[k] >= max {
		return ErrDaily
	}
	perDay[k]++
	return nil
}

func pend(at int64) string {
	if time.Now().Unix() < at+ChallengeSec {
		return " ⏳ pending"
	}
	return ""
}

func reason(s string) (string, error) {
	s = strings.TrimSpace(s)
	if s == "" || len(s) > MaxReason || strings.ContainsAny(s, "|\n<>[]()`") {
		return "", ErrReason
	}
	return s, nil
}

func note(line string) {
	disputes = append(disputes, line)
	if len(disputes) > MaxDisputes {
		disputes = disputes[1:]
	}
}

func challenge(by, target, addr, why string) error {
	r, err := reason(why)
	if err != nil {
		return err
	}
	if _, ok := firstAt[addr+"|"+target]; !ok {
		if _, ok2 := clears[target]; !ok2 || clears[target].addr != addr {
			return ErrNoRecord
		}
	}
	note("challenge by " + by + ": " + target + " / " + addr + ": " + r)
	return nil
}

// void: 관리자만, 기록 뒤 48시간 안에만. 그 주소의 그 종(또는 보스) 기록을 경쟁에서 지움.
func void(by, target, addr, why string, now int64) error {
	if by != admin {
		return ErrNotAdmin
	}
	r, err := reason(why)
	if err != nil {
		return err
	}
	k := addr + "|" + target
	if rec, ok := firstAt[k]; ok {
		if now >= rec.at+ChallengeSec {
			return ErrFinal
		}
		delete(firstAt, k)
		mine[addr] = without(mine[addr], target)
		f := firsts[target]
		out := []record{}
		for _, x := range f {
			if x.addr != addr {
				out = append(out, x)
			}
		}
		if len(out) == 0 {
			delete(firsts, target)
		} else {
			firsts[target] = out // 다음 사람이 첫 봉인사로 올라감
		}
		reRank()
		note("voided by admin: " + target + " / " + addr + ": " + r)
		return nil
	}
	if c, ok := clears[target]; ok && c.addr == addr {
		if now >= c.at+ChallengeSec {
			return ErrFinal
		}
		delete(clears, target)
		bossIDs = without(bossIDs, target)
		note("voided by admin: " + target + " / " + addr + ": " + r)
		return nil
	}
	return ErrNoRecord
}

func without(xs []string, x string) []string {
	out := []string{}
	for _, v := range xs {
		if v != x {
			out = append(out, v)
		}
	}
	return out
}

func reRank() {
	old := top
	top = []string{}
	for _, a := range old {
		if len(mine[a]) > 0 {
			rank(a)
		}
	}
}

func setTeam(by, addr string, on bool) error {
	if by != admin {
		return ErrNotAdmin
	}
	if on {
		team[addr] = true
		top = without(top, addr)
	} else {
		delete(team, addr)
	}
	return nil
}

// ---- 서명이 필요한 호출 ----

// Challenge reports a record (species id or boss id) of addr with a reason. Anyone. Shown on the page. 신고.
func Challenge(cur realm, target, addr, why string) {
	runtime.AssertOriginCall()
	must(challenge(caller(cur), target, addr, why))
}

// Void (admin only, within 48 hours) removes addr's record of target from the race, with a public reason. 무효.
func Void(cur realm, target, addr, why string) {
	runtime.AssertOriginCall()
	must(void(caller(cur), target, addr, why, time.Now().Unix()))
}

// SetTeam (admin only) marks a team wallet: shown as (team) and kept out of the race. 팀 지갑 표시.
func SetTeam(cur realm, addr string, on bool) {
	runtime.AssertOriginCall()
	must(setTeam(caller(cur), addr, on))
}

func IsTeam(addr string) bool { return team[addr] }
func Admin() string           { return admin }

// FinalFirst returns the species' First Sealer once its challenge window is over, else "".
func FinalFirst(species string) string {
	f := firsts[species]
	if len(f) == 0 || time.Now().Unix() < f[0].at+ChallengeSec {
		return ""
	}
	return f[0].addr
}

func renderDisputes() string {
	if len(disputes) == 0 {
		return ""
	}
	s := "\n## Challenges and voids\n\n"
	for i := len(disputes) - 1; i >= 0 && i >= len(disputes)-20; i-- {
		s += "- " + disputes[i] + "\n"
	}
	return s
}

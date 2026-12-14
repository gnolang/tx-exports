// DrawProof D2 — 狀態機與邊界測試矩陣 v1（Puff #11898）。
// T01–T14：建立與參數、報名。時間控制：SkipHeights(1)＝＋5 秒，
// deadline 一律設 5 秒倍數，才能精準打「等於截止＝允許」與「超過 5 秒＝revert」。
package drawproof

import (
	"crypto/sha256"
	"strconv"
	"strings"
	"testing"
	"time"
)

var (
	d2Alice = address("g1tcxflwq06lrj08rfxhrgm0v0n03mcdwstcxflw")
	d2Bob   = address("g1pkhcujx6rexk3nphd84yh9cd7tva79vfpkhcuj")
)

// d2Secret：16 bytes，#11766 第一位 secret。
const d2SecretHex = "101112131415161718191a1b1c1d1e1f"

// mustPanic2：斷言 f 會 panic 或 abort。cross(cur) 呼叫的 panic 會變成
// abort，只能用 revive 接；同 realm 直接呼叫的 panic 用 recover 接。
func mustPanic2(t *testing.T, f func()) {
	caught := false
	r := revive(func() {
		defer func() {
			if recover() != nil {
				caught = true
			}
		}()
		f()
	})
	if r != nil {
		caught = true
	}
	if !caught {
		t.Fatal("expected panic, got none")
	}
}

// mustPanicMsg：同 mustPanic2，外加斷言 panic 訊息包含 substr，
// 免得日後分不清是守門壞了還是參數驗證壞了（Puff 21:07 建議）。
func mustPanicMsg(t *testing.T, substr string, f func()) {
	var val any
	r := revive(func() {
		defer func() {
			if rec := recover(); rec != nil {
				val = rec
			}
		}()
		f()
	})
	if r != nil {
		val = r
	}
	if val == nil {
		t.Fatal("expected panic, got none")
	}
	s, ok := val.(string)
	if !ok || !strings.Contains(s, substr) {
		t.Fatal("panic message wrong")
	}
}

// mkDraw：creator=alice，regDl=now+30s，revDl=regDl+60s，winnerCount=1。
func mkDraw(cur realm, t *testing.T) (int, time.Time, time.Time) {
	testing.SetOriginCaller(d2Alice)
	now := time.Now()
	regDl := now.Add(30 * time.Second)
	revDl := regDl.Add(60 * time.Second)
	id := createDraw(cross(cur), "D2 test", regDl, revDl, 1)
	return id, regDl, revDl
}

func d2Commitment(addr address) string {
	return d2CommitmentFor(addr, d2SecretHex)
}

func d2CommitmentFor(addr address, secretHex string) string {
	c := computeCommitment(addr, mustHex(secretHex))
	return hexEncodeLower(c[:])
}

// T01：正常建立。
func TestD2T01CreateOK(cur realm, t *testing.T) {
	id, regDl, revDl := mkDraw(cur, t)
	d := GetDraw(id)
	if d.Status != StatusRegistration {
		t.Fatal("T01 status wrong")
	}
	if len(d.Entries) != 0 || d.ExtensionCount != 0 {
		t.Fatal("T01 m/extension wrong")
	}
	if !d.RegDeadline.Equal(regDl) || !d.RevealDeadline.Equal(revDl) {
		t.Fatal("T01 params wrong")
	}
	if d.WinnerCount != 1 {
		t.Fatal("T01 winnerCount wrong")
	}
}

// T02：reveal 截止早於報名截止 → revert。
func TestD2T02BadRevealDeadline(cur realm, t *testing.T) {
	testing.SetOriginCaller(d2Alice)
	now := time.Now()
	mustPanicMsg(t, "revealDeadline must be after regDeadline", func() {
		createDraw(cross(cur), "bad", now.Add(30*time.Second), now.Add(20*time.Second), 1)
	})
}

// T03：報名截止已是過去（等於現在）→ revert。
func TestD2T03PastRegDeadline(cur realm, t *testing.T) {
	testing.SetOriginCaller(d2Alice)
	now := time.Now()
	mustPanicMsg(t, "regDeadline must be in the future", func() {
		createDraw(cross(cur), "bad", now, now.Add(60*time.Second), 1)
	})
}

// T04：中獎人數 ≠ 1 → revert。
func TestD2T04WinnerCount(cur realm, t *testing.T) {
	testing.SetOriginCaller(d2Alice)
	now := time.Now()
	mustPanicMsg(t, "winnerCount must be 1", func() {
		createDraw(cross(cur), "bad", now.Add(30*time.Second), now.Add(90*time.Second), 2)
	})
}

// T05：尚無人報名時改參數 → 成功。
func TestD2T05SetParamsBeforeRegister(cur realm, t *testing.T) {
	id, regDl, _ := mkDraw(cur, t)
	newRevDl := regDl.Add(120 * time.Second)
	testing.SetOriginCaller(d2Alice)
	setParams(cross(cur), id, newRevDl)
	if !GetDraw(id).RevealDeadline.Equal(newRevDl) {
		t.Fatal("T05 revealDeadline not updated")
	}
}

// T06：有人報名後改參數 → revert。
func TestD2T06SetParamsAfterRegister(cur realm, t *testing.T) {
	id, regDl, _ := mkDraw(cur, t)
	testing.SetOriginCaller(d2Alice)
	Register(cross(cur), id, d2Commitment(d2Alice))
	mustPanicMsg(t, "cannot change params after registration started", func() {
		setParams(cross(cur), id, regDl.Add(120*time.Second))
	})
}

// T07：截止前報名 → m=1、名單尾端新增、commitment 原樣。
func TestD2T07RegisterOK(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SetOriginCaller(d2Alice)
	c := d2Commitment(d2Alice)
	Register(cross(cur), id, c)
	d := GetDraw(id)
	if len(d.Entries) != 1 {
		t.Fatal("T07 m wrong")
	}
	if d.Entries[0].Addr != d2Alice || hexEncodeLower(d.Entries[0].Commitment[:]) != c {
		t.Fatal("T07 entry wrong")
	}
}

// T08：同地址報名第二次 → m 不變、commitment 換掉、位置仍是第一個。
func TestD2T08ReRegisterSameAddr(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SetOriginCaller(d2Alice)
	Register(cross(cur), id, d2Commitment(d2Alice))
	otherC := computeCommitment(d2Alice, mustHex("202122232425262728292a2b2c2d2e2f"))
	other := hexEncodeLower(otherC[:])
	Register(cross(cur), id, other)
	d := GetDraw(id)
	if len(d.Entries) != 1 {
		t.Fatal("T08 m changed")
	}
	if hexEncodeLower(d.Entries[0].Commitment[:]) != other {
		t.Fatal("T08 commitment not replaced")
	}
	if d.Entries[0].Addr != d2Alice {
		t.Fatal("T08 position changed")
	}
}

// T09：恰好等於報名截止 → 成功（規格是「> deadline 才擋」）。
func TestD2T09RegisterAtDeadline(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SkipHeights(6) // +30s，剛好等於 regDl
	testing.SetOriginCaller(d2Alice)
	Register(cross(cur), id, d2Commitment(d2Alice))
	if len(GetDraw(id).Entries) != 1 {
		t.Fatal("T09 register at deadline failed")
	}
}

// T10：超過報名截止 5 秒 → revert。
func TestD2T10RegisterAfterDeadline(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SkipHeights(7) // +35s，regDl+5s
	testing.SetOriginCaller(d2Alice)
	mustPanicMsg(t, "registration closed", func() {
		Register(cross(cur), id, d2Commitment(d2Alice))
	})
}

// T11：已進入 Reveal 後報名 → revert。
func TestD2T11RegisterAfterClose(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SkipHeights(7) // 過 regDl
	Close(cross(cur), id)
	testing.SetOriginCaller(d2Alice)
	mustPanicMsg(t, "not in registration", func() {
		Register(cross(cur), id, d2Commitment(d2Alice))
	})
}

// T12：commitment 長度錯（31 bytes）→ revert。
func TestD2T12BadCommitmentLength(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SetOriginCaller(d2Alice)
	mustPanicMsg(t, "commitment must be 64-char lowercase hex", func() {
		Register(cross(cur), id, "00112233445566778899aabbccddeeff00112233445566778899aabbccddee")
	})
}

// T13：終態報名 → revert（Drawn 與 Cancelled 各一場）。
func TestD2T13RegisterTerminal(cur realm, t *testing.T) {
	// Drawn 場：報名→close→reveal→開獎。
	id, _, _ := mkDraw(cur, t)
	testing.SetOriginCaller(d2Alice)
	Register(cross(cur), id, d2Commitment(d2Alice))
	testing.SkipHeights(7) // 過 regDl
	Close(cross(cur), id)
	Reveal(cross(cur), id, d2SecretHex)
	testing.SkipHeights(13) // +65s，過 revDl
	RunDraw(cross(cur), id)
	if GetDraw(id).Status != StatusDrawn {
		t.Fatal("T13 setup: not Drawn")
	}
	mustPanicMsg(t, "not in registration", func() {
		Register(cross(cur), id, d2Commitment(d2Alice))
	})

	// Cancelled 場：無人 reveal，延長兩次後流局。
	id2, _, _ := mkDraw(cur, t)
	testing.SkipHeights(19) // +95s，過 revDl（regDl+60s）
	Extend(cross(cur), id2)
	if GetDraw(id2).ExtensionCount != 1 {
		t.Fatal("T13 setup: not extended")
	}
	testing.SkipHeights(13) // +65s，過新 revDl
	Extend(cross(cur), id2)
	if GetDraw(id2).Status != StatusCancelled {
		t.Fatal("T13 setup: not Cancelled")
	}
	testing.SetOriginCaller(d2Alice)
	mustPanicMsg(t, "not in registration", func() {
		Register(cross(cur), id2, d2Commitment(d2Alice))
	})
}

// T14：commitment 綁地址——同 secret、兩個不同地址，commitment 不同。
func TestD2T14CommitmentBindsAddr(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SetOriginCaller(d2Alice)
	Register(cross(cur), id, d2Commitment(d2Alice))
	testing.SetOriginCaller(d2Bob)
	Register(cross(cur), id, d2Commitment(d2Bob))
	d := GetDraw(id)
	if len(d.Entries) != 2 {
		t.Fatal("T14 m wrong")
	}
	if d.Entries[0].Commitment == d.Entries[1].Commitment {
		t.Fatal("T14 same secret gave same commitment for different addrs")
	}
}

// T41：第一次 Extend 成功後、未到新截止又 Extend → revert。
func TestD2T41DoubleExtend(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SkipHeights(19) // +95s，過 revDl（+90s）
	Extend(cross(cur), id)
	if GetDraw(id).ExtensionCount != 1 {
		t.Fatal("T41 setup: not extended")
	}
	mustPanicMsg(t, "reveal not ended yet", func() {
		Extend(cross(cur), id)
	})
}

// T42：延長後有人 reveal，到新截止時 Extend → revert，改走 draw 正常開獎。
func TestD2T42ExtendAfterReveal(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SetOriginCaller(d2Alice)
	Register(cross(cur), id, d2Commitment(d2Alice))
	testing.SkipHeights(7) // +35s，過 regDl
	Close(cross(cur), id)
	testing.SkipHeights(12) // +60s，過 revDl（+90s）
	Extend(cross(cur), id)
	Reveal(cross(cur), id, d2SecretHex)
	testing.SkipHeights(12) // +60s，過新 revDl（+150s）
	mustPanicMsg(t, "cannot extend: someone revealed", func() {
		Extend(cross(cur), id)
	})
	RunDraw(cross(cur), id)
	d := GetDraw(id)
	if d.Status != StatusDrawn || d.Winner != d2Alice {
		t.Fatal("T42 draw after extend failed")
	}
}

// T43：延長長度用呼叫當下的 revDl - regDl（SetParams 改短後的新值）。
func TestD2T43ExtendLengthCurrent(cur realm, t *testing.T) {
	id, regDl, _ := mkDraw(cur, t)
	newRevDl := regDl.Add(120 * time.Second) // 期長改成 120s（建立時 60s）
	testing.SetOriginCaller(d2Alice)
	setParams(cross(cur), id, newRevDl)
	testing.SkipHeights(31) // +155s，過新 revDl（+150s）
	Extend(cross(cur), id)
	if !GetDraw(id).RevealDeadline.Equal(newRevDl.Add(120 * time.Second)) {
		t.Fatal("T43 extended deadline wrong")
	}
}

// T44：第二次到期仍 0 人 → Cancelled，extension_count 停 1，draw revert。
// Render 顯示「流局」文字留待 T39 段再驗。
func TestD2T44CancelledStats(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SkipHeights(19) // +95s，過 revDl
	Extend(cross(cur), id)
	testing.SkipHeights(13) // +65s，過新 revDl（+150s）
	Extend(cross(cur), id)
	d := GetDraw(id)
	if d.Status != StatusCancelled {
		t.Fatal("T44 not Cancelled")
	}
	if d.ExtensionCount != 1 {
		t.Fatal("T44 extension_count wrong")
	}
	mustPanicMsg(t, "not in reveal", func() {
		RunDraw(cross(cur), id)
	})
}

// mkRevealDraw：建一場、alice 用指定 secret 報名、走到報名截止後 close，
// 回傳 draw id。呼叫時已在 Reveal 狀態、時間剛過 regDl。
func mkRevealDraw(cur realm, t *testing.T, secretHex string) int {
	testing.SetOriginCaller(d2Alice)
	now := time.Now()
	id := createDraw(cross(cur), "D2 reveal", now.Add(30*time.Second), now.Add(90*time.Second), 1)
	c := computeCommitment(d2Alice, mustHex(secretHex))
	Register(cross(cur), id, hexEncodeLower(c[:]))
	testing.SkipHeights(7) // +35s，過 regDl
	Close(cross(cur), id)
	return id
}

// T15：尚未 close 就 reveal → revert；已過報名截止時 reveal 會先內部 close 再成功（Q1）。
func TestD2T15RevealBeforeClose(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SetOriginCaller(d2Alice)
	Register(cross(cur), id, d2Commitment(d2Alice))
	mustPanicMsg(t, "not in reveal", func() {
		Reveal(cross(cur), id, d2SecretHex)
	})
	// 已過報名截止：Q1 內部 close 後 reveal 成功。
	testing.SkipHeights(7) // +35s，過 regDl
	Reveal(cross(cur), id, d2SecretHex)
	if !GetDraw(id).Entries[0].Revealed {
		t.Fatal("T15 auto-close reveal failed")
	}
}

// T16：正常 reveal → 有效、secret 存檔、標記已 reveal。
func TestD2T16RevealOK(cur realm, t *testing.T) {
	id := mkRevealDraw(cur, t, d2SecretHex)
	testing.SetOriginCaller(d2Alice)
	Reveal(cross(cur), id, d2SecretHex)
	e := GetDraw(id).Entries[0]
	if !e.Revealed || hexEncodeLower(e.Secret) != d2SecretHex {
		t.Fatal("T16 reveal not recorded")
	}
}

// T17：大寫 hex／非法字元／奇數長度 → 全部 revert。
func TestD2T17BadHex(cur realm, t *testing.T) {
	id := mkRevealDraw(cur, t, d2SecretHex)
	testing.SetOriginCaller(d2Alice)
	mustPanicMsg(t, "secret must be lowercase hex", func() {
		Reveal(cross(cur), id, "101112131415161718191A1B1C1D1E1F")
	})
	mustPanicMsg(t, "secret must be lowercase hex", func() {
		Reveal(cross(cur), id, "zz")
	})
	mustPanicMsg(t, "secret must be lowercase hex", func() {
		Reveal(cross(cur), id, "101112131415161718191a1b1c1d1e1")
	})
}

// T18：secret 與 commitment 不符 → revert。
func TestD2T18WrongSecret(cur realm, t *testing.T) {
	id := mkRevealDraw(cur, t, d2SecretHex)
	testing.SetOriginCaller(d2Alice)
	mustPanicMsg(t, "secret does not match commitment", func() {
		Reveal(cross(cur), id, "202122232425262728292a2b2c2d2e2f")
	})
}

// T19：長度邊界 15／16／64／65 bytes → 15 revert、16 成功、64 成功、65 revert。
// 長度檢查在 hex decode 之後，算的是 bytes 不是字元數。
func TestD2T19SecretLengths(cur realm, t *testing.T) {
	// 15 bytes：decode 後 15 → revert。
	id15 := mkRevealDraw(cur, t, "101112131415161718191a1b1c1d1e")
	testing.SetOriginCaller(d2Alice)
	mustPanicMsg(t, "secret must be 16-64 bytes", func() {
		Reveal(cross(cur), id15, "101112131415161718191a1b1c1d1e")
	})
	// 16 bytes：成功。
	id16 := mkRevealDraw(cur, t, d2SecretHex)
	Reveal(cross(cur), id16, d2SecretHex)
	if !GetDraw(id16).Entries[0].Revealed {
		t.Fatal("T19 16 bytes failed")
	}
	// 64 bytes：成功。
	secret64 := "c0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"
	id64 := mkRevealDraw(cur, t, secret64)
	Reveal(cross(cur), id64, secret64)
	if !GetDraw(id64).Entries[0].Revealed {
		t.Fatal("T19 64 bytes failed")
	}
	// 65 bytes：decode 後 65 → revert。
	secret65 := secret64 + "00"
	id65 := mkRevealDraw(cur, t, secret65)
	mustPanicMsg(t, "secret must be 16-64 bytes", func() {
		Reveal(cross(cur), id65, secret65)
	})
}

// T20：重複 reveal → revert（Q3，不可覆蓋）。
func TestD2T20DoubleReveal(cur realm, t *testing.T) {
	id := mkRevealDraw(cur, t, d2SecretHex)
	testing.SetOriginCaller(d2Alice)
	Reveal(cross(cur), id, d2SecretHex)
	mustPanicMsg(t, "already revealed", func() {
		Reveal(cross(cur), id, d2SecretHex)
	})
}

// T21：未報名地址 reveal → revert。
func TestD2T21RevealUnregistered(cur realm, t *testing.T) {
	id := mkRevealDraw(cur, t, d2SecretHex)
	testing.SetOriginCaller(d2Bob)
	mustPanicMsg(t, "not registered", func() {
		Reveal(cross(cur), id, d2SecretHex)
	})
}

// T22：恰好等於 reveal 截止 → 成功。
func TestD2T22RevealAtDeadline(cur realm, t *testing.T) {
	id := mkRevealDraw(cur, t, d2SecretHex)
	testing.SkipHeights(11) // +55s，走到 revDl（+90s）
	testing.SetOriginCaller(d2Alice)
	Reveal(cross(cur), id, d2SecretHex)
	if !GetDraw(id).Entries[0].Revealed {
		t.Fatal("T22 reveal at deadline failed")
	}
}

// T23：超過 reveal 截止 5 秒 → revert。
func TestD2T23RevealAfterDeadline(cur realm, t *testing.T) {
	id := mkRevealDraw(cur, t, d2SecretHex)
	testing.SkipHeights(12) // +60s，revDl+5s
	testing.SetOriginCaller(d2Alice)
	mustPanicMsg(t, "reveal ended", func() {
		Reveal(cross(cur), id, d2SecretHex)
	})
}

// T24：截止當下尚未到期就開獎（r=0、剛好等於 revDl）→ revert。
func TestD2T24DrawAtDeadlineZeroReveal(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SkipHeights(18) // +90s，剛好等於 revDl
	mustPanicMsg(t, "reveal not ended yet", func() {
		RunDraw(cross(cur), id)
	})
}

// T25：第一次到期 0 人 reveal → Extend 延長一次，
// 新 revDl = 原 revDl + 原 reveal 期（60s）。
func TestD2T25FirstExtend(cur realm, t *testing.T) {
	id, _, revDl := mkDraw(cur, t)
	testing.SkipHeights(19) // +95s，過 revDl
	Extend(cross(cur), id)
	d := GetDraw(id)
	if d.ExtensionCount != 1 {
		t.Fatal("T25 extension_count wrong")
	}
	if !d.RevealDeadline.Equal(revDl.Add(60 * time.Second)) {
		t.Fatal("T25 new deadline wrong")
	}
	if d.Status != StatusReveal {
		t.Fatal("T25 status wrong")
	}
}

// T26：原 reveal 期 > 24h → 到期只延 24h（min(原期, 86400)）。
func TestD2T26ExtendCap24h(cur realm, t *testing.T) {
	testing.SetOriginCaller(d2Alice)
	now := time.Now()
	regDl := now.Add(30 * time.Second)
	revDl := regDl.Add(48 * time.Hour)
	id := createDraw(cross(cur), "D2 long", regDl, revDl, 1)
	testing.SkipHeights(34567) // 48h+35s，過 revDl
	Extend(cross(cur), id)
	d := GetDraw(id)
	if d.ExtensionCount != 1 {
		t.Fatal("T26 extension_count wrong")
	}
	if !d.RevealDeadline.Equal(revDl.Add(24 * time.Hour)) {
		t.Fatal("T26 extended deadline wrong")
	}
}

// T27：延長後仍 0 人 → 第二次到期流局，統計（m、r=0）可讀。
func TestD2T27SecondExtendCancels(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SkipHeights(19) // +95s，過 revDl
	Extend(cross(cur), id)
	testing.SkipHeights(13) // +65s，過新 revDl（+150s）
	Extend(cross(cur), id)
	d := GetDraw(id)
	if d.Status != StatusCancelled {
		t.Fatal("T27 not Cancelled")
	}
	if len(d.Entries) != 0 || len(revealedEntries(d)) != 0 {
		t.Fatal("T27 stats wrong")
	}
}

// T28：流局後 register／reveal／draw／extend 全部 revert。
func TestD2T28CancelledBlocked(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SkipHeights(19) // +95s，過 revDl
	Extend(cross(cur), id)
	testing.SkipHeights(13) // +65s，過新 revDl
	Extend(cross(cur), id)
	if GetDraw(id).Status != StatusCancelled {
		t.Fatal("T28 setup: not Cancelled")
	}
	testing.SetOriginCaller(d2Alice)
	mustPanicMsg(t, "not in registration", func() {
		Register(cross(cur), id, d2Commitment(d2Alice))
	})
	mustPanicMsg(t, "not in reveal", func() {
		Reveal(cross(cur), id, d2SecretHex)
	})
	mustPanicMsg(t, "not in reveal", func() {
		RunDraw(cross(cur), id)
	})
	mustPanicMsg(t, "not in reveal", func() {
		Extend(cross(cur), id)
	})
}

// ── T29–T35：開獎與取餘（Puff fixture #11899 常數，v3 向量）──

var fxAddrs = []string{
	"g1tcxflwq06lrj08rfxhrgm0v0n03mcdwstcxflw", // #0 16 bytes
	"g1pkhcujx6rexk3nphd84yh9cd7tva79vfpkhcuj", // #1 16 bytes
	"g1vxe8v8c77e8v2pt3q33je3l48t0mx5p4vxe8v8", // #2 16 bytes
	"g1p2grc94rhh55vrnv5nedzdlcfunaezwwp2grc9", // #3 32 bytes
	"g1uutvv2lld47yhggvjycermmh2zzwuyh9uutvv2", // #4 64 bytes
}

var fxSecretHex = []string{
	"101112131415161718191a1b1c1d1e1f",
	"202122232425262728292a2b2c2d2e2f",
	"303132333435363738393a3b3c3d3e3f",
	"a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf",
	"c0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff",
}

var fxCommitHex = []string{
	"fe332c56fa644dff1a3813224c0287aa1663bff251de0e0d690322c35abd3151",
	"f3968f45bd02cc5b768437921c1d3efc2864aab680d416a41a5b927ef77cb618",
	"8e51426b145d213f4696324a3be1c7ddb4b0f43c616f13d20fe599f6b806eaf1",
	"7920970ed78a46db3824755722ff4da16489070c40f9447d0ad756db82b67c13",
	"a230694fd47b0b2f77c17a40d0219bc492299afeab02f8e2f148403f7e84333d",
}

// runCase：建一場、五人報名、close、依 revealOrder 順序 reveal、
// 走到 revDl+5s 後開獎，回傳 draw。regDl=now+60s，revDl=now+120s。
func runCase(cur realm, t *testing.T, revealOrder []int) *Draw {
	testing.SetOriginCaller(address(fxAddrs[0]))
	now := time.Now()
	id := createDraw(cross(cur), "D2 case", now.Add(60*time.Second), now.Add(120*time.Second), 1)
	for i := 0; i < 5; i++ {
		testing.SetOriginCaller(address(fxAddrs[i]))
		Register(cross(cur), id, fxCommitHex[i])
	}
	testing.SkipHeights(13) // +65s，過 regDl
	Close(cross(cur), id)
	for _, i := range revealOrder {
		testing.SetOriginCaller(address(fxAddrs[i]))
		Reveal(cross(cur), id, fxSecretHex[i])
	}
	testing.SkipHeights(12) // +60s，revDl+5s
	RunDraw(cross(cur), id)
	return GetDraw(id)
}

func assertCase(t *testing.T, d *Draw, preimageLen int, seedHex string, u64 uint64, index int, winner int) {
	if len(buildPreimage(d)) != preimageLen {
		t.Fatal("case preimage length wrong")
	}
	if hexEncodeLower(d.Seed[:]) != seedHex {
		t.Fatal("case seed wrong")
	}
	h := sha256.Sum256(d.Seed[:])
	if uint64be(h[:]) != u64 {
		t.Fatal("case u64 wrong")
	}
	if d.Winner != address(fxAddrs[winner]) {
		t.Fatal("case winner wrong")
	}
	if revealedEntries(d)[index].Addr != d.Winner {
		t.Fatal("case index wrong")
	}
}

// T29：未到期就開獎（r>0、剛好等於 revDl）→ revert。
func TestD2T29DrawAtDeadline(cur realm, t *testing.T) {
	id := mkRevealDraw(cur, t, d2SecretHex)
	testing.SkipHeights(11) // +55s，走到 revDl（+90s）
	mustPanicMsg(t, "reveal not ended yet", func() {
		RunDraw(cross(cur), id)
	})
}

// mkDrawn2：兩人（alice、bob）報名＋reveal、開獎完成，回傳 draw id。
func mkDrawn2(cur realm, t *testing.T) int {
	testing.SetOriginCaller(d2Alice)
	now := time.Now()
	id := createDraw(cross(cur), "D2 draw", now.Add(30*time.Second), now.Add(90*time.Second), 1)
	Register(cross(cur), id, d2Commitment(d2Alice))
	testing.SetOriginCaller(d2Bob)
	Register(cross(cur), id, d2CommitmentFor(d2Bob, "202122232425262728292a2b2c2d2e2f"))
	testing.SkipHeights(7) // +35s，過 regDl
	Close(cross(cur), id)
	testing.SetOriginCaller(d2Alice)
	Reveal(cross(cur), id, d2SecretHex)
	testing.SetOriginCaller(d2Bob)
	Reveal(cross(cur), id, "202122232425262728292a2b2c2d2e2f")
	testing.SkipHeights(12) // +60s，revDl+5s
	RunDraw(cross(cur), id)
	return id
}

// T30：正常開獎 → Drawn、存入 seed／u64／index／winner、有效 reveal 清單為報名順序。
func TestD2T30DrawOK(cur realm, t *testing.T) {
	id := mkDrawn2(cur, t)
	d := GetDraw(id)
	if d.Status != StatusDrawn || !d.Drawn {
		t.Fatal("T30 not Drawn")
	}
	var zero [32]byte
	if d.Seed == zero {
		t.Fatal("T30 seed empty")
	}
	if d.Winner != d2Alice && d.Winner != d2Bob {
		t.Fatal("T30 winner wrong")
	}
	rev := revealedEntries(d)
	if len(rev) != 2 || rev[0].Addr != d2Alice || rev[1].Addr != d2Bob {
		t.Fatal("T30 reveal list order wrong")
	}
}

// T31：重複開獎 → revert（結果不可變）。
func TestD2T31DoubleDraw(cur realm, t *testing.T) {
	id := mkDrawn2(cur, t)
	mustPanicMsg(t, "not in reveal", func() {
		RunDraw(cross(cur), id)
	})
}

// T32：向量 A——五人全 reveal，前像 344、seed 436fd202…、index 0、winner #0。
func TestD2T32CaseA(cur realm, t *testing.T) {
	d := runCase(cur, t, []int{0, 1, 2, 3, 4})
	assertCase(t, d, 344, "436fd2029b488e064a3455f17003a938748a89ad65d619f6d2c6f2ee8f6a2a0f", 16720837136131510930, 0, 0)
}

// T33：向量 B——只有 #0 #1 #3，reveal 順序 #3→#0→#1；
// 前像 256、seed 6204fa73…、index 1、winner #1。
// 關鍵：winner 用報名順序排；若用 reveal 交易順序排，index 1 會對到 #0。
func TestD2T33CaseB(cur realm, t *testing.T) {
	d := runCase(cur, t, []int{3, 0, 1})
	assertCase(t, d, 256, "6204fa73c65b51743d6a8d0f594699234ac53e925a81c45800ce2853ca3e9d8a", 5208010570143936055, 1, 1)
}

// T34：向量 D——只有 #2，前像 200、seed 00f1be39…、index 0、winner #2（r=1 取餘恆 0）。
func TestD2T34CaseD(cur realm, t *testing.T) {
	d := runCase(cur, t, []int{2})
	assertCase(t, d, 200, "00f1be391904f38a118b52ce436ae9ae94229a5dbff8f40b45f03f4abde33c82", 8701337357146948087, 0, 2)
}

// T35：向量 E——#1+#4（16B＋64B），前像 268、seed f16bae8a…、index 0、winner #1。
func TestD2T35CaseE(cur realm, t *testing.T) {
	d := runCase(cur, t, []int{1, 4})
	assertCase(t, d, 268, "f16bae8a12c6a74ea525d1c285b750b043440129b3f72b44e28347ee9b2807e6", 15590573746475929212, 0, 1)
}

// ── T36–T40：讀取、Render 與驗證頁 ──

// T36：close 之後名單快照與截止當下完全一致（m 凍結）。
func TestD2T36SnapshotFrozen(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SetOriginCaller(d2Alice)
	Register(cross(cur), id, d2Commitment(d2Alice))
	testing.SetOriginCaller(d2Bob)
	Register(cross(cur), id, d2CommitmentFor(d2Bob, "202122232425262728292a2b2c2d2e2f"))
	before := GetDraw(id)
	n := len(before.Entries)
	c0 := before.Entries[0].Commitment
	c1 := before.Entries[1].Commitment
	testing.SkipHeights(7) // +35s，過 regDl
	Close(cross(cur), id)
	after := GetDraw(id)
	if len(after.Entries) != n || after.Entries[0].Commitment != c0 || after.Entries[1].Commitment != c1 {
		t.Fatal("T36 snapshot changed after close")
	}
}

// T37：驗證資料外露——逐段重組前像算出的 seed 與存入的 seed 一致。
func TestD2T37RebuildPreimage(cur realm, t *testing.T) {
	d := runCase(cur, t, []int{0, 1, 2, 3, 4})
	pre := []byte(domainTag)
	pre = append(pre, uint32be(uint32(len(d.Entries)))...)
	for _, e := range d.Entries {
		pre = append(pre, e.Commitment[:]...)
	}
	rev := revealedEntries(d)
	pre = append(pre, uint32be(uint32(len(rev)))...)
	for _, e := range rev {
		pre = append(pre, uint32be(uint32(len(e.Secret)))...)
		pre = append(pre, e.Secret...)
	}
	if len(pre) != 344 {
		t.Fatal("T37 preimage length wrong")
	}
	if sha256.Sum256(pre) != d.Seed {
		t.Fatal("T37 rebuilt seed mismatch")
	}
}

// T38：標題注入——Render 輸出經轉義，不產生可執行標籤。
func TestD2T38TitleInjection(cur realm, t *testing.T) {
	testing.SetOriginCaller(d2Alice)
	now := time.Now()
	id := createDraw(cross(cur), "<script>alert(1)</script> | `x`", now.Add(30*time.Second), now.Add(90*time.Second), 1)
	out := Render("")
	if strings.Contains(out, "<script>") {
		t.Fatal("T38 script tag leaked into Render")
	}
	if !strings.Contains(out, "&lt;script&gt;alert(1)&lt;/script&gt;") {
		t.Fatal("T38 title not escaped")
	}
	// D3：反引號與 | 也要轉義（清單 C.2）：反引號會把後面文字變程式碼區塊，| 會撐破表格。
	if strings.Contains(out, "| `x`") {
		t.Fatal("T38 pipe/backtick leaked into Render")
	}
	if !strings.Contains(out, "&#124;") || !strings.Contains(out, "&#96;x&#96;") {
		t.Fatal("T38 pipe/backtick not escaped")
	}
	_ = id
}

// renderSection：取 Render 輸出中屬於指定 draw 的一段（從 "## #id" 到下一個 "## #" 或結尾）。
func renderSection(out string, id int) string {
	head := "## #" + strconv.Itoa(id) + " "
	start := strings.Index(out, head)
	if start < 0 {
		return ""
	}
	rest := out[start+len(head):]
	if next := strings.Index(rest, "## #"); next >= 0 {
		return rest[:next]
	}
	return rest
}

// T39：流局頁——Cancelled 場次 Render 顯示「流局（0 人 reveal）」＋統計，不顯示 winner。
func TestD2T39CancelledRender(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SkipHeights(19) // +95s，過 revDl
	Extend(cross(cur), id)
	testing.SkipHeights(13) // +65s，過新 revDl
	Extend(cross(cur), id)
	if GetDraw(id).Status != StatusCancelled {
		t.Fatal("T39 setup: not Cancelled")
	}
	sec := renderSection(Render(""), id)
	if !strings.Contains(sec, "流局（0 人 reveal）") {
		t.Fatal("T39 no cancelled line")
	}
	// D3：結果區用唯一標題「### 結果」（Drawn 專用），流局區用「### 流局」；
	// 只驗結果標題不出現，規則改字也不會假 PASS（Puff 12-10 晨會）。
	if !strings.Contains(sec, "### 流局") {
		t.Fatal("T39 no cancelled header")
	}
	if strings.Contains(sec, "### 結果") {
		t.Fatal("T39 drawn result section shown for cancelled draw")
	}
}

// T40：任何人可觸發——非開獎者呼叫 close／draw 都成功（開獎者沒有額外權力）。
func TestD2T40AnyoneCanTrigger(cur realm, t *testing.T) {
	testing.SetOriginCaller(d2Alice)
	now := time.Now()
	id := createDraw(cross(cur), "D2 anyone", now.Add(30*time.Second), now.Add(90*time.Second), 1)
	Register(cross(cur), id, d2Commitment(d2Alice))
	testing.SetOriginCaller(d2Bob)
	testing.SkipHeights(7) // +35s，過 regDl
	Close(cross(cur), id)              // bob（非開獎者）觸發 close
	testing.SetOriginCaller(d2Alice)
	Reveal(cross(cur), id, d2SecretHex)
	testing.SetOriginCaller(d2Bob)
	testing.SkipHeights(12) // +60s，revDl+5s
	RunDraw(cross(cur), id)              // bob（非開獎者）觸發 draw
	d := GetDraw(id)
	if d.Status != StatusDrawn || d.Winner != d2Alice {
		t.Fatal("T40 draw by non-creator failed")
	}
}

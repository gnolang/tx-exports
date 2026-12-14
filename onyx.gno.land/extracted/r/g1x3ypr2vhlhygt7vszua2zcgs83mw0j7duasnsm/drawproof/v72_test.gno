// DrawProof v7.2 — 公開入口改秒數測試（Gemini 12-10 晨會覆核通過）。
// MsgCall 傳不進 time.Time，故公開入口只吃秒數；內部保留 time.Time 版本。
package drawproof

import (
	"testing"
	"time"
)

// V72-1：公開 CreateDraw 吃秒數，截止 = 區塊時間＋秒數。
func TestV72CreateDrawDurations(cur realm, t *testing.T) {
	testing.SetOriginCaller(d2Alice)
	now := time.Now()
	id := CreateDraw(cross(cur), "v7.2", 60, 120, 1)
	d := GetDraw(id)
	if !d.RegDeadline.Equal(now.Add(60 * time.Second)) {
		t.Fatal("V72-1 regDl wrong")
	}
	if !d.RevealDeadline.Equal(now.Add(180 * time.Second)) {
		t.Fatal("V72-1 revDl wrong")
	}
	if d.RevealPeriod != 120*time.Second {
		t.Fatal("V72-1 reveal period wrong")
	}
}

// V72-2：秒數範圍檢查（60～604800），超出 revert 且訊息標明參數。
func TestV72DurationRange(cur realm, t *testing.T) {
	testing.SetOriginCaller(d2Alice)
	mustPanicMsg(t, "regDurationSec must be 60-604800", func() {
		CreateDraw(cross(cur), "bad", 59, 120, 1)
	})
	mustPanicMsg(t, "regDurationSec must be 60-604800", func() {
		CreateDraw(cross(cur), "bad", 604801, 120, 1)
	})
	mustPanicMsg(t, "revealDurationSec must be 60-604800", func() {
		CreateDraw(cross(cur), "bad", 60, 59, 1)
	})
	mustPanicMsg(t, "revealDurationSec must be 60-604800", func() {
		CreateDraw(cross(cur), "bad", 60, 604801, 1)
	})
}

// V72-3：公開 SetParams 吃秒數，新 reveal 截止 = 報名截止＋秒數。
func TestV72SetParamsDuration(cur realm, t *testing.T) {
	id, regDl, _ := mkDraw(cur, t)
	testing.SetOriginCaller(d2Alice)
	SetParams(cross(cur), id, 300)
	if !GetDraw(id).RevealDeadline.Equal(regDl.Add(300 * time.Second)) {
		t.Fatal("V72-3 revealDeadline wrong")
	}
	mustPanicMsg(t, "revealDurationSec must be 60-604800", func() {
		SetParams(cross(cur), id, 59)
	})
}

// DrawProof D3 — Render／驗證頁測試（Puff #11914 驗收清單）。
// 驗收點：三態頁面正確、驗證區分段＋長度與 v3 向量一致、
// 標題注入不產生可執行標籤、不撐破表格、500 筆名單可分頁、
// 全部時間用台北時間並標時區、Demo 六步全程頁面走完。
package drawproof

import (
	"strconv"
	"strings"
	"testing"
	"time"
)

// D3-1：標題消毒補 ` 與 |（D3 清單 C.2）。T38 已驗 < > &，這裡驗反引號與直線。
func TestD3T01EscapeBacktickPipe(cur realm, t *testing.T) {
	testing.SetOriginCaller(d2Alice)
	now := time.Now()
	id := createDraw(cross(cur), "a `b` | c", now.Add(30*time.Second), now.Add(90*time.Second), 1)
	out := Render("")
	if strings.Contains(out, "a `b` | c") {
		t.Fatal("D3-1 raw backtick/pipe leaked into Render")
	}
	if !strings.Contains(out, "a &#96;b&#96; &#124; c") {
		t.Fatal("D3-1 backtick/pipe not escaped")
	}
	_ = id
}

// D3-2：Registration 頁——有倒數與報名方式、無結果區塊；時間標台北時區。
func TestD3T02RegistrationNoResult(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	sec := renderSection(Render(""), id)
	if !strings.Contains(sec, "報名截止：") || !strings.Contains(sec, "倒數：") {
		t.Fatal("D3-2 no deadline/countdown")
	}
	if !strings.Contains(sec, "UTC+8 (Taipei)") {
		t.Fatal("D3-2 no Taipei timezone label")
	}
	if strings.Contains(sec, "- 中獎者：") || strings.Contains(sec, "- seed：") || strings.Contains(sec, "### 驗證") {
		t.Fatal("D3-2 result block shown during registration")
	}
}

// D3-3：Reveal 頁——無中獎者、未 reveal 者標「失格風險」。
func TestD3T03RevealNoWinner(cur realm, t *testing.T) {
	id := mkRevealDraw(cur, t, d2SecretHex)
	sec := renderSection(Render(""), id)
	if !strings.Contains(sec, "未 reveal（失格風險）") {
		t.Fatal("D3-3 unrevealed not marked at-risk")
	}
	if strings.Contains(sec, "- 中獎者：") {
		t.Fatal("D3-3 winner shown during reveal")
	}
}

// D3-4：Drawn 頁——向量 A：結果＋驗證分段與長度全對上 v3（前像 344）。
// 前像 344 的拆分：12（tag）＋4（m=5）＋5×32（160）＋4（r=5）
// ＋各筆 4＋len（164＝20＋20＋20＋36＋68）。
func TestD3T04DrawnResultAndVerify(cur realm, t *testing.T) {
	d := runCase(cur, t, []int{0, 1, 2, 3, 4})
	sec := renderSection(Render(""), d.ID)
	if !strings.Contains(sec, "- 中獎者：g1tcxflwq06lrj08rfxhrgm0v0n03mcdwstcxflw（報名順序 #0）") {
		t.Fatal("D3-4 winner wrong")
	}
	if !strings.Contains(sec, "- seed：436fd2029b488e064a3455f17003a938748a89ad65d619f6d2c6f2ee8f6a2a0f") {
		t.Fatal("D3-4 seed wrong")
	}
	if !strings.Contains(sec, "- index = 16720837136131510930 % 5 = 0") {
		t.Fatal("D3-4 index formula wrong")
	}
	if !strings.Contains(sec, "總長 344 bytes") {
		t.Fatal("D3-4 preimage length wrong")
	}
	if !strings.Contains(sec, "- \"drawproof/v2\"：12 bytes") {
		t.Fatal("D3-4 domain tag length wrong (must be 12, not 13)")
	}
	if !strings.Contains(sec, "- uint32be(m)：4 bytes（m = 5）") {
		t.Fatal("D3-4 m segment wrong")
	}
	if !strings.Contains(sec, "- uint32be(r)：4 bytes（r = 5）") {
		t.Fatal("D3-4 r segment wrong")
	}
	if !strings.Contains(sec, "UTC+8 (Taipei)") {
		t.Fatal("D3-4 no Taipei timezone label")
	}
	// Drawn 態不可有任何可再改的入口（#11914 B 表）：不出現任何操作連結。
	// 注意「Reveal 截止：」一行本身含 Reveal 兩字，故驗連結目標字串，不驗裸字。
	for _, link := range []string{"](/CreateDraw)", "](/Register)", "](/Close)", "](/SetParams)", "](/Reveal)", "](/RunDraw)", "](/Extend)"} {
		if strings.Contains(sec, link) {
			t.Fatal("D3-4 action link shown for drawn draw")
		}
	}
}

// D3-5：Cancelled 頁——流局行＋統計、無中獎者、無重抽入口。
func TestD3T05CancelledNoWinner(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	testing.SkipHeights(19) // +95s，過 revDl
	Extend(cross(cur), id)
	testing.SkipHeights(13) // +65s，過新 revDl
	Extend(cross(cur), id)
	if GetDraw(id).Status != StatusCancelled {
		t.Fatal("D3-5 setup: not Cancelled")
	}
	sec := renderSection(Render(""), id)
	if !strings.Contains(sec, "流局（0 人 reveal）") {
		t.Fatal("D3-5 no cancelled line")
	}
	if !strings.Contains(sec, "延長次數 1") {
		t.Fatal("D3-5 no extension count")
	}
	// 結果區唯一標題「### 結果」只屬 Drawn，流局區是「### 流局」。
	if !strings.Contains(sec, "### 流局") {
		t.Fatal("D3-5 no cancelled header")
	}
	if strings.Contains(sec, "### 結果") {
		t.Fatal("D3-5 drawn result section shown for cancelled draw")
	}
	// 流局態同樣不可有任何可再改的入口：不出現任何操作連結。
	for _, link := range []string{"](/CreateDraw)", "](/Register)", "](/Close)", "](/SetParams)", "](/Reveal)", "](/RunDraw)", "](/Extend)"} {
		if strings.Contains(sec, link) {
			t.Fatal("D3-5 action link shown for cancelled draw")
		}
	}
}

// D3-6：名單 21 筆——首頁只列前 20 筆＋總數，完整名單分頁看。
func TestD3T06EntriesTruncation(cur realm, t *testing.T) {
	id, _, _ := mkDraw(cur, t)
	for i := 0; i < 21; i++ {
		addr := address("g1d3test" + strconv.Itoa(1000000+i))
		testing.SetOriginCaller(addr)
		c := computeCommitment(addr, mustHex(d2SecretHex))
		Register(cross(cur), id, hexEncodeLower(c[:]))
	}
	sec := renderSection(Render(""), id)
	if !strings.Contains(sec, "僅顯示前 20 筆，共 21 筆") {
		t.Fatal("D3-6 no truncation note")
	}
	if strings.Contains(sec, "- #20 ") {
		t.Fatal("D3-6 21st entry leaked into short list")
	}
	page1 := Render("/" + strconv.Itoa(id) + "/entries")
	if !strings.Contains(page1, "- #0 ") || strings.Contains(page1, "- #20 ") {
		t.Fatal("D3-6 entries page 1 wrong")
	}
	if !strings.Contains(page1, "第 1 頁／共 2 頁") {
		t.Fatal("D3-6 entries page count wrong")
	}
	page2 := Render("/" + strconv.Itoa(id) + "/entries?page=2")
	if !strings.Contains(page2, "- #20 ") || !strings.Contains(page2, "第 2 頁／共 2 頁") {
		t.Fatal("D3-6 entries page 2 wrong")
	}
}

// D3-7：驗證分段——向量 B：前像 256、r = 3、seed 與 index 全對。
func TestD3T07VerifySegmentsCaseB(cur realm, t *testing.T) {
	d := runCase(cur, t, []int{3, 0, 1})
	sec := renderSection(Render(""), d.ID)
	if !strings.Contains(sec, "總長 256 bytes") {
		t.Fatal("D3-7 preimage length wrong")
	}
	if !strings.Contains(sec, "- uint32be(r)：4 bytes（r = 3）") {
		t.Fatal("D3-7 r segment wrong")
	}
	if !strings.Contains(sec, "- seed：6204fa73c65b51743d6a8d0f594699234ac53e925a81c45800ce2853ca3e9d8a") {
		t.Fatal("D3-7 seed wrong")
	}
	if !strings.Contains(sec, "- index = 5208010570143936055 % 3 = 1") {
		t.Fatal("D3-7 index formula wrong")
	}
}

// D3-8：單場頁 /<id> 只顯示該場。
func TestD3T08SingleDrawPage(cur realm, t *testing.T) {
	id1, _, _ := mkDraw(cur, t)
	id2, _, _ := mkDraw(cur, t)
	page := Render("/" + strconv.Itoa(id1))
	if !strings.Contains(page, "## #"+strconv.Itoa(id1)+" ") {
		t.Fatal("D3-8 single page missing draw 1")
	}
	if strings.Contains(page, "## #"+strconv.Itoa(id2)+" ") {
		t.Fatal("D3-8 single page leaked draw 2")
	}
}

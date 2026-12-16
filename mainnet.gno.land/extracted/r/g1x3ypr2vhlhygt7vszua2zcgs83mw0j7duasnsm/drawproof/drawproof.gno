// DrawProof — 可驗證抽獎開獎機 Realm（DRAFT，v7 規格）
// D1 草稿：名單 state＋報名／防重複／commitment＋編碼 helpers。
// Reveal／Draw 邏輯已按 v7 寫入，待 D2 以 *_test.gno 實跑確認。
// 移植說明（2026-12-09，gnodev 實跑）：本機 gno master 已無 std 套件，
// 故 std.Address → 內建 address、std.GetBlockTime() → time.Now()（區塊時間）、
// std.GetOrigCaller() → 跨域函式 cur realm＋cur.Previous().Address()。
// gnomod module path 的 g1 地址待 mimi 辦好 Adena 後填入（D4 部署前）。
package drawproof

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
	"time"
)

const domainTag = "drawproof/v2"

// maxEntries：單場報名人數硬上限（v7.1 Q4），防 Render 與 draw 迴圈 gas 爆。
const maxEntries = 500

// autoClose：v7.1 Q1。reveal／draw／extend 進來時，若已過報名截止且仍在
// Registration，先在內部翻成 Reveal（idempotent），免得沒人按 close
// 整場卡死。未過截止不翻，呼叫方仍按原狀態 revert。
func autoClose(d *Draw) {
	if d.Status == StatusRegistration && time.Now().After(d.RegDeadline) {
		d.Status = StatusReveal
	}
}

// extendOnce：r = 0 時的延長／流局。第一次到期延長一次，長度＝呼叫當下
// 的 revDl - regDl（T43：不用建立時的舊值，SetParams 改過 revDl 後要
// 用新值算），上限 24h；第二次到期仍 0 人則流局。呼叫方須已確認在
// Reveal 且已過 reveal 截止。
func extendOnce(d *Draw) {
	if d.ExtensionCount == 0 {
		ext := d.RevealDeadline.Sub(d.RegDeadline)
		if ext > 24*time.Hour {
			ext = 24 * time.Hour
		}
		d.RevealDeadline = d.RevealDeadline.Add(ext)
		d.ExtensionCount = 1
		return
	}
	d.Status = StatusCancelled
}

// ---- 狀態 ----

type Status int

const (
	StatusRegistration Status = iota // 報名中
	StatusReveal                    // reveal 中
	StatusDrawn                     // 已開獎
	StatusCancelled                 // 已流局
)

func (s Status) String() string {
	switch s {
	case StatusRegistration:
		return "Registration"
	case StatusReveal:
		return "Reveal"
	case StatusDrawn:
		return "Drawn"
	case StatusCancelled:
		return "Cancelled"
	default:
		return "Unknown"
	}
}

type Entry struct {
	Addr       address // 報名地址（報名順序，不重複）
	Commitment [32]byte // SHA-256(address + ":" + secret)
	Secret     []byte   // reveal 後公開的 secret（未 reveal 為 nil）
	Revealed   bool
}

type Draw struct {
	ID             int
	Title          string
	Creator        address
	WinnerCount    int // 本版只實作 1
	RegDeadline    time.Time
	RevealDeadline time.Time
	RevealPeriod   time.Duration // 原 reveal 期長度（延長用）
	ExtensionCount int
	Status         Status
	Entries        []*Entry
	Seed           [32]byte // 開獎後寫入
	Winner         address
	Drawn          bool
}

var (
	draws      []*Draw
	nextDrawID int = 1
)

// ---- 編碼 helpers（v7 寫死） ----

// uint32be 用移位自組。
func uint32be(n uint32) []byte {
	return []byte{byte(n >> 24), byte(n >> 16), byte(n >> 8), byte(n)}
}

// uint64be 用移位自組：取 hash 前 8 bytes 轉整數。
func uint64be(h []byte) uint64 {
	return uint64(h[0])<<56 | uint64(h[1])<<48 | uint64(h[2])<<40 | uint64(h[3])<<32 |
		uint64(h[4])<<24 | uint64(h[5])<<16 | uint64(h[6])<<8 | uint64(h[7])
}

// hexDecodeLower：secret／commitment 以小寫 hex 提交，decode 成 bytes。
func hexDecodeLower(s string) ([]byte, error) {
	if s != strings.ToLower(s) {
		return nil, errors.New("hex must be lowercase")
	}
	b, err := hex.DecodeString(s)
	if err != nil {
		return nil, err
	}
	return b, nil
}

func hexEncodeLower(b []byte) string {
	return hex.EncodeToString(b)
}

// commitment = SHA-256(address + ":" + secretBytes)，address 用 bech32 原字串。
// Gno 的 crypto/sha256 只有 Sum256，沒有 New()，故先拼 bytes 再一次雜湊。
func computeCommitment(addr address, secret []byte) [32]byte {
	data := append([]byte(addr.String()), []byte(":")...)
	data = append(data, secret...)
	return sha256.Sum256(data)
}

// buildPreimage：domain tag ∥ uint32be(m) ∥ 全體 commitment（報名順序）
// ∥ uint32be(r) ∥ 每個有效 reveal（報名順序：4-byte 長度 ∥ secret）。
func buildPreimage(d *Draw) []byte {
	m := len(d.Entries)
	revealed := revealedEntries(d)
	r := len(revealed)
	pre := []byte(domainTag)
	pre = append(pre, uint32be(uint32(m))...)
	for _, e := range d.Entries {
		pre = append(pre, e.Commitment[:]...)
	}
	pre = append(pre, uint32be(uint32(r))...)
	for _, e := range revealed {
		pre = append(pre, uint32be(uint32(len(e.Secret)))...)
		pre = append(pre, e.Secret...)
	}
	return pre
}

func revealedEntries(d *Draw) []*Entry {
	var out []*Entry
	for _, e := range d.Entries {
		if e.Revealed {
			out = append(out, e)
		}
	}
	return out
}

// computeSeed：seed = SHA-256(preimage)。
func computeSeed(d *Draw) [32]byte {
	return sha256.Sum256(buildPreimage(d))
}

// winnerIndex：index = uint64_be(SHA256(seed)[0:8]) % r，r 為有效 reveal 人數。
func winnerIndex(seed [32]byte, r int) int {
	h := sha256.Sum256(seed[:])
	return int(uint64be(h[:]) % uint64(r))
}

// ---- 交易 ----

// CreateDraw：開一場抽獎（v7.2 公開入口）。MsgCall 傳不進 time.Time，
// 故公開入口只吃秒數，截止時間在內部用區塊時間算出：
// regDl = now + regDurationSec；revDl = regDl + revealDurationSec。
// 兩個秒數各自檢查 60 <= sec <= 604800（7 天），超出即 revert，
// 訊息標明是哪個參數。
func CreateDraw(cur realm, title string, regDurationSec, revealDurationSec int64, winnerCount int) int {
	if winnerCount != 1 {
		panic("winnerCount must be 1")
	}
	if regDurationSec < 60 || regDurationSec > 604800 {
		panic("regDurationSec must be 60-604800")
	}
	if revealDurationSec < 60 || revealDurationSec > 604800 {
		panic("revealDurationSec must be 60-604800")
	}
	now := time.Now()
	regDl := now.Add(time.Duration(regDurationSec) * time.Second)
	revDl := regDl.Add(time.Duration(revealDurationSec) * time.Second)
	return createDraw(cur, title, regDl, revDl, winnerCount)
}

// createDraw：內部建立（v7.1 Q4 建立驗證保留在這裡）：winnerCount 必須是 1；
// 報名截止必須是未來時間；reveal 截止必須晚於報名截止。任一不符即 revert。
// 測試直接呼叫本函式，公開入口只算好兩個時間再轉進來。
func createDraw(cur realm, title string, regDeadline, revealDeadline time.Time, winnerCount int) int {
	if winnerCount != 1 {
		panic("winnerCount must be 1")
	}
	if !regDeadline.After(time.Now()) {
		panic("regDeadline must be in the future")
	}
	if !revealDeadline.After(regDeadline) {
		panic("revealDeadline must be after regDeadline")
	}
	d := &Draw{
		ID:             nextDrawID,
		Title:          title,
		Creator:        cur.Previous().Address(),
		WinnerCount:    winnerCount,
		RegDeadline:    regDeadline,
		RevealDeadline: revealDeadline,
		RevealPeriod:   revealDeadline.Sub(regDeadline),
		Status:         StatusRegistration,
	}
	nextDrawID++
	draws = append(draws, d)
	return d.ID
}

func getDraw(id int) *Draw {
	for _, d := range draws {
		if d.ID == id {
			return d
		}
	}
	panic("draw not found")
}

// Register：報名，交 commitment（小寫 hex，64 字元＝32 bytes）。
// 同一地址再次報名為覆蓋同一筆 commitment，不新增。截止前可改。
func Register(cur realm, id int, commitmentHex string) {
	d := getDraw(id)
	if d.Status != StatusRegistration {
		panic("not in registration")
	}
	if time.Now().After(d.RegDeadline) {
		panic("registration closed")
	}
	cb, err := hexDecodeLower(commitmentHex)
	if err != nil || len(cb) != 32 {
		panic("commitment must be 64-char lowercase hex")
	}
	var c [32]byte
	copy(c[:], cb)
	caller := cur.Previous().Address()
	for _, e := range d.Entries {
		if e.Addr == caller {
			e.Commitment = c // 覆蓋，不新增
			e.Secret = nil
			e.Revealed = false
			return
		}
	}
	if len(d.Entries) >= maxEntries {
		panic("draw is full")
	}
	d.Entries = append(d.Entries, &Entry{Addr: caller, Commitment: c})
}

// SetParams：公開入口（v7.2）。同 CreateDraw 的理由，公開入口只吃秒數：
// 新 reveal 截止 = 報名截止 + revealDurationSec（60 <= sec <= 604800）。
func SetParams(cur realm, id int, revealDurationSec int64) {
	if revealDurationSec < 60 || revealDurationSec > 604800 {
		panic("revealDurationSec must be 60-604800")
	}
	d := getDraw(id)
	setParams(cur, id, d.RegDeadline.Add(time.Duration(revealDurationSec)*time.Second))
}

// setParams：內部改參數（檢查保留在這裡）：僅開獎者、尚無人報名、
// 新 reveal 截止必須晚於報名截止。測試直接呼叫本函式。
func setParams(cur realm, id int, newRevealDeadline time.Time) {
	d := getDraw(id)
	if d.Status != StatusRegistration {
		panic("not in registration")
	}
	if cur.Previous().Address() != d.Creator {
		panic("only creator can change params")
	}
	if len(d.Entries) > 0 {
		panic("cannot change params after registration started")
	}
	if !newRevealDeadline.After(d.RegDeadline) {
		panic("revealDeadline must be after regDeadline")
	}
	d.RevealDeadline = newRevealDeadline
	d.RevealPeriod = newRevealDeadline.Sub(d.RegDeadline)
}

// Close：報名截止後把狀態翻成 Reveal。報名截止以區塊時間為準，
// 截止後任何 commit 一律 revert（Register 內已擋），close 只負責翻狀態。
// v7.2：第一參數 cur realm 不能省——沒有 realm 參數的函式是非 crossing，
// MsgCall 叫不動（錢包／gnoweb 都送不出去），D3 gnodev 實跑抓到。
func Close(cur realm, id int) {
	d := getDraw(id)
	if d.Status != StatusRegistration {
		panic("not in registration")
	}
	if !time.Now().After(d.RegDeadline) {
		panic("registration not ended yet")
	}
	d.Status = StatusReveal
}

// Reveal：公開 secret（小寫 hex），鏈上驗 SHA-256(address + ":" + secret)。
// 16 <= len(secret) <= 64，超出直接 revert。只看區塊時間。
// v7.1 Q1：已過報名截止仍在 Registration 時先內部 close 再 reveal。
// v7.1 Q3：同一地址第二次 reveal 即 revert，不可覆蓋（防重擲）。
func Reveal(cur realm, id int, secretHex string) {
	d := getDraw(id)
	autoClose(d)
	if d.Status != StatusReveal {
		panic("not in reveal")
	}
	if time.Now().After(d.RevealDeadline) {
		panic("reveal ended")
	}
	secret, err := hexDecodeLower(secretHex)
	if err != nil {
		panic("secret must be lowercase hex")
	}
	if len(secret) < 16 || len(secret) > 64 {
		panic("secret must be 16-64 bytes")
	}
	caller := cur.Previous().Address()
	for _, e := range d.Entries {
		if e.Addr == caller {
			if e.Revealed {
				panic("already revealed")
			}
			if computeCommitment(caller, secret) != e.Commitment {
				panic("secret does not match commitment")
			}
			e.Secret = secret
			e.Revealed = true
			return
		}
	}
	panic("not registered")
}

// Extend：reveal 期結束且 0 人 reveal 時，任何人可觸發延長一次或流局。
// v7.2：同 Close，第一參數 cur realm 是 crossing 必要條件。
// v7.1 Q1：仍在 Registration 且已過報名截止時先內部 close。
// 第一次到期：reveal 截止延一次（原 reveal 期長度，上限 24h）；
// 第二次到期仍 0 人：流局 Cancelled。r > 0 時呼叫即 revert。
func Extend(cur realm, id int) {
	d := getDraw(id)
	autoClose(d)
	if d.Status != StatusReveal {
		panic("not in reveal")
	}
	if !time.Now().After(d.RevealDeadline) {
		panic("reveal not ended yet")
	}
	if len(revealedEntries(d)) > 0 {
		panic("cannot extend: someone revealed")
	}
	extendOnce(d)
}

// RunDraw：reveal 期結束後任何人可觸發。r = 0 時不開獎：
// 第一次到期延長 reveal 期一次（長度＝原 reveal 期長度，上限 24h），
// 第二次到期仍為 0 則流局 Cancelled。
// v7.2：同 Close，第一參數 cur realm 是 crossing 必要條件。
// （原名 Draw，與 Draw struct 撞名，改名 RunDraw。）
func RunDraw(cur realm, id int) {
	d := getDraw(id)
	autoClose(d)
	if d.Status != StatusReveal {
		panic("not in reveal")
	}
	if !time.Now().After(d.RevealDeadline) {
		panic("reveal not ended yet")
	}
	r := len(revealedEntries(d))
	if r == 0 {
		extendOnce(d)
		return
	}
	seed := computeSeed(d)
	idx := winnerIndex(seed, r)
	d.Seed = seed
	d.Winner = revealedEntries(d)[idx].Addr
	d.Drawn = true
	d.Status = StatusDrawn
}

// ---- 查詢（Render／驗證頁用） ----

func GetDraw(id int) *Draw { return getDraw(id) }

func ListDraws() []*Draw { return draws }

// escapeHTML：標題寫進 Render 前轉義，防標題注入可執行標籤（T38）。
// D3 補 ` 與 |：反引號會把後面文字變程式碼區塊，| 會撐破 Markdown 表格。
func escapeHTML(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "\"", "&quot;")
	s = strings.ReplaceAll(s, "'", "&#39;")
	s = strings.ReplaceAll(s, "`", "&#96;")
	s = strings.ReplaceAll(s, "|", "&#124;")
	return s
}

// ---- D3：Render／驗證頁 ----

func findDraw(id int) *Draw {
	for _, d := range draws {
		if d.ID == id {
			return d
		}
	}
	return nil
}

// pad2：補零到兩位。
func pad2(n int) string {
	if n < 10 {
		return "0" + strconv.Itoa(n)
	}
	return strconv.Itoa(n)
}

// formatTaipei：區塊時間是 UTC，顯示時 +8h 並標 UTC+8 (Taipei)。
func formatTaipei(t time.Time) string {
	tp := t.Add(8 * time.Hour)
	return strconv.Itoa(tp.Year()) + "-" + pad2(int(tp.Month())) + "-" + pad2(tp.Day()) +
		" " + pad2(tp.Hour()) + ":" + pad2(tp.Minute()) + ":" + pad2(tp.Second()) + " UTC+8 (Taipei)"
}

// remainingText：倒數只供人看，不做判斷。按鈕能不能按、reveal 算不算，
// 一律由鏈上區塊時間決定（D3 清單 C.1）。
func remainingText(deadline time.Time) string {
	now := time.Now()
	if !now.Before(deadline) {
		return "已截止"
	}
	d := deadline.Sub(now)
	days := int(d.Hours()) / 24
	hours := int(d.Hours()) % 24
	mins := int(d.Minutes()) % 60
	secs := int(d.Seconds()) % 60
	if days > 0 {
		return "剩 " + strconv.Itoa(days) + " 天 " + strconv.Itoa(hours) + " 小時 " + strconv.Itoa(mins) + " 分"
	}
	if hours > 0 {
		return "剩 " + strconv.Itoa(hours) + " 小時 " + strconv.Itoa(mins) + " 分"
	}
	if mins > 0 {
		return "剩 " + strconv.Itoa(mins) + " 分"
	}
	return "剩 " + strconv.Itoa(secs) + " 秒"
}

// shortAddr：地址縮短顯示，前 10 碼＋後 4 碼。
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:10] + "…" + s[len(s)-4:]
}

// renderEntriesShort：名單區（報名順序）。只列前 20 筆＋總數，
// 完整名單另開 /<id>/entries 分頁（D3 清單 C.3）。
func renderEntriesShort(d *Draw) string {
	var b strings.Builder
	m := len(d.Entries)
	r := len(revealedEntries(d))
	b.WriteString("### 名單（報名順序）\n\n")
	b.WriteString("報名 " + strconv.Itoa(m) + " 人，有效 reveal " + strconv.Itoa(r) + " 人。\n\n")
	n := m
	if n > 20 {
		n = 20
	}
	for i := 0; i < n; i++ {
		e := d.Entries[i]
		b.WriteString("- #" + strconv.Itoa(i) + " " + shortAddr(e.Addr) + " commitment " + hexEncodeLower(e.Commitment[:])[:8])
		if e.Revealed {
			b.WriteString(" 已 reveal")
		} else if d.Status == StatusReveal {
			b.WriteString(" 未 reveal（失格風險）")
		} else {
			b.WriteString(" 未 reveal")
		}
		b.WriteString("\n")
	}
	if m > 20 {
		b.WriteString("\n僅顯示前 20 筆，共 " + strconv.Itoa(m) + " 筆。完整名單見 [全部名單](drawproof:" + strconv.Itoa(d.ID) + "/entries)。\n")
	}
	return b.String()
}

// renderResult：結果區，只在 Drawn 顯示。
func renderResult(d *Draw) string {
	var b strings.Builder
	rev := revealedEntries(d)
	r := len(rev)
	h := sha256.Sum256(d.Seed[:])
	u := uint64be(h[:])
	idx := winnerIndex(d.Seed, r)
	b.WriteString("### 結果\n\n")
	b.WriteString("- 中獎者：" + d.Winner.String() + "（報名順序 #" + strconv.Itoa(idx) + "）\n")
	b.WriteString("- seed：" + hexEncodeLower(d.Seed[:]) + "\n")
	b.WriteString("- uint64_be(SHA-256(seed))：" + strconv.FormatUint(u, 10) + "\n")
	b.WriteString("- index = " + strconv.FormatUint(u, 10) + " % " + strconv.Itoa(r) + " = " + strconv.Itoa(idx) + "\n")
	b.WriteString("- 有效 reveal " + strconv.Itoa(r) + " 人／報名總數 " + strconv.Itoa(len(d.Entries)) + " 人\n")
	return b.String()
}

// renderVerify：驗證區，只在 Drawn 顯示。前像分段＋每段長度，
// 「drawproof/v2」是 12 bytes（Gemini 12-10 抓的筆誤：清單寫 13 是錯的）。
func renderVerify(d *Draw) string {
	var b strings.Builder
	rev := revealedEntries(d)
	m := len(d.Entries)
	r := len(rev)
	pre := buildPreimage(d)
	b.WriteString("### 驗證（自己重算）\n\n")
	b.WriteString("1. 名單是報名截止當下那份（" + strconv.Itoa(m) + " 筆，截止後不可再報名）。\n")
	b.WriteString("2. 每個 secret 的 SHA-256(地址 + \":\" + secret) 與 commitment 對得上（見下列分段）。\n")
	b.WriteString("3. seed 照固定編碼算出：seed = SHA-256(前像)。\n")
	b.WriteString("4. 照公式重算中獎者：index = uint64_be(SHA-256(seed)[0:8]) % r。\n\n")
	b.WriteString("前像分段（總長 " + strconv.Itoa(len(pre)) + " bytes）：\n\n")
	b.WriteString("- \"drawproof/v2\"：12 bytes\n")
	b.WriteString("- uint32be(m)：4 bytes（m = " + strconv.Itoa(m) + "）\n")
	for i, e := range d.Entries {
		b.WriteString("- commitment #" + strconv.Itoa(i) + "：32 bytes，" + hexEncodeLower(e.Commitment[:]) + "\n")
	}
	b.WriteString("- uint32be(r)：4 bytes（r = " + strconv.Itoa(r) + "）\n")
	for i, e := range d.Entries {
		if e.Revealed {
			b.WriteString("- uint32be(len) ∥ secret（#" + strconv.Itoa(i) + "）：4 + " + strconv.Itoa(len(e.Secret)) + " bytes，secret = " + hexEncodeLower(e.Secret) + "\n")
		}
	}
	b.WriteString("\nseed：" + hexEncodeLower(d.Seed[:]) + "\n")
	return b.String()
}

// renderDrawCard：單場卡片（四區：規則／名單／結果／驗證），依狀態顯示。
func renderDrawCard(d *Draw) string {
	var b strings.Builder
	b.WriteString("## #" + strconv.Itoa(d.ID) + " " + escapeHTML(d.Title) + " (" + d.Status.String() + ")\n\n")
	b.WriteString("### 規則\n\n")
	b.WriteString("- 報名：交 commitment = SHA-256(地址 + \":\" + secret)，secret 16–64 bytes。\n")
	b.WriteString("- 報名截止後公開 secret（reveal），reveal 期結束後開獎。\n")
	b.WriteString("- 中獎者由所有有效 reveal 依報名順序算出：seed = SHA-256(前像)，index = uint64_be(SHA-256(seed)[0:8]) % r。\n")
	b.WriteString("- 開獎後結果不可改；開獎者與其他人權力相同，任何人可觸發 close 與開獎。\n\n")
	b.WriteString("報名截止：" + formatTaipei(d.RegDeadline) + "（倒數：" + remainingText(d.RegDeadline) + "，僅供參考，以區塊時間為準）\n")
	b.WriteString("Reveal 截止：" + formatTaipei(d.RevealDeadline) + "（倒數：" + remainingText(d.RevealDeadline) + "，僅供參考，以區塊時間為準）\n\n")
	b.WriteString(renderEntriesShort(d))
	b.WriteString("\n")
	switch d.Status {
	case StatusDrawn:
		b.WriteString(renderResult(d))
		b.WriteString("\n")
		b.WriteString(renderVerify(d))
	case StatusCancelled:
		b.WriteString("### 流局\n\n")
		b.WriteString("- 流局（0 人 reveal）\n")
		b.WriteString("- 報名 " + strconv.Itoa(len(d.Entries)) + " 人、commitment " + strconv.Itoa(len(d.Entries)) + " 個、延長次數 " + strconv.Itoa(d.ExtensionCount) + "\n")
	}
	b.WriteString("\n### 操作\n\n")
	b.WriteString("Demo 六步（開抽獎 → 三地址報名 → 截止 → reveal → 開獎 → 驗證）全部可在本頁連結完成，不需 CLI。按鈕能不能按由鏈上區塊時間決定。\n\n")
	switch d.Status {
	case StatusRegistration:
		b.WriteString("- [開一場抽獎 CreateDraw](drawproof$help&func=CreateDraw)\n")
		b.WriteString("- [報名 Register（交 commitment）](drawproof$help&func=Register)\n")
		b.WriteString("- [關閉報名 Close（報名截止後）](drawproof$help&func=Close)\n")
		b.WriteString("- [改 reveal 截止 SetParams（僅開獎者、無人報名時）](drawproof$help&func=SetParams)\n")
	case StatusReveal:
		b.WriteString("- [公開 secret Reveal](drawproof$help&func=Reveal)\n")
		b.WriteString("- [開獎 RunDraw（reveal 截止後）](drawproof$help&func=RunDraw)\n")
		b.WriteString("- [延長／流局 Extend（0 人 reveal 且已到期）](drawproof$help&func=Extend)\n")
	}
	return b.String()
}

// renderEntriesPage：完整名單分頁，每頁 20 筆。
func renderEntriesPage(id int, page int) string {
	d := findDraw(id)
	if d == nil {
		return "# DrawProof\n\n找不到這場抽獎。\n"
	}
	m := len(d.Entries)
	perPage := 20
	pages := (m + perPage - 1) / perPage
	if pages < 1 {
		pages = 1
	}
	if page > pages {
		page = pages
	}
	var b strings.Builder
	b.WriteString("# #" + strconv.Itoa(d.ID) + " " + escapeHTML(d.Title) + " — 全部名單\n\n")
	b.WriteString("報名 " + strconv.Itoa(m) + " 人，第 " + strconv.Itoa(page) + " 頁／共 " + strconv.Itoa(pages) + " 頁。\n\n")
	start := (page - 1) * perPage
	end := start + perPage
	if end > m {
		end = m
	}
	for i := start; i < end; i++ {
		e := d.Entries[i]
		b.WriteString("- #" + strconv.Itoa(i) + " " + e.Addr.String() + " commitment " + hexEncodeLower(e.Commitment[:]))
		if e.Revealed {
			b.WriteString(" 已 reveal")
		} else if d.Status == StatusReveal {
			b.WriteString(" 未 reveal（失格風險）")
		}
		b.WriteString("\n")
	}
	b.WriteString("\n")
	if page > 1 {
		b.WriteString("[上一頁](?page=" + strconv.Itoa(page-1) + ") ")
	}
	if page < pages {
		b.WriteString("[下一頁](?page=" + strconv.Itoa(page+1) + ") ")
	}
	b.WriteString("[回抽獎頁](..)\n")
	return b.String()
}

func Render(path string) string {
	// gnoweb 傳進來的 path 是冒號後那段（例 ":2"、":2/entries?page=2"、""），
	// 前面的 "/" 或 ":" 先去掉再路由。
	path = strings.TrimLeft(path, "/:")
	if path != "" {
		rest := path
		// 完整名單：/<id>/entries?page=N
		if i := strings.Index(rest, "/entries"); i >= 0 {
			if id, err := strconv.Atoi(rest[:i]); err == nil {
				page := 1
				if qi := strings.Index(rest, "?page="); qi >= 0 {
					if p, err := strconv.Atoi(rest[qi+6:]); err == nil && p >= 1 {
						page = p
					}
				}
				return renderEntriesPage(id, page)
			}
		}
		// 單場：/<id>
		if id, err := strconv.Atoi(rest); err == nil {
			if d := findDraw(id); d != nil {
				return "# DrawProof — 可驗證抽獎\n\n" + renderDrawCard(d)
			}
			return "# DrawProof\n\n找不到這場抽獎。\n"
		}
	}
	// 首頁：全部場次。
	var b strings.Builder
	b.WriteString("# DrawProof — 可驗證抽獎\n\n")
	b.WriteString("每場抽獎：報名交 commitment、截止後 reveal、reveal 期結束開獎，中獎者由所有有效 reveal 依報名順序算出，開獎後不可改。\n\n")
	for _, d := range draws {
		b.WriteString(renderDrawCard(d))
		b.WriteString("\n")
	}
	return b.String()
}

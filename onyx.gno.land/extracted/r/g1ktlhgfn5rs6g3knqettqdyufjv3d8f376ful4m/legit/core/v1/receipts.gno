// Package core is Legit's commercial trust realm: receipts (the shared
// primitive), goods, recalls, levies, payees and invoices.
package core

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/codeproof/v1"
)

const (
	KindPurchase   = "purchase"
	KindLevy       = "levy"
	KindInvoice    = "invoice"
	KindRepayment  = "repayment"
	KindRefund     = "refund"
	KindAdvance    = "advance"
	KindCorrection = "correction"

	SettleOnchain  = "onchain"
	SettleAttested = "attested"

	StatusValid     = "valid"
	StatusRefunded  = "refunded"
	StatusDisputed  = "disputed"
	StatusCorrected = "corrected"
	StatusRevoked   = "revoked"

	CoolingBlocks = 17280
	pageSize      = 20
	maxText       = 64
)

// Receipt is the shared primitive. See CLAUDE.md section 6.2.
type Receipt struct {
	ID          string
	Kind        string
	Settlement  string
	Issuer      address
	PayerAddr   address // set only for onchain settlement
	PayerRef    string
	Amount      int64
	Denom       string
	Label       string
	PurposeHash string
	Ref         string
	Zone        string
	Height      int64
	Status      string
	Links       string
	CodeHash    string
}

var (
	receipts   avl.Tree // pad(seq) -> Receipt
	byIssuer   avl.Tree // issuer|pad(seq) -> id
	receiptSeq int
)

func fail(code string) { panic("legit: " + code) }

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 12 {
		s = "0" + s
	}
	return s
}

func sha(s string) string {
	h := sha256.Sum256([]byte(s))
	return hex.EncodeToString(h[:])
}

func caller(cur realm) address { return cur.Previous().Address() }

// requireDirectUser guards payable entry points (security guide 5.5): the
// caller must be an EOA calling directly, so OriginSend equals what landed here.
func requireDirectUser(cur realm) {
	if !cur.Previous().IsUserCall() {
		fail("NOT_ALLOWED")
	}
}

// requireExactUgnot requires exactly amt ugnot and no other denom.
func requireExactUgnot(amt int64) {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf("ugnot") != amt {
		fail("WRONG_AMOUNT")
	}
}

func forward(cur realm, to address, amt int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amt}})
}

func validName(s string) bool {
	if len(s) == 0 || len(s) > maxText {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			return false
		}
	}
	return true
}

func validID(s string) bool {
	if len(s) == 0 || len(s) > 32 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
			return false
		}
	}
	return true
}

func validCode(s string) bool { // reason codes: A-Z0-9_ up to 32
	if len(s) == 0 || len(s) > 32 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_') {
			return false
		}
	}
	return true
}

func optHash(s string) bool { return s == "" || codeproof.IsHashHex(s) }

// addReceipt stores a receipt, fills ID/Height/Status, and returns its id.
func addReceipt(r Receipt) string {
	receiptSeq++
	r.ID = "R" + strconv.Itoa(receiptSeq)
	r.Height = runtime.ChainHeight()
	if r.Status == "" {
		r.Status = StatusValid
	}
	receipts.Set(pad(receiptSeq), r)
	byIssuer.Set(string(r.Issuer)+"|"+pad(receiptSeq), r.ID)
	bumpStats(r)
	chain.Emit("ReceiptIssued", "id", r.ID, "kind", r.Kind, "settlement", r.Settlement, "issuer", string(r.Issuer), "zone", r.Zone)
	return r.ID
}

func receiptKey(id string) (string, bool) {
	if len(id) < 2 || id[0] != 'R' {
		return "", false
	}
	n, err := strconv.Atoi(id[1:])
	if err != nil || n < 1 {
		return "", false
	}
	return pad(n), true
}

func getReceipt(id string) (Receipt, bool) {
	k, ok := receiptKey(id)
	if !ok {
		return Receipt{}, false
	}
	v := receipts.Get(k)
	if v == nil {
		return Receipt{}, false
	}
	return v.(Receipt), true
}

func setReceipt(r Receipt) {
	k, _ := receiptKey(r.ID)
	receipts.Set(k, r)
}

// ---------- receipt reads (free for any app) ----------

// Receipt returns a copy of the receipt. Found is false for unknown ids.
func GetReceipt(id string) (Receipt, bool) { return getReceipt(id) }

// ReceiptStatus returns the status string or "UNKNOWN".
func ReceiptStatus(id string) string {
	r, ok := getReceipt(id)
	if !ok {
		return "UNKNOWN"
	}
	return r.Status
}

// ReceiptsByIssuer lists receipt ids newest first, 20 per page (page from 0, max 50).
func ReceiptsByIssuer(addr address, page int) string {
	if page < 0 || page > 50 {
		return ""
	}
	skip := page * pageSize
	out := ""
	n := 0
	byIssuer.ReverseIterate(string(addr)+"|", string(addr)+"}", func(k string, v any) bool {
		if skip > 0 {
			skip--
			return false
		}
		if n >= pageSize {
			return true
		}
		n++
		out += v.(string) + "\n"
		return false
	})
	return out
}

func ReceiptCount() int { return receiptSeq }

type IssuerStat struct {
	Count    int
	Onchain  int
	Attested int
	Ugnot    int64
}

var issuerStats avl.Tree // issuer -> IssuerStat

func bumpStats(r Receipt) {
	var st IssuerStat
	if v := issuerStats.Get(string(r.Issuer)); v != nil {
		st = v.(IssuerStat)
	}
	st.Count++
	if r.Settlement == SettleOnchain {
		st.Onchain++
		if r.Kind != KindRefund && r.Denom == "ugnot" {
			st.Ugnot += r.Amount
		}
	} else {
		st.Attested++
	}
	issuerStats.Set(string(r.Issuer), st)
}

// IssuerTotals returns "count=N|onchain=N|attested=N|ugnot=N" (ugnot = on-chain receipts excluding refunds).
func IssuerTotals(addr address) string {
	var st IssuerStat
	if v := issuerStats.Get(string(addr)); v != nil {
		st = v.(IssuerStat)
	}
	return ufmt.Sprintf("count=%d|onchain=%d|attested=%d|ugnot=%d", st.Count, st.Onchain, st.Attested, st.Ugnot)
}

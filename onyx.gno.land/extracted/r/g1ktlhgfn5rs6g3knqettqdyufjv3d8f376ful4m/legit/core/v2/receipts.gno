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
	"strings"
	"time"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/codeproof/v1"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/registry/v1"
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

	// Time windows use block time, not block counts: measured blocks are ~3.7-3.9s,
	// so a fixed block count would not be the promised 24 hours.
	CoolingSeconds = 86400
	pageSize       = 20
	maxText        = 64
	fanout         = 8 // small tree nodes keep the first write to each tree cheap
)

// Receipt is the shared primitive every module writes or reads.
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
	Time        int64  // block time, unix seconds
	Via         string // integrator realm path when paid through PayFor
}

var (
	receipts   = bptree.NewBPTreeN(fanout) // pad(seq) -> encoded Receipt
	lastByZone = bptree.NewBPTreeN(fanout) // payer|zone -> latest on-chain receipt id
	byIssuer   = bptree.NewBPTreeN(fanout) // issuer|pad(seq) -> true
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

func now() int64 { return time.Now().Unix() }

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
	r.Time = now()
	if r.Status == "" {
		r.Status = StatusValid
	}
	receipts.Set(pad(receiptSeq), encode(r))
	byIssuer.Set(string(r.Issuer)+"|"+pad(receiptSeq), true)
	bumpStats(r)
	if r.PayerAddr != "" && r.Zone != "" && (r.Kind == KindInvoice || r.Kind == KindLevy || r.Kind == KindRepayment) {
		lastByZone.Set(string(r.PayerAddr)+"|"+r.Zone, r.ID)
	}
	chain.Emit("ReceiptIssued", "id", r.ID, "kind", r.Kind, "settlement", r.Settlement, "issuer", string(r.Issuer), "zone", r.Zone)
	return r.ID
}

// Receipts are stored as one string: a stored struct costs about five times the storage
// deposit. Fields never contain sep, because every text input rejects control characters.
const sep = "\x1f"

func encode(r Receipt) string {
	return strings.Join([]string{
		r.ID, r.Kind, r.Settlement, string(r.Issuer), string(r.PayerAddr), r.PayerRef,
		strconv.FormatInt(r.Amount, 10), r.Denom, r.Label, r.PurposeHash, r.Ref, r.Zone,
		strconv.FormatInt(r.Height, 10), r.Status, r.Links, r.CodeHash, strconv.FormatInt(r.Time, 10), r.Via,
	}, sep)
}

func atoi64(s string) int64 {
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil {
		panic(err)
	}
	return n
}

func decode(s string) Receipt {
	f := strings.Split(s, sep)
	if len(f) != 18 {
		fail("CORRUPT_RECEIPT")
	}
	return Receipt{
		ID: f[0], Kind: f[1], Settlement: f[2], Issuer: address(f[3]), PayerAddr: address(f[4]), PayerRef: f[5],
		Amount: atoi64(f[6]), Denom: f[7], Label: f[8], PurposeHash: f[9], Ref: f[10], Zone: f[11],
		Height: atoi64(f[12]), Status: f[13], Links: f[14], CodeHash: f[15], Time: atoi64(f[16]), Via: f[17],
	}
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
	return decode(v.(string)), true
}

func setReceipt(r Receipt) {
	k, _ := receiptKey(r.ID)
	receipts.Set(k, encode(r))
}

// ---------- receipt reads (free for any app) ----------

// Receipt returns a copy of the receipt. Found is false for unknown ids.
// @public
func GetReceipt(id string) (Receipt, bool) { return getReceipt(id) }

// ReceiptStatus returns the status string or "UNKNOWN".
// @public
func ReceiptStatus(id string) string {
	r, ok := getReceipt(id)
	if !ok {
		return "UNKNOWN"
	}
	return r.Status
}

// ReceiptsByIssuer lists receipt ids newest first, 20 per page (page from 0, max 50).
// @public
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
		seq, _ := strconv.Atoi(k[len(k)-12:])
		out += "R" + strconv.Itoa(seq) + "\n"
		return false
	})
	return out
}

// LastReceipt returns the payer's latest on-chain receipt id in a zone if it is
// still valid or disputed, and its block time. Used to gate community boards.
// @public
func LastReceipt(payer address, zone string) (string, int64) {
	v := lastByZone.Get(string(payer) + "|" + zone)
	if v == nil {
		return "", 0
	}
	r, _ := getReceipt(v.(string))
	if r.Status == StatusRefunded || r.Status == StatusRevoked {
		return "", 0
	}
	return r.ID, r.Time
}

// ReceiptCount returns how many receipts exist.
// @public
func ReceiptCount() int { return receiptSeq }

type IssuerStat struct {
	Count    int
	Onchain  int
	Attested int
	Ugnot    int64
	Paid     int // on-chain invoice and levy payments
	Refunds  int
	Disputes int
	SelfDeal int
}

var issuerStats = bptree.NewBPTreeN(fanout) // issuer -> IssuerStat

func issuerStat(a address) IssuerStat {
	if v := issuerStats.Get(string(a)); v != nil {
		return v.(IssuerStat)
	}
	return IssuerStat{}
}

// SelfDealing reports whether payer and issuer belong to the same registered
// party: the same address, or actors under the same issuer.
// @public
func SelfDealing(payer, issuer address) bool {
	if payer == issuer {
		return true
	}
	p := registry.IssuerOf(payer)
	return p != "" && p == registry.IssuerOf(issuer)
}

func bumpStats(r Receipt) {
	st := issuerStat(r.Issuer)
	st.Count++
	if r.Settlement == SettleOnchain {
		st.Onchain++
	} else {
		st.Attested++
	}
	switch r.Kind {
	case KindInvoice, KindLevy:
		if r.Settlement == SettleOnchain {
			st.Paid++
			st.Ugnot += r.Amount // wugnot is 1:1 with ugnot
			if SelfDealing(r.PayerAddr, r.Issuer) {
				st.SelfDeal++
			}
		}
	case KindRepayment:
		st.Ugnot += r.Amount
	case KindRefund:
		st.Refunds++
	}
	issuerStats.Set(string(r.Issuer), st)
}

// IssuerTotals returns "count=N|onchain=N|attested=N|ugnot=N" (ugnot = gross
// on-chain payments received; refunds and corrections are not netted off).
// @public
func IssuerTotals(addr address) string {
	st := issuerStat(addr)
	return ufmt.Sprintf("count=%d|onchain=%d|attested=%d|ugnot=%d", st.Count, st.Onchain, st.Attested, st.Ugnot)
}

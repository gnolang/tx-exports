package core

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/codeproof/v1"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/registry/v1"
)

type Levy struct {
	Zone   string
	ID     string
	Name   string
	Amount int64 // ugnot
	Label  string
	Period string // D, W or M
	Office address
}

var (
	levies     = bptree.NewBPTreeN(fanout) // zone|id -> Levy
	levyByName = bptree.NewBPTreeN(fanout) // zone|name -> id
	levyPaid   = bptree.NewBPTreeN(fanout) // zone|id|payerRef|periodKey -> receipt id
)

func levyKey(zone, id string) string { return zone + "|" + id }

func getLevy(zone, id string) (Levy, bool) {
	v := levies.Get(levyKey(zone, id))
	if v == nil {
		return Levy{}, false
	}
	return v.(Levy), true
}

func digits(s string) (int, bool) {
	if len(s) == 0 {
		return 0, false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
	}
	n, err := strconv.Atoi(s)
	return n, err == nil
}

// validPeriodKey checks "D:YYYYMMDD", "W:YYYYWW" or "M:YYYYMM" against the levy period letter.
func validPeriodKey(period, key string) bool {
	if len(key) < 3 || key[1] != ':' || key[:1] != period {
		return false
	}
	body := key[2:]
	n, ok := digits(body)
	if !ok {
		return false
	}
	switch period {
	case "D":
		return len(body) == 8 && validDate(n)
	case "W":
		return len(body) == 6 && n/100 >= 2000 && n/100 <= 2200 && n%100 >= 1 && n%100 <= 53
	case "M":
		return len(body) == 6 && n/100 >= 2000 && n/100 <= 2200 && n%100 >= 1 && n%100 <= 12
	}
	return false
}

// ApproveLevy registers a levy. Only an active office issuer for that zone.
// @auth the zone's office
func ApproveLevy(cur realm, zone, levyID, name string, amountUgnot int64, label, period string) {
	by := caller(cur)
	if !registry.IsIssuer(by, registry.KindOffice) || registry.IssuerZone(by) != zone {
		fail("NOT_ALLOWED")
	}
	if !validID(levyID) || !validName(name) || !validName(label) {
		fail("BAD_INPUT")
	}
	if amountUgnot <= 0 {
		fail("BAD_AMOUNT")
	}
	if period != "D" && period != "W" && period != "M" {
		fail("BAD_PERIOD")
	}
	if levies.Has(levyKey(zone, levyID)) || levyByName.Has(zone+"|"+name) {
		fail("EXISTS")
	}
	levies.Set(levyKey(zone, levyID), Levy{Zone: zone, ID: levyID, Name: name, Amount: amountUgnot, Label: label, Period: period, Office: by})
	levyByName.Set(zone+"|"+name, levyID)
	chain.Emit("LevyApproved", "zone", zone, "levy", levyID, "amount", strconv.FormatInt(amountUgnot, 10))
}

func paidKey(zone, levyID, payerRef, periodKey string) string {
	return zone + "|" + levyID + "|" + payerRef + "|" + periodKey
}

// paidKeyOf rebuilds the paid-index key of a levy receipt (Ref is zone|levy|period).
func paidKeyOf(r Receipt) (string, bool) {
	if r.PayerRef == "" {
		return "", false
	}
	p := strings.Split(r.Ref, "|")
	if len(p) != 3 {
		return "", false
	}
	return paidKey(p[0], p[1], r.PayerRef, p[2]), true
}

func checkLevyInput(zone, levyID, payerRef, periodKey string) Levy {
	lv, ok := getLevy(zone, levyID)
	if !ok {
		fail("UNKNOWN_LEVY")
	}
	if !codeproof.IsHashHex(payerRef) {
		fail("BAD_PAYER_REF")
	}
	if !validPeriodKey(lv.Period, periodKey) {
		fail("BAD_PERIOD_KEY")
	}
	if v := levyPaid.Get(paidKey(zone, levyID, payerRef, periodKey)); v != nil {
		fail("ALREADY_PAID|" + v.(string))
	}
	return lv
}

// RecordCash records a cash payment as an attested receipt. Authorised collectors only.
// @auth active collector of the zone
func RecordCash(cur realm, zone, levyID, payerRef, periodKey, codeHashHex string) {
	by := caller(cur)
	if !registry.IsCollector(by, zone) {
		fail("NOT_ALLOWED")
	}
	lv := checkLevyInput(zone, levyID, payerRef, periodKey)
	if !codeproof.IsHashHex(codeHashHex) {
		fail("BAD_CODE_HASH")
	}
	id := addReceipt(Receipt{
		Kind: KindLevy, Settlement: SettleAttested, Issuer: by, PayerRef: payerRef,
		Amount: 0, Denom: "NGN", Label: lv.Label, PurposeHash: sha("legit/levy|" + zone + "|" + levyID),
		Ref: zone + "|" + levyID + "|" + periodKey, Zone: zone, CodeHash: codeHashHex,
	})
	levyPaid.Set(paidKey(zone, levyID, payerRef, periodKey), id)
}

// PayLevy pays a levy on-chain. The funds are forwarded to the collector's active payee
// in the same transaction. The double-payment check runs before any transfer.
// @auth anyone
// @payable
func PayLevy(cur realm, zone, levyID, payerRef, periodKey string, collectorAddr address) {
	requireDirectUser(cur)
	if !registry.IsCollector(collectorAddr, zone) {
		fail("BAD_COLLECTOR")
	}
	lv := checkLevyInput(zone, levyID, payerRef, periodKey)
	requireExactUgnot(lv.Amount)
	payee := PayeeOf(collectorAddr)
	if payee == "" {
		fail("NO_PAYEE")
	}
	// effects first
	id := addReceipt(Receipt{
		Kind: KindLevy, Settlement: SettleOnchain, Issuer: collectorAddr, PayerAddr: caller(cur), PayerRef: payerRef,
		Amount: lv.Amount, Denom: "ugnot", Label: lv.Label, PurposeHash: sha("legit/levy|" + zone + "|" + levyID),
		Ref: zone + "|" + levyID + "|" + periodKey, Zone: zone,
	})
	levyPaid.Set(paidKey(zone, levyID, payerRef, periodKey), id)
	// interaction last
	forward(cur, payee, lv.Amount)
}

// IsApproved reports whether a levy with that name is approved in the zone.
// @public
func IsApproved(zone, name string) bool { return levyByName.Has(zone + "|" + name) }

// Paid returns the receipt id for a levy period payment, or "".
// @public
func Paid(zone, levyID, payerRef, periodKey string) string {
	if v := levyPaid.Get(paidKey(zone, levyID, payerRef, periodKey)); v != nil {
		return v.(string)
	}
	return ""
}

// LevyInfo returns a copy of a levy.
// @public
func LevyInfo(zone, levyID string) (Levy, bool) { return getLevy(zone, levyID) }

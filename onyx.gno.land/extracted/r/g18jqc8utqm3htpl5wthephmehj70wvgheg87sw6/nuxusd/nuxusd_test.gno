package nuxusd

import "testing"

func TestIntegerBounds(t *testing.T) {
 if valued(maxCollateral,maxPrice) != 8_000_000*unit { t.Fatal("max collateral math") }
 if valued(1_500_000, 3) != 4 { t.Fatal("collateral value must round down") }
 if positive("0001", debtCap) != 1 { t.Fatal("decimal integer parsing") }
 for _, s := range []string{"", "0", "-1", "+1", "1.5", " 1", "5000000001","9999999999999999"} {
  func() {
   defer func() { if recover() == nil { t.Fatal("invalid amount accepted: "+s) } }()
   positive(s,debtCap)
  }()
 }
}

func TestExpiryBoundary(t *testing.T) {
 priorP, priorT := price,updatedAt
 defer func(){price,updatedAt = priorP,priorT}()
 price, updatedAt = 50_000, 1234
 if freshPrice(1234+maxAge) != price { t.Fatal("last fresh block not accepted") }
 for _, ts := range []int64{1233, 1235+maxAge} {
  func() {
   defer func(){if recover()==nil { t.Fatal("unexpected accepted timestamp") }}()
   freshPrice(ts)
  }()
 }
}

func TestPartialLiquidation(t *testing.T) {
 v:=position{Collateral:300*unit, Debt:100*unit}
 burn,out,loss:=liquidationQuote(v,500_000,20*unit)
 if burn!=20*unit || out!=42*unit || loss!=0 { t.Fatal("wrong partial liquidation quote") }
}

func TestUnderwaterAccounting(t *testing.T) {
 v:=position{Collateral:300*unit, Debt:100*unit}
 burn,out,loss:=liquidationQuote(v,250_000,100*unit)
 if burn!=71_428_571 || out!=300*unit || loss!=28_571_429 || burn+loss!=v.Debt { t.Fatal("wrong underwater liquidation accounting") }
}

func TestLargeAmountQuote(t *testing.T) {
 v:=position{Collateral:80_000*unit, Debt:debtCap}
 burn,out,loss:=liquidationQuote(v,100_000,debtCap)
 if burn!=debtCap || out!=52_500*unit || loss!=0 { t.Fatal("wrong maximum burn quote") }
}

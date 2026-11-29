package consumer

import (
	"testing"

	"gno.land/r/g1xdvx88nmds9lt0wx4yp5fvcpm59se3tngs4jwg/v3/oracle"
)

func TestReadPriceSignature(t *testing.T) {
	price, updatedAt, ok := ReadPrice("BTC")
	oPrice, oUpdatedAt, oOk := oracle.PriceGNOT("BTC")
	if price != oPrice || updatedAt != oUpdatedAt || ok != oOk {
		t.Fatalf("ReadPrice mismatch with oracle.PriceGNOT")
	}
}

package shares

import "testing"

func TestCompleteSetsAndInvalidRounding(t *testing.T) {
	account := address("holder")
	book := NewLedger()
	book.MintSets(10)
	book.Credit(account, Yes, 4)
	book.Credit(account, No, 5)
	book.Debit(account, Yes, 1)
	book.Debit(account, No, 1)
	book.BurnSets(1)
	if !book.Conserved(6, 5) {
		t.Fatal("reserve accounting lost a complete set")
	}
	book.Resolve(ResInvalid)
	if book.Payout(account) != 3 || book.Payout(account) != 0 || !book.EverHeld(account) {
		t.Fatal("invalid payout must round down once and retain holder history")
	}
}

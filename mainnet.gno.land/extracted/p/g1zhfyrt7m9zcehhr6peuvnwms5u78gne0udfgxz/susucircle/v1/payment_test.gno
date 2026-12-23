package susucircle

import (
	"chain"
	"testing"
)

func TestCheckPayment(t *testing.T) {
	const want int64 = 500_000
	tests := []struct {
		name string
		sent chain.Coins
		err  error
	}{
		{"exact", chain.Coins{{Denom: "ugnot", Amount: want}}, nil},
		{"nothing", nil, ErrNoPayment},
		{"empty coins", chain.Coins{}, ErrNoPayment},
		{"one ugnot short", chain.Coins{{Denom: "ugnot", Amount: want - 1}}, ErrWrongAmount},
		{"one ugnot over", chain.Coins{{Denom: "ugnot", Amount: want + 1}}, ErrWrongAmount},
		{"double", chain.Coins{{Denom: "ugnot", Amount: 2 * want}}, ErrWrongAmount},
		{"zero amount", chain.Coins{{Denom: "ugnot", Amount: 0}}, ErrWrongAmount},
		{"other denom", chain.Coins{{Denom: "uatom", Amount: want}}, ErrWrongDenom},
		{"extra denom", chain.Coins{{Denom: "uatom", Amount: 1}, {Denom: "ugnot", Amount: want}}, ErrWrongDenom},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if got := CheckPayment(tc.sent, want); got != tc.err {
				t.Errorf("CheckPayment(%v) = %v, want %v", tc.sent, got, tc.err)
			}
		})
	}
}

func TestCheckNoPayment(t *testing.T) {
	if err := CheckNoPayment(nil); err != nil {
		t.Errorf("no coins: got %v", err)
	}
	if err := CheckNoPayment(chain.Coins{{Denom: "ugnot", Amount: 1}}); err != ErrUnexpectedSend {
		t.Errorf("stray coins: got %v, want ErrUnexpectedSend", err)
	}
}

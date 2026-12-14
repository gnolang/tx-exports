package payments

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/grc20/v0"
)

// Receipt is a value, not a capability to a ledger, teller or request store.
type Receipt struct {
	payer address
	payee address
	merchant address
	amount uint64
	memo string
	height int64
}

func (r Receipt) Payer() address { return r.payer }
func (r Receipt) Payee() address { return r.payee }
func (r Receipt) Merchant() address { return r.merchant }
func (r Receipt) Amount() uint64 { return r.amount }
func (r Receipt) Memo() string { return r.memo }
func (r Receipt) Height() int64 { return r.height }

// Checkout is non-crossing: forward the consuming realm's own captured cur.
// The consumer stores its one-time request status and must not accept a request
// or token supplied by the payer. No interface callbacks execute with its cur.
func Checkout(_ int, rlm realm, request Request, token *grc20.Token) (Receipt, string) {
	if !rlm.IsCurrent() || rlm.PkgPath() == "" { return Receipt{}, ErrRealm }
	if len(unsafe.OriginSend()) != 0 { return Receipt{}, ErrNativeSend }
	if code := request.ValidateAt(runtime.ChainHeight()); code != "" { return Receipt{}, code }
	if token == nil || token.ID() != IMDTokenID || token.GetDecimals() != 6 {
		return Receipt{}, ErrToken
	}
	payer := rlm.Previous().Address()
	if !payer.IsValid() { return Receipt{}, ErrRealm }
	if payer == request.Payee() { return Receipt{}, ErrSelfPayment }
	amount := int64(request.Amount())
	if token.BalanceOf(payer) < amount { return Receipt{}, ErrBalance }
	if token.Allowance(payer, rlm.Address()) < amount { return Receipt{}, ErrAllowance }
	if token.BalanceOf(request.Payee()) > int64(MaxAmount)-amount { return Receipt{}, ErrOverflow }
	if err := token.RealmTeller(0, rlm).TransferFrom(0, rlm, payer, request.Payee(), amount); err != nil {
		return Receipt{}, ErrTransfer
	}
	receipt := Receipt{payer: payer, payee: request.Payee(), merchant: rlm.Address(), amount: request.Amount(), memo: request.Memo(), height: runtime.ChainHeight()}
	chain.Emit("imd_payment", "token", IMDTokenKey, "merchant", string(receipt.Merchant()),
		"payer", string(receipt.Payer()), "payee", string(receipt.Payee()),
		"amount", strconv.FormatUint(receipt.Amount(), 10), "memo", receipt.Memo(),
		"height", strconv.FormatInt(receipt.Height(), 10), "expires_at", strconv.FormatInt(request.ExpiresAt(), 10))
	return receipt, ""
}

package payments

import "unicode/utf8"

const IMDRealm = "gno.land/r/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/imd/v1"
const IMDTokenKey = IMDRealm + ".IMD"
const IMDTokenID = IMDTokenKey + ".0000000"
const MaxAmount uint64 = 1<<63 - 1
const MaxMemoBytes = 160

// Request has only immutable scalar values. A copy exposes no spend authority.
type Request struct {
	amount uint64
	memo string
	expiresAt int64
	payee address
}

func NewRequest(amount uint64, memo string, expiresAt int64, payee address) (Request, string) {
	request := Request{amount: amount, memo: memo, expiresAt: expiresAt, payee: payee}
	if code := request.validate(); code != "" {
		return Request{}, code
	}
	return request, ""
}

func (r Request) Amount() uint64 { return r.amount }
func (r Request) Memo() string { return r.memo }
func (r Request) ExpiresAt() int64 { return r.expiresAt }
func (r Request) Payee() address { return r.payee }

func (r Request) validate() string {
	if r.amount == 0 || r.amount > MaxAmount { return ErrAmount }
	if len(r.memo) > MaxMemoBytes || !utf8.ValidString(r.memo) { return ErrMemo }
	for i := 0; i < len(r.memo); i++ {
		if r.memo[i] < 32 || r.memo[i] == 127 { return ErrMemo }
	}
	if !r.payee.IsValid() { return ErrPayee }
	if r.expiresAt <= 0 { return ErrExpiry }
	return ""
}

// ValidateAt uses an exclusive expiry: height == ExpiresAt is already expired.
func (r Request) ValidateAt(height int64) string {
	if code := r.validate(); code != "" { return code }
	if height < 0 { return ErrExpiry }
	if height >= r.expiresAt { return ErrExpired }
	return ""
}

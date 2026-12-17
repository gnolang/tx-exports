package comped

import (
	"strconv"
	"time"
)

// Mode is how a covered call is paid.
type Mode int

const (
	// ModeGrant: the realm sends GNOT to the user, who signs the call.
	ModeGrant Mode = iota
	// ModeCosign: the sponsor signs first and pays the fee in the same tx.
	ModeCosign
)

func (m Mode) String() string {
	if m == ModeGrant {
		return "grant"
	}
	return "co-sign"
}

// Call describes the user's call the sponsor is asked to cover. In co-sign
// mode the relayer declares it and checks it against the real message before
// it signs; the realm cannot see the other messages of its transaction.
type Call struct {
	PkgPath   string // realm path, e.g. gno.land/r/<ns>/tavernbook
	Func      string // function name
	Send      int64  // ugnot attached to the user's call
	IsRun     bool   // a MsgRun script
	IsAddPkg  bool   // a package deploy
	GasWanted int64  // gas the fee is computed from
	Deposit   int64  // storage deposit in ugnot, from simulation
	ArgsBytes int    // total size of the call's arguments in bytes
	MsgCount  int    // number of user messages in the tx (co-sign)
}

// Key returns "pkgpath.Func".
func (c Call) Key() string { return c.PkgPath + "." + c.Func }

// Request is one ask for coverage.
type Request struct {
	Mode        Mode
	User        address
	Identity    string // hashed identity from a voucher, or the address
	Call        Call
	Amount      int64 // ugnot the sponsor would spend: fee + deposit
	UserBalance int64 // the user's ugnot balance before the grant
	Budget      int64 // the realm's ugnot balance
	Now         time.Time
	Height      int64
	Voucher     *Voucher // nil when none was given
}

// Code names a refusal reason. Codes are stable: they appear on the public
// ledger and in client errors.
type Code string

const (
	CodePaused          Code = "paused"
	CodeBreaker         Code = "breaker_open"
	CodeCallNotAllowed  Code = "call_not_allowed"
	CodeCoinsAttached   Code = "coins_attached"
	CodeNotPlainCall    Code = "not_plain_call"
	CodeTooManyMsgs     Code = "too_many_messages"
	CodeGasCap          Code = "gas_over_cap"
	CodeDepositCap      Code = "deposit_over_cap"
	CodeArgsTooLarge    Code = "args_too_large"
	CodeAmountNotExact  Code = "amount_not_exact"
	CodeGrantCap        Code = "grant_over_cap"
	CodeIdentityWindow  Code = "identity_window_budget"
	CodeIdentityTotal   Code = "identity_lifetime_budget"
	CodeCooldown        Code = "cooldown"
	CodeRateLimit       Code = "rate_limit"
	CodeProjectWindow   Code = "project_window_budget"
	CodeProjectTotal    Code = "project_total_budget"
	CodeReserveFloor    Code = "reserve_floor"
	CodeNotNewUser      Code = "not_new_user"
	CodeNotFirstTime    Code = "not_first_time"
	CodeBlocked         Code = "blocked"
	CodeVoucherMissing  Code = "voucher_missing"
	CodeVoucherInvalid  Code = "voucher_invalid"
	CodeVoucherExpired  Code = "voucher_expired"
	CodeVoucherMismatch Code = "voucher_mismatch"
	CodeOpenGrant       Code = "grant_already_open"
	CodeStruckOut       Code = "struck_out"
)

// Refusal is returned by a Rule that says no.
type Refusal struct {
	Code   Code
	Rule   string
	Detail string
}

func (r *Refusal) Error() string {
	if r.Detail == "" {
		return "comped: refused: " + string(r.Code)
	}
	return "comped: refused: " + string(r.Code) + ": " + r.Detail
}

func refuse(code Code, rule, detail string) *Refusal {
	return &Refusal{Code: code, Rule: rule, Detail: detail}
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

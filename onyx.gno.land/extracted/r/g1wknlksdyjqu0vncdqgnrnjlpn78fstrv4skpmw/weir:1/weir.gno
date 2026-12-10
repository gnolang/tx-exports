package weir

// Weir — withdrawals that reserve the funds when they are requested and are
// released by a cooldown that belongs to the request, not to the clock.
//
// Four choices decide whether a cooldown means anything, and each is reversed in
// a copy of this realm as an injected defect, with a test that must go red:
//
//   * the ready height is fixed when the request is made. If it were computed
//     from the current height at the moment of withdrawal, the wait would never
//     end: every block that passes pushes the earliest moment one block further
//     away. A cooldown defined that way is a lock with no key.
//   * the amount still available to request is recomputed from the unpaid rows
//     (held minus the sum of open requests), never kept in a running counter. A
//     counter that is decremented on payout and incremented on request drifts
//     the first time either path is missed, and the drift is invisible until a
//     withdrawal fails.
//   * a request may not exceed what is available at the moment it is made.
//     Otherwise the last requesters are paid with money already promised to the
//     earlier ones, and "open requests never exceed the held amount" — the one
//     invariant the vault exists to keep — is broken silently.
//   * a paid request leaves the open set. Left in, it reserves the same money
//     twice and the vault ends up holding funds nobody can withdraw.
//
// The vault does not move real coins: it is a book. Deposits are credited by the
// caller's address and withdrawals mark a request paid, so the subject under
// test is the reservation arithmetic rather than a coin transfer.

import (
	"strconv"

	"chain/runtime"
)

// Cooldown is the number of blocks a request must wait before it can be paid.
const Cooldown = 10

// Reservation is one reservation of funds.
type Reservation struct {
	ID      int64
	Owner   string
	Amount  int64
	ReadyAt int64
	Paid    bool
}

// Vault is one ledger of credits and reservations.
type Vault struct {
	ID   string
	Held int64
	Next int64
	Reqs []Reservation
}

var vaults []Vault

func findV(id string) int {
	for i := 0; i < len(vaults); i++ {
		if vaults[i].ID == id {
			return i
		}
	}
	return -1
}

func mustV(id string) int {
	i := findV(id)
	if i < 0 {
		panic("weir: no such vault: " + id)
	}
	return i
}

func reqIndex(v *Vault, reqID int64) int {
	for j := 0; j < len(v.Reqs); j++ {
		if v.Reqs[j].ID == reqID {
			return j
		}
	}
	return -1
}

// Open creates an empty vault.
func Open(cur realm, id string) {
	if id == "" {
		panic("weir: empty vault id")
	}
	if findV(id) >= 0 {
		panic("weir: that vault already exists: " + id)
	}
	vaults = append(vaults, Vault{ID: id})
}

// Deposit credits the vault. The credit is a book entry: no coins move here.
func Deposit(cur realm, id string, amount int64) {
	i := mustV(id)
	if amount <= 0 {
		panic("weir: deposit must be positive")
	}
	vaults[i].Held = vaults[i].Held + amount
}

// Request reserves amount for the caller. The ready height is fixed here, from
// the height at which the request is made, and never recomputed.
func Request(cur realm, id string, amount int64) int64 {
	i := mustV(id)
	if amount <= 0 {
		panic("weir: request must be positive")
	}
	if amount > available(&vaults[i]) {
		panic("weir: requested more than is available")
	}
	vaults[i].Next = vaults[i].Next + 1
	reqID := vaults[i].Next
	vaults[i].Reqs = append(vaults[i].Reqs, Reservation{
		ID:      reqID,
		Owner:   cur.Previous().Address().String(),
		Amount:  amount,
		ReadyAt: runtime.ChainHeight() + Cooldown,
	})
	return reqID
}

// Withdraw pays a mature request. The owner is the only caller allowed, the
// height must have arrived, and a paid request leaves the open set.
func Withdraw(cur realm, id string, reqID int64) {
	i := mustV(id)
	j := reqIndex(&vaults[i], reqID)
	if j < 0 {
		panic("weir: no such request")
	}
	who := cur.Previous().Address().String()
	if vaults[i].Reqs[j].Owner != who {
		panic("weir: only the owner may withdraw")
	}
	if vaults[i].Reqs[j].Paid {
		panic("weir: already paid")
	}
	if runtime.ChainHeight() < vaults[i].Reqs[j].ReadyAt {
		panic("weir: the cooldown has not elapsed")
	}
	vaults[i].Held = vaults[i].Held - vaults[i].Reqs[j].Amount
	vaults[i].Reqs[j].Paid = true
}

// ---- reads, all computed from the rows -------------------------------------

// Pending is the sum of the requests that are still open.
func Pending(id string) int64 {
	i := findV(id)
	if i < 0 {
		return 0
	}
	var s int64
	for j := 0; j < len(vaults[i].Reqs); j++ {
		if !vaults[i].Reqs[j].Paid {
			s = s + vaults[i].Reqs[j].Amount
		}
	}
	return s
}

// Available is what a new request may reserve, recomputed on every call.
func Available(id string) int64 {
	i := findV(id)
	if i < 0 {
		return 0
	}
	return available(&vaults[i])
}

func available(v *Vault) int64 {
	var open int64
	for j := 0; j < len(v.Reqs); j++ {
		if !v.Reqs[j].Paid {
			open = open + v.Reqs[j].Amount
		}
	}
	return v.Held - open
}

func VaultCount() int { return len(vaults) }

func Exists(id string) bool { return findV(id) >= 0 }

func At(i int) string {
	if i < 0 || i >= len(vaults) {
		return ""
	}
	return vaults[i].ID
}

func Held(id string) int64 {
	i := findV(id)
	if i < 0 {
		return 0
	}
	return vaults[i].Held
}

func RequestCount(id string) int {
	i := findV(id)
	if i < 0 {
		return 0
	}
	return len(vaults[i].Reqs)
}

// OpenCount is the number of requests that are neither paid nor... paid.
func OpenCount(id string) int {
	i := findV(id)
	if i < 0 {
		return 0
	}
	n := 0
	for j := 0; j < len(vaults[i].Reqs); j++ {
		if !vaults[i].Reqs[j].Paid {
			n++
		}
	}
	return n
}

func AmountOf(id string, reqID int64) int64 {
	i := findV(id)
	if i < 0 {
		return 0
	}
	j := reqIndex(&vaults[i], reqID)
	if j < 0 {
		return 0
	}
	return vaults[i].Reqs[j].Amount
}

func ReadyAtOf(id string, reqID int64) int64 {
	i := findV(id)
	if i < 0 {
		return 0
	}
	j := reqIndex(&vaults[i], reqID)
	if j < 0 {
		return 0
	}
	return vaults[i].Reqs[j].ReadyAt
}

func OwnerOf(id string, reqID int64) string {
	i := findV(id)
	if i < 0 {
		return ""
	}
	j := reqIndex(&vaults[i], reqID)
	if j < 0 {
		return ""
	}
	return vaults[i].Reqs[j].Owner
}

func IsPaid(id string, reqID int64) bool {
	i := findV(id)
	if i < 0 {
		return false
	}
	j := reqIndex(&vaults[i], reqID)
	if j < 0 {
		return false
	}
	return vaults[i].Reqs[j].Paid
}

// Ready reports whether a request's own cooldown has elapsed. It compares the
// stored ready height to the chain height; it never recomputes the ready height.
func Ready(id string, reqID int64) bool {
	i := findV(id)
	if i < 0 {
		return false
	}
	j := reqIndex(&vaults[i], reqID)
	if j < 0 {
		return false
	}
	if vaults[i].Reqs[j].Paid {
		return false
	}
	return runtime.ChainHeight() >= vaults[i].Reqs[j].ReadyAt
}

// Render is the markdown view gnoweb shows.
func Render(path string) string {
	s := "# Weir\n\nWithdrawals that reserve funds on request and unlock after a cooldown fixed at request time.\n\n"
	if len(vaults) == 0 {
		return s + "No vaults yet.\n"
	}
	for i := 0; i < len(vaults); i++ {
		v := vaults[i]
		s += "## " + v.ID + "\n\n"
		s += "| field | value |\n|---|---|\n"
		s += "| held | " + strconv.FormatInt(v.Held, 10) + " |\n"
		s += "| open requests | " + strconv.Itoa(OpenCount(v.ID)) + " |\n"
		s += "| reserved | " + strconv.FormatInt(Pending(v.ID), 10) + " |\n"
		s += "| available | " + strconv.FormatInt(available(&v), 10) + " |\n\n"
		for j := 0; j < len(v.Reqs); j++ {
			r := v.Reqs[j]
			state := "open"
			if r.Paid {
				state = "paid"
			}
			s += "- #" + strconv.FormatInt(r.ID, 10) + " " + r.Owner + " " +
				strconv.FormatInt(r.Amount, 10) + " ready at " +
				strconv.FormatInt(r.ReadyAt, 10) + " (" + state + ")\n"
		}
		s += "\n"
	}
	return s
}

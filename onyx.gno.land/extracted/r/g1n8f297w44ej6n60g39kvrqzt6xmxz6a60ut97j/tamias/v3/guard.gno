package tamias

import (
	"chain"
	"chain/banker"
	"math"
	"strconv"
)

// enter is the first line of every crossing function. It returns who called
// and the realm's own address.
func enter(cur realm) (caller, self address) {
	if !cur.IsCurrent() {
		panic("tamias: not the current realm")
	}
	return cur.Previous().Address(), cur.Address()
}

func mustOwner(j *Job, caller address) {
	if caller != j.Owner {
		panic("tamias: only the job owner can do this")
	}
}

// mustOpen refuses any change to a closed job (Bursar F-10).
func mustOpen(j *Job) {
	if j.Status == Closed {
		panic("tamias: " + JobClosedReason)
	}
}

// mustParty checks an address that will be an agent, payee or approver. The
// realm itself is never allowed (Bursar F-05).
func mustParty(a, self address, what string) {
	if !a.IsValid() {
		panic("tamias: invalid " + what + " address")
	}
	if a == self {
		panic("tamias: the realm cannot be a " + what)
	}
}

// mustText bounds a label and keeps it on one printable line.
func mustText(s string, max int, what string) {
	if len(s) > max {
		panic("tamias: " + what + " longer than " + strconv.Itoa(max))
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			panic("tamias: " + what + " has a control character")
		}
	}
}

// mustName checks an op id or a category name: 1-64 of [A-Za-z0-9._:-].
func mustName(s, what string) {
	if len(s) == 0 || len(s) > maxText {
		panic("tamias: " + what + " must be 1-64 characters")
	}
	for _, r := range s {
		ok := r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' ||
			r == '.' || r == '_' || r == ':' || r == '-'
		if !ok {
			panic("tamias: " + what + " may only use letters, digits and . _ : -")
		}
	}
}

func addChecked(a, b int64) int64 {
	if b > 0 && a > math.MaxInt64-b {
		panic("tamias: amount overflow")
	}
	return a + b
}

// send moves coins out of the realm. It is always the last step of a call,
// after every record is written; a failure reverts the whole transaction.
func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{denom, amount}})
}

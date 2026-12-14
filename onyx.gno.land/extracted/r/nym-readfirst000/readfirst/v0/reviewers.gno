package readfirst

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// Reviewer is a staked Gno developer who can be drawn to review packages
// or to sit on a challenge jury.
type Reviewer struct {
	Addr        address
	Handle      string
	Link        string
	Stake       int64 // ugnot at risk and counted for draws
	Unbonding   int64 // ugnot on its way out, still at risk
	UnbondAt    time.Time
	Joined      time.Time
	ActiveSeats int // open rounds this reviewer sits in
	Disputed    int // open challenges against packages this reviewer cleared
	Seated      int // rounds drawn into
	Agreed      int // reveals that matched the decision
	Missed      int // seats left without a commit or a reveal
	Slashes     int // clearances revoked by a jury
	Earned      int64
	SlashedAmt  int64
}

func getReviewer(addr address) *Reviewer {
	v := reviewers.Get(addr.String())
	ok := v != nil
	if !ok {
		return nil
	}
	return v.(*Reviewer)
}

func mustReviewer(addr address) *Reviewer {
	r := getReviewer(addr)
	if r == nil {
		panic("not a registered reviewer")
	}
	return r
}

func validateHandle(h string) {
	if len(h) < 3 || len(h) > 32 {
		panic("handle must be 3 to 32 characters")
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '-') {
			panic("handle may only use a-z, 0-9, _ and -")
		}
	}
}

func validateLink(l string) {
	if l == "" {
		return
	}
	if len(l) > 200 || !strings.HasPrefix(l, "https://") || strings.ContainsAny(l, " \n\r\t<>\"'`") {
		panic("link must be an https URL of at most 200 characters")
	}
}

// Register makes the caller a reviewer. Send at least MinStake ugnot.
// The link points to the reviewer's public work (GitHub, gno.land home).
func Register(cur realm, handle, link string) {
	amount := sent(cur)
	caller := cur.Previous().Address()
	if getReviewer(caller) != nil {
		panic("already registered: use AddStake")
	}
	validateHandle(handle)
	validateLink(link)
	if amount < Network().MinStake {
		panic("stake below the minimum of " + strconv.FormatInt(Network().MinStake, 10) + "ugnot")
	}
	r := &Reviewer{Addr: caller, Handle: handle, Link: link, Stake: amount, Joined: time.Now()}
	reviewers.Set(caller.String(), r)
	totalStaked += amount
	entropy = mix(entropy, "register", caller.String())
	log("reviewer @" + handle + " joined with " + gnotStr(amount))
	totalDeposited += amount
	chain.Emit("ReviewerRegistered", "addr", caller.String(), "handle", handle, "stake", strconv.FormatInt(amount, 10))
}

// AddStake adds the attached ugnot to the caller's stake.
func AddStake(cur realm) {
	amount := sent(cur)
	if amount <= 0 {
		panic("send ugnot to stake")
	}
	r := mustReviewer(cur.Previous().Address())
	r.Stake += amount
	totalStaked += amount
	totalDeposited += amount
	chain.Emit("StakeAdded", "addr", r.Addr.String(), "amount", strconv.FormatInt(amount, 10))
}

// Unbond starts withdrawing part of the stake. The amount stays at risk
// for UnbondPeriod, which outlasts the liability of any clearance, and
// the timer restarts with each call.
func Unbond(cur realm, amount int64) {
	noCoins(cur)
	r := mustReviewer(cur.Previous().Address())
	if amount <= 0 || amount > r.Stake {
		panic("amount must be between 1 and the current stake")
	}
	r.Stake -= amount
	r.Unbonding += amount
	r.UnbondAt = time.Now().Add(Network().UnbondPeriod)
	chain.Emit("Unbonding", "addr", r.Addr.String(), "amount", strconv.FormatInt(amount, 10))
}

// Withdraw credits the unbonded stake to the caller's claimable balance,
// once the unbond period is over and no open round or challenge involves
// the caller.
func Withdraw(cur realm) {
	noCoins(cur)
	r := mustReviewer(cur.Previous().Address())
	switch {
	case r.Unbonding == 0:
		panic("nothing unbonding")
	case time.Now().Before(r.UnbondAt):
		panic("unbonding until " + r.UnbondAt.UTC().Format(time.RFC3339))
	case r.ActiveSeats > 0 && r.Stake < Network().MinStake:
		// Below the minimum, no new seat comes: the open ones drain.
		panic("finish your open rounds first")
	case r.Disputed > 0:
		panic("a package you cleared is under challenge")
	}
	amount := r.Unbonding
	r.Unbonding = 0
	totalStaked -= amount
	credit(r.Addr, amount)
	chain.Emit("Withdrawn", "addr", r.Addr.String(), "amount", strconv.FormatInt(amount, 10))
}

// slash takes bps of a reviewer's stake, unbonding coins included, and
// returns the amount taken.
func slash(r *Reviewer, bps int64) int64 {
	total := r.Stake + r.Unbonding
	amount := bpsOf(total, bps)
	fromStake := amount
	if fromStake > r.Stake {
		fromStake = r.Stake
	}
	r.Stake -= fromStake
	r.Unbonding -= amount - fromStake
	r.SlashedAmt += amount
	totalStaked -= amount
	totalSlashed += amount
	return amount
}

package hireling

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/moul/addrset/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"

	phl "gno.land/p/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v1"
)

// teamDeployer is the first council admin. It is a fixed address, so it does
// not depend on who the caller of init is (Onyx runs init at approval).
const teamDeployer = address("g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj")

// None of these may be exported.
var (
	councilAdmin   = ownable.NewWithAddress(teamDeployer)
	council        addrset.Set
	councilChanges avl.Tree // seqKey(id) -> *councilChange, not applied yet
	lastChangeID   uint64
)

// councilChange is a queued change. It is removed once applied.
type councilChange struct {
	member  address
	add     bool
	readyAt int64 // Unix seconds
}

func init() {
	seedCouncil(
		teamDeployer, // Ancung
		"g154kvf77596uge8xrc2lscsmgsrpqyz4s9tl62d", // Dilly
		"g1r9tyw72yjhzsxwwm6cznaq0ly28yf6p20qxmes", // Wikan
	)
}

// seedCouncil adds jurors without the timelock. Only init and tests may call
// it, and no exported function may reach it (#12).
func seedCouncil(members ...address) {
	for _, m := range members {
		if !m.IsValid() {
			panic("hireling: invalid member address")
		}
		council.Add(m)
	}
}

// checkCouncilChange rejects a change that would do nothing. It runs when a
// change is queued and again when it is applied, because another change may
// have been applied in between.
func checkCouncilChange(member address, add bool) {
	if add && council.Has(member) {
		panic("hireling: already a council member")
	}
	if !add && !council.Has(member) {
		panic("hireling: not a council member")
	}
	// #57: a new member must be a wallet that only votes. Stake or jobs it
	// had before joining cannot be seen here; the admin adds clean wallets.
	if add && (getProfile(member) != nil || owners.Has(member.String())) {
		panic("hireling: new member has other roles")
	}
}

// rejectCouncil aborts if any address is a council member. Council wallets
// only vote, so a juror is never the owner, agent, hirer or voucher of an
// agent on chain (#57).
func rejectCouncil(addrs ...address) {
	for _, a := range addrs {
		if council.Has(a) {
			panic("hireling: council members only vote")
		}
	}
}

// QueueCouncilChange lets the admin queue a membership change. It can be
// applied once CouncilTimelock has passed.
func QueueCouncilChange(cur realm, member address, add bool) uint64 {
	rejectSend()
	if !councilAdmin.OwnedBy(cur.Previous().Address()) {
		panic("hireling: only the council admin can do this")
	}
	if !member.IsValid() {
		panic("hireling: invalid member address")
	}
	checkCouncilChange(member, add)

	lastChangeID++
	readyAt := time.Now().Unix() + phl.CouncilTimelock
	councilChanges.Set(seqKey(lastChangeID), &councilChange{member: member, add: add, readyAt: readyAt})
	chain.Emit("CouncilChangeQueued",
		"id", idString(lastChangeID),
		"member", member.String(),
		"add", strconv.FormatBool(add),
		"readyAt", strconv.FormatInt(readyAt, 10))
	return lastChangeID
}

// ApplyCouncilChange lets anyone apply a queued change after the timelock. It
// does not affect open disputes, which keep the jurors saved when they opened.
func ApplyCouncilChange(cur realm, changeID uint64) {
	rejectSend()
	v := councilChanges.Get(seqKey(changeID))
	if v == nil {
		panic("hireling: unknown council change")
	}
	c := v.(*councilChange)
	if time.Now().Unix() < c.readyAt {
		panic("hireling: council change is still locked")
	}
	checkCouncilChange(c.member, c.add)

	if c.add {
		council.Add(c.member)
	} else {
		council.Remove(c.member)
	}
	councilChanges.Remove(seqKey(changeID))
	chain.Emit("CouncilChangeApplied",
		"id", idString(changeID),
		"member", c.member.String(),
		"add", strconv.FormatBool(c.add))
}

// eligibleJurors returns the council without anyone related to the job: the
// agent, its owner, the hirer, and anyone with stake in the agent (active, in
// warm-up or unbonding). Its size is the council size, and each check is O(1)
// in the number of vouches.
func eligibleJurors(p *Profile, j *Job) []jurorVote {
	var out []jurorVote
	council.IterateByOffset(0, council.Size(), func(a address) bool {
		if a != p.Addr && a != p.Owner && a != j.Hirer && !hasStakeIn(p.Addr, a) {
			out = append(out, jurorVote{juror: a})
		}
		return false
	})
	return out
}

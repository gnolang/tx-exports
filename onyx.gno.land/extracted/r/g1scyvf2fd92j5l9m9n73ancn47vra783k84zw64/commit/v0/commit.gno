// Package commit is group habit accountability with stakes.
//
// Step 1: invite-only groups, staking in GNOT, and a full refund when a group
// does not reach the minimum size. Check-ins and settlement are not written yet,
// so stakes in a group that DOES start cannot be withdrawn from this version.
package commit

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe" // only for OriginSend; callers are checked with cur
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	denom = "ugnot"

	minStake int64 = 100000        // 0.1 GNOT
	maxStake int64 = 1000000000000 // 1,000,000 GNOT; keeps pot sums far from overflow

	minMembers = 3
	maxMembers = 10

	maxNameLen = 50

	maxJoinMinutes     int64 = 7 * 24 * 60   // 7 days
	maxDurationMinutes int64 = 365 * 24 * 60 // 1 year
)

type member struct {
	addr     address
	joined   bool // has paid the stake
	refunded bool
}

type group struct {
	id      int
	name    string
	stake   int64     // ugnot each member pays
	startAt int64     // unix seconds; joining closes here
	endAt   int64     // unix seconds
	members []*member // creator first, then invitees
}

var (
	groups avl.Tree // zero-padded id -> *group
	lastID int
)

// CreateGroup makes an invite-only group. The ugnot sent with the call becomes
// the stake every member must pay, and counts as the creator's own stake.
//
// invitees is a comma-separated list of addresses. joinMinutes is how long
// friends have to join; the habit then runs for durationMinutes.
func CreateGroup(cur realm, name string, invitees string, joinMinutes int64, durationMinutes int64) int {
	stake := receivedStake(cur)
	creator := cur.Previous().Address()

	name = strings.TrimSpace(name)
	if name == "" || len(name) > maxNameLen {
		panic("name must be 1 to " + strconv.Itoa(maxNameLen) + " bytes")
	}
	if stake < minStake || stake > maxStake {
		panic("stake must be between " + formatGNOT(minStake) + " and " + formatGNOT(maxStake))
	}
	if joinMinutes < 1 || joinMinutes > maxJoinMinutes {
		panic("joinMinutes must be between 1 and " + strconv.FormatInt(maxJoinMinutes, 10))
	}
	if durationMinutes < 1 || durationMinutes > maxDurationMinutes {
		panic("durationMinutes must be between 1 and " + strconv.FormatInt(maxDurationMinutes, 10))
	}

	members := []*member{{addr: creator, joined: true}}
	for _, raw := range strings.Split(invitees, ",") {
		addr := address(strings.TrimSpace(raw))
		if !addr.IsValid() {
			panic("invalid invitee address: " + strconv.Quote(string(addr)))
		}
		for _, m := range members {
			if m.addr == addr {
				panic("address listed twice (you are added automatically): " + string(addr))
			}
		}
		if len(members) == maxMembers {
			panic("a group has at most " + strconv.Itoa(maxMembers) + " members")
		}
		members = append(members, &member{addr: addr})
	}
	if len(members) < minMembers {
		panic("invite at least " + strconv.Itoa(minMembers-1) + " friends")
	}

	now := time.Now().Unix()
	lastID++
	g := &group{
		id:      lastID,
		name:    name,
		stake:   stake,
		startAt: now + joinMinutes*60,
		endAt:   now + joinMinutes*60 + durationMinutes*60,
		members: members,
	}
	groups.Set(key(g.id), g)

	chain.Emit("GroupCreated", "id", strconv.Itoa(g.id), "creator", creator.String())
	return g.id
}

// Join pays the stake for an invited address. Send exactly the group's stake.
func Join(cur realm, id int) {
	sent := receivedStake(cur)
	caller := cur.Previous().Address()

	g := mustGroup(id)
	m := g.find(caller)
	if m == nil {
		panic("you are not invited to this group")
	}
	if m.joined {
		panic("you already joined")
	}
	if time.Now().Unix() >= g.startAt {
		panic("joining is closed")
	}
	if sent != g.stake {
		panic("send exactly " + strconv.FormatInt(g.stake, 10) + denom)
	}

	m.joined = true
	chain.Emit("Joined", "id", strconv.Itoa(id), "member", caller.String())
}

// Refund returns the caller's stake when joining closed with too few members.
func Refund(cur realm, id int) {
	mustBeCurrent(cur)
	// Coins attached here would be stuck in the realm, so refuse them.
	if len(unsafe.OriginSend()) != 0 {
		panic("do not send coins with Refund")
	}
	caller := cur.Previous().Address()

	g := mustGroup(id)
	if g.status(time.Now().Unix()) != statusFailed {
		panic("refunds only open when a group fails to reach " + strconv.Itoa(minMembers) + " members")
	}
	m := g.find(caller)
	if m == nil || !m.joined {
		panic("you have no stake in this group")
	}
	if m.refunded {
		panic("already refunded")
	}

	// Record first, pay second.
	m.refunded = true
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), caller, chain.Coins{{denom, g.stake}})
	chain.Emit("Refunded", "id", strconv.Itoa(id), "member", caller.String())
}

// mustBeCurrent rejects a realm value that is not the live one for this call.
func mustBeCurrent(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
}

// receivedStake returns the ugnot that actually arrived with this call.
// The two checks belong together: only for a direct user call is the
// OriginSend amount guaranteed to have been paid to this realm.
func receivedStake(cur realm) int64 {
	mustBeCurrent(cur)
	if !cur.Previous().IsUserCall() {
		panic("call this directly from your wallet (maketx call)")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom {
		panic("send your stake in " + denom + " only")
	}
	return sent[0].Amount
}

const (
	statusOpen   = "open for joining"
	statusActive = "active"
	statusEnded  = "ended"
	statusFailed = "not enough members"
)

func (g *group) status(now int64) string {
	switch {
	case now < g.startAt:
		return statusOpen
	case g.joinedCount() < minMembers:
		return statusFailed
	case now < g.endAt:
		return statusActive
	default:
		return statusEnded
	}
}

func (g *group) find(addr address) *member {
	for _, m := range g.members {
		if m.addr == addr {
			return m
		}
	}
	return nil
}

func (g *group) joinedCount() int {
	n := 0
	for _, m := range g.members {
		if m.joined {
			n++
		}
	}
	return n
}

// pot is the total currently held for this group.
func (g *group) pot() int64 {
	var total int64
	for _, m := range g.members {
		if m.joined && !m.refunded {
			total += g.stake
		}
	}
	return total
}

func mustGroup(id int) *group {
	v := groups.Get(key(id))
	if v == nil {
		panic("no such group: " + strconv.Itoa(id))
	}
	return v.(*group)
}

func key(id int) string {
	s := strconv.Itoa(id)
	if len(s) < 10 {
		s = strings.Repeat("0", 10-len(s)) + s
	}
	return s
}

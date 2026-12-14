package kitty

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// AddMember adds someone to a kitty (or back, after Leave). Only the creator
// and admins can add members. New members start at zero, are included in
// later "everyone" splits only, and show as "invited" until they Confirm.
func AddMember(cur realm, id int, member, nickname string) {
	noSend()
	k := mustGet(id)
	by := k.mustManage(cur.Previous().Address())
	k.mustBeOpen()
	k.join(by, normAddr(member), nickname)
	k.member(normAddr(member)).Invited = true
}

// Approve adds someone who asked to join (by nickname or address). Creator
// or admins. If the nickname asked for has been taken by a member in the
// meantime, the person joins without one and can pick another with
// SetNickname.
func Approve(cur realm, id int, who string) {
	noSend()
	k := mustGet(id)
	by := k.mustManage(cur.Previous().Address())
	k.mustBeOpen()
	r := k.findRequest(who)
	nick := r.Nickname
	if m := k.byNickname(nick); m != nil && m.Addr != r.Addr {
		nick = ""
	}
	k.join(by, r.Addr, nick)
}

// Decline removes a join request without adding the person. Creator or admins.
func Decline(cur realm, id int, who string) {
	noSend()
	k := mustGet(id)
	k.mustManage(cur.Previous().Address())
	r := k.findRequest(who)
	k.dropRequest(r.Addr)
	chain.Emit("JoinDeclined", "id", strconv.Itoa(id), "member", string(r.Addr))
}

// RequestJoin asks to be added to a kitty. Share the kitty's link with your
// group: anyone can ask, and the creator or an admin approves with one click
// from the kitty page. With open join on (SetOpenJoin), you join at once.
// nickname is optional and follows SetNickname's rules; it is reserved for
// you while the request is pending.
func RequestJoin(cur realm, id int, nickname string) {
	noSend()
	k := mustGet(id)
	k.mustBeOpen()
	caller := cur.Previous().Address()
	m := k.member(caller) // a member who left can ask to come back
	if m != nil && !m.Left {
		fail("you are already a member of kitty %d", id)
	}
	nickname = normNick(nickname)
	if k.OpenJoin && m == nil {
		// Coming back after leaving always needs approval, so one address
		// cannot fill the log by joining and leaving over and over.
		k.join(caller, caller, nickname)
		return
	}
	if k.request(caller) != nil {
		fail("you already asked to join kitty %d", id)
	}
	if len(k.Pending) >= MaxPending {
		fail("kitty %d has %d open join requests; ask the creator to review them", id, MaxPending)
	}
	if m == nil && len(k.Members) >= MaxMembers {
		fail("a kitty can have at most %d members", MaxMembers)
	}
	if nickname != "" {
		k.checkNickname(nickname, caller) // members and other requests
	}
	k.Pending = append(k.Pending, &JoinRequest{Addr: caller, Nickname: nickname, Unix: time.Now().Unix()})
	chain.Emit("JoinRequested", "id", strconv.Itoa(id), "member", string(caller), "nickname", nickname)
}

// CancelRequest withdraws your own join request.
func CancelRequest(cur realm, id int) {
	noSend()
	k := mustGet(id)
	caller := cur.Previous().Address()
	if k.request(caller) == nil {
		fail("you have no join request in kitty %d", id)
	}
	k.dropRequest(caller)
	chain.Emit("JoinCancelled", "id", strconv.Itoa(id), "member", string(caller))
}

// Confirm accepts a membership someone else added you to: your badge goes
// from "invited" to member. Invited members can do everything members do;
// until you confirm or act, you can also void old expenses that charge you
// (see Void).
func Confirm(cur realm, id int) {
	noSend()
	m := mustGet(id).mustMember(cur.Previous().Address())
	if !m.Invited {
		fail("nothing to confirm: you joined kitty %d yourself or already confirmed", id)
	}
	m.Invited, m.Bound = false, true
	chain.Emit("MemberConfirmed", "id", strconv.Itoa(id), "member", string(m.Addr))
}

// SetNickname sets or clears (empty string) your nickname in a kitty.
// Nicknames are case-insensitive (stored lowercase): 1-20 chars of a-z, 0-9,
// '-' and '_', starting with a letter, not starting with "g1" (that reads like
// an address) and not "me" (AddExpense reads payer "me" as the caller). They
// are unique per kitty, including nicknames asked for in pending join
// requests. Not on a closed kitty. It also confirms an invited membership
// (see Confirm).
func SetNickname(cur realm, id int, nickname string) {
	noSend()
	k := mustGet(id)
	k.mustBeOpen()
	m := k.mustMember(cur.Previous().Address())
	nickname = normNick(nickname)
	if nickname != "" {
		k.checkNickname(nickname, m.Addr)
	}
	m.Nickname = nickname
	chain.Emit("NicknameChanged", "id", strconv.Itoa(id), "member", string(m.Addr), "nickname", nickname)
	// Choosing your own nickname accepts the membership.
	if m.Invited {
		m.Invited = false
		chain.Emit("MemberConfirmed", "id", strconv.Itoa(id), "member", string(m.Addr))
	}
}

// Leave takes you out of a kitty once your balance is exactly zero. You stay
// in the history and on the balance table (marked "left"), but you are no
// longer in "all" splits, the forms or the plan, and nobody can charge you.
// The creator cannot leave (hand over the role first), and neither can a
// member. Works on a closed kitty too, and drops your open disputes. To come back,
// ask to join again (RequestJoin, which then always needs approval): you
// keep your nickname, and your default weight goes back to 1.
func Leave(cur realm, id int) {
	noSend()
	k := mustGet(id) // a closed kitty too: nobody stays stuck in one
	a := k.mustMember(cur.Previous().Address()).Addr
	if a == k.Creator {
		fail("the creator cannot leave: hand over the creator role first")
	}
	if bal := k.balance(a); bal != 0 {
		fail("settle up first: your balance is %s %s", signedGNOT(bal), k.unit())
	}
	e := k.append(&Event{Kind: KindLeft, Author: a, Payer: a})
	// Nobody else could withdraw the leaver's disputes, and a void touching
	// a member who left is refused, so they are dropped with the leave.
	k.dropDisputesBy(a)
	m := k.member(a)
	m.Left = true
	m.Weight = 0
	unindex(a, k.ID)
	k.dropAdmin(a)
	chain.Emit("MemberLeft", "id", strconv.Itoa(id), "member", string(a), "event", strconv.Itoa(e.ID))
}

// RemoveMember removes a member. Only the creator can do it, only on an open
// kitty, and only before any money has moved (no expense, settlement,
// payment or void yet), so no balance or share ever points at a non-member.
// The removal is logged as its own event.
func RemoveMember(cur realm, id int, member string) {
	noSend()
	k := mustGet(id)
	k.mustBeCreator(cur.Previous().Address())
	k.mustBeOpen()
	if k.money > 0 {
		fail("members can only be removed before the first expense")
	}
	addr := k.resolve(member)
	if addr == k.Creator {
		fail("the creator cannot be removed")
	}
	for i, m := range k.Members {
		if m.Addr == addr {
			k.Members = append(k.Members[:i], k.Members[i+1:]...)
			break
		}
	}
	unindex(addr, k.ID)
	k.dropAdmin(addr)
	e := k.append(&Event{Kind: KindLeave, Author: k.Creator, Payer: addr})
	chain.Emit("MemberRemoved", "id", strconv.Itoa(id), "member", string(addr), "event", strconv.Itoa(e.ID))
}

// Close marks a settled kitty as done: nobody can log expenses or payments
// until the creator reopens it. Only possible when everyone is square.
func Close(cur realm, id int) {
	noSend()
	k := mustGet(id)
	k.mustBeCreator(cur.Previous().Address())
	k.mustBeOpen()
	for _, m := range k.Members {
		if k.balance(m.Addr) != 0 {
			fail("kitty %d is not settled yet: %s is at %s %s", id, k.label(m.Addr), signedGNOT(k.balance(m.Addr)), k.unit())
		}
	}
	e := k.append(&Event{Kind: KindClose, Author: k.Creator})
	k.Closed = true
	chain.Emit("KittyClosed", "id", strconv.Itoa(id), "event", strconv.Itoa(e.ID))
}

// Reopen lets a closed kitty take new expenses again. Creator only.
func Reopen(cur realm, id int) {
	noSend()
	k := mustGet(id)
	k.mustBeCreator(cur.Previous().Address())
	if !k.Closed {
		fail("kitty %d is not closed", id)
	}
	k.Closed = false
	e := k.append(&Event{Kind: KindReopen, Author: k.Creator})
	chain.Emit("KittyReopened", "id", strconv.Itoa(id), "event", strconv.Itoa(e.ID))
}

// join adds a member, drops their pending request if any, logs a KindJoin
// event (Payer is the new member, Author who added them) and emits
// MemberAdded. AddMember, Approve and an open RequestJoin go through it.
func (k *Kitty) join(by, addr address, nick string) *Event {
	k.addMember(addr, nick)
	k.dropRequest(addr)
	e := k.append(&Event{Kind: KindJoin, Author: by, Payer: addr})
	chain.Emit("MemberAdded",
		"id", strconv.Itoa(k.ID),
		"member", string(addr),
		"nickname", k.member(addr).Nickname,
		"event", strconv.Itoa(e.ID))
	return e
}

// addMember adds a, or brings back a member who left (keeping their
// nickname unless nick is given). Members who left still count towards
// MaxMembers: they stay in the history.
func (k *Kitty) addMember(a address, nick string) *Member {
	if !a.IsValid() {
		fail("invalid address %q", string(a))
	}
	m := k.member(a)
	if m != nil && !m.Left {
		fail("%s is already a member", string(a))
	}
	if m == nil && len(k.Members) >= MaxMembers {
		fail("a kitty can have at most %d members", MaxMembers)
	}
	nick = normNick(nick)
	if nick != "" {
		k.checkNickname(nick, a)
	}
	if m == nil {
		m = &Member{Addr: a}
		k.Members = append(k.Members, m)
	}
	if nick != "" {
		m.Nickname = nick
	}
	m.Left, m.Invited = false, false
	index(a, k.ID)
	return m
}

func (k *Kitty) checkNickname(nick string, owner address) {
	if !validNickname(nick) {
		fail("invalid nickname %q: use 1-20 chars of a-z, 0-9, - and _, starting with a letter (not g1..., not me)", nick)
	}
	if m := k.byNickname(nick); m != nil && m.Addr != owner {
		fail("nickname %q is already taken in this kitty", nick)
	}
	// A pending join request reserves its nickname, so Approve never finds
	// it taken.
	for _, r := range k.Pending {
		if r.Nickname == nick && r.Addr != owner {
			fail("nickname %q is already requested by someone else", nick)
		}
	}
}

func (k *Kitty) request(a address) *JoinRequest {
	for _, r := range k.Pending {
		if r.Addr == a {
			return r
		}
	}
	return nil
}

func (k *Kitty) findRequest(who string) *JoinRequest {
	who = strings.TrimSpace(who)
	nick, addr := strings.ToLower(who), normAddr(who)
	for _, r := range k.Pending {
		if (r.Nickname != "" && r.Nickname == nick) || r.Addr == addr {
			return r
		}
	}
	fail("no join request from %q in kitty %d", who, k.ID)
	return nil
}

func (k *Kitty) dropRequest(a address) {
	out := []*JoinRequest{}
	for _, r := range k.Pending {
		if r.Addr != a {
			out = append(out, r)
		}
	}
	k.Pending = out
}

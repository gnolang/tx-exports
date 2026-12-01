// Package yulecircle is a Secret Santa (gift-exchange) realm.
//
// A circle is a group with a signup deadline and a small ugnot deposit.
// After signup closes, every member reveals a nonce they committed to
// when they joined. The revealed nonces are hashed into a public seed,
// and a single gift circle (a Sattolo cycle) is derived from that seed.
// Nobody, including the organizer, can change their nonce after joining,
// so they cannot steer the draw.
//
// Known limits, which this realm does not hide:
//  1. Assignments are on-chain, so they are readable by anyone who
//     inspects state, transactions, or the public seed. Render pages
//     do not advertise other people's matches, but that is not secrecy.
//     Gno has no VRF today, and a realm cannot keep a secret.
//  2. If someone refuses to reveal by the reveal deadline, the circle
//     is cancelled and every deposit is refunded. That is a liveness /
//     griefing risk, not a way to rig a completed draw.
package yulecircle

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

const (
	minMembers     = 3
	maxMembers     = 32
	maxNameLen     = 32
	maxWishlistLen = 280
	commitHexLen   = 64
	seedVersion    = "yulecircle-v1"
)

const (
	statusOpen      = "open"
	statusRevealing = "revealing"
	statusDrawn     = "drawn"
	statusCancelled = "cancelled"
)

// Member is one person in a circle.
type Member struct {
	addr            address
	name            string
	wishlist        string
	commit          string
	nonce           string
	revealed        bool
	deposit         int64
	depositReturned bool
	receivedGift    bool
}

// Circle is one Secret Santa group.
type Circle struct {
	id              int
	name            string
	organizer       address
	deposit         int64
	signupDeadline  time.Time
	revealDeadline  time.Time
	confirmDeadline time.Time
	status          string
	members         []Member
	assignment      []int // giver index -> recipient index; empty until drawn
	seedHex         string
}

var allCircles []*Circle // index 0 is unused; ids start at 1

func mustUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("only a direct user call is allowed")
	}
	return prev.Address()
}

func mustCircle(id int) *Circle {
	if id <= 0 || id >= len(allCircles) || allCircles[id] == nil {
		panic("circle not found")
	}
	return allCircles[id]
}

func memberIndex(c *Circle, addr address) int {
	for i, m := range c.members {
		if m.addr == addr {
			return i
		}
	}
	return -1
}

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

func isHex(s string) bool {
	if len(s) != commitHexLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		ch := s[i]
		if (ch < '0' || ch > '9') && (ch < 'a' || ch > 'f') {
			return false
		}
	}
	return true
}

// CommitOf returns the hex-encoded SHA-256 of nonce.
// Call this (or sha256 your nonce some other way) before Join.
func CommitOf(nonce string) string {
	require(nonce != "", "nonce must not be empty")
	sum := sha256.Sum256([]byte(nonce))
	return hex.EncodeToString(sum[:])
}

func sentUgnot() int64 {
	return unsafe.OriginSend().AmountOf("ugnot")
}

func sendUgnot(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// CreateCircle opens a new circle. Deadlines are Unix seconds (UTC).
// signup < reveal < confirm, and signup must be in the future.
// The organizer is not enrolled automatically; they Join if they want a gift too.
func CreateCircle(cur realm, name string, depositUgnot int64, signupUnix, revealUnix, confirmUnix int64) int {
	caller := mustUser(cur)
	name = strings.TrimSpace(name)
	require(name != "", "name must not be empty")
	require(len(name) <= maxNameLen, "name is too long")
	require(depositUgnot > 0, "deposit must be positive")
	now := time.Now()
	signup := time.Unix(signupUnix, 0).UTC()
	reveal := time.Unix(revealUnix, 0).UTC()
	confirm := time.Unix(confirmUnix, 0).UTC()
	require(signup.After(now), "signup deadline must be in the future")
	require(reveal.After(signup), "reveal deadline must be after signup deadline")
	require(confirm.After(reveal), "confirm deadline must be after reveal deadline")

	c := &Circle{
		name:            name,
		organizer:       caller,
		deposit:         depositUgnot,
		signupDeadline:  signup,
		revealDeadline:  reveal,
		confirmDeadline: confirm,
		status:          statusOpen,
		members:         []Member{},
		assignment:      []int{},
	}
	if allCircles == nil {
		allCircles = []*Circle{nil}
	}
	allCircles = append(allCircles, c)
	c.id = len(allCircles) - 1
	return c.id
}

// Join enrolls the caller. Send exactly the circle's deposit in ugnot,
// and pass commit = CommitOf(your secret nonce). Keep the nonce offline
// until Reveal.
func Join(cur realm, id int, displayName, wishlist, commit string) {
	caller := mustUser(cur)
	c := mustCircle(id)
	require(c.status == statusOpen, "signup is closed")
	require(time.Now().Before(c.signupDeadline), "signup deadline has passed")
	require(memberIndex(c, caller) < 0, "already joined")
	require(len(c.members) < maxMembers, "circle is full")
	displayName = strings.TrimSpace(displayName)
	require(displayName != "", "display name must not be empty")
	require(len(displayName) <= maxNameLen, "display name is too long")
	for _, m := range c.members {
		require(m.name != displayName, "display name already taken")
	}
	require(len(wishlist) <= maxWishlistLen, "wishlist is too long")
	commit = strings.ToLower(strings.TrimSpace(commit))
	require(isHex(commit), "commit must be a 64-character hex SHA-256")
	require(sentUgnot() == c.deposit, "must send exactly the deposit in ugnot")

	c.members = append(c.members, Member{
		addr:     caller,
		name:     displayName,
		wishlist: wishlist,
		commit:   commit,
		deposit:  c.deposit,
	})
}

// Leave drops the caller from an open circle and refunds their deposit.
func Leave(cur realm, id int) {
	caller := mustUser(cur)
	c := mustCircle(id)
	require(c.status == statusOpen, "cannot leave after signup closes")
	require(time.Now().Before(c.signupDeadline), "signup deadline has passed")
	i := memberIndex(c, caller)
	require(i >= 0, "not a member")
	m := c.members[i]
	require(!m.depositReturned, "deposit already returned")
	c.members = append(c.members[:i], c.members[i+1:]...)
	m.depositReturned = true
	sendUgnot(cur, caller, m.deposit)
}

// SetWishlist updates the caller's wishlist. Allowed until the circle is cancelled.
func SetWishlist(cur realm, id int, wishlist string) {
	caller := mustUser(cur)
	c := mustCircle(id)
	require(c.status != statusCancelled, "circle was cancelled")
	require(len(wishlist) <= maxWishlistLen, "wishlist is too long")
	i := memberIndex(c, caller)
	require(i >= 0, "not a member")
	c.members[i].wishlist = wishlist
}

// CloseSignup ends joining. The organizer may close early once there
// are at least 3 members. After the signup deadline, anyone may close
// it (so a missing organizer cannot stall the draw).
func CloseSignup(cur realm, id int) {
	caller := mustUser(cur)
	c := mustCircle(id)
	require(c.status == statusOpen, "signup is not open")
	now := time.Now()
	if now.Before(c.signupDeadline) {
		require(caller == c.organizer, "only the organizer can close signup early")
	}
	require(len(c.members) >= minMembers, "need at least 3 members")
	c.status = statusRevealing
}

// CancelIncomplete refunds everyone when signup closed with too few
// members, or when the reveal window ends without every nonce revealed.
func CancelIncomplete(cur realm, id int) {
	mustUser(cur)
	c := mustCircle(id)
	now := time.Now()
	if c.status == statusOpen {
		require(now.After(c.signupDeadline) || now.Equal(c.signupDeadline), "signup is still open")
		require(len(c.members) < minMembers, "circle has enough members; close signup instead")
	} else if c.status == statusRevealing {
		require(now.After(c.revealDeadline) || now.Equal(c.revealDeadline), "reveal deadline has not been reached")
		require(!allRevealed(c), "everyone has revealed; draw instead")
	} else {
		panic("circle cannot be cancelled now")
	}
	refundAll(cur, c)
	c.status = statusCancelled
}

func allRevealed(c *Circle) bool {
	if len(c.members) < minMembers {
		return false
	}
	for _, m := range c.members {
		if !m.revealed {
			return false
		}
	}
	return true
}

func refundAll(cur realm, c *Circle) {
	for i := range c.members {
		m := &c.members[i]
		if m.depositReturned || m.deposit <= 0 {
			continue
		}
		m.depositReturned = true
		sendUgnot(cur, m.addr, m.deposit)
	}
}

// Reveal publishes the caller's nonce. It must match the commit from Join.
func Reveal(cur realm, id int, nonce string) {
	caller := mustUser(cur)
	c := mustCircle(id)
	require(c.status == statusRevealing, "not in the reveal window")
	require(time.Now().Before(c.revealDeadline), "reveal deadline has passed")
	require(nonce != "", "nonce must not be empty")
	i := memberIndex(c, caller)
	require(i >= 0, "not a member")
	require(!c.members[i].revealed, "already revealed")
	require(CommitOf(nonce) == c.members[i].commit, "nonce does not match commit")
	c.members[i].nonce = nonce
	c.members[i].revealed = true
}

// Draw computes the gift circle after every member has revealed.
// Anyone may call it; the result does not depend on who does.
func Draw(cur realm, id int) {
	mustUser(cur)
	c := mustCircle(id)
	require(c.status == statusRevealing, "circle is not ready to draw")
	require(allRevealed(c), "not every member has revealed")
	seed := deriveSeed(c)
	c.seedHex = hex.EncodeToString(seed)
	c.assignment = sattolo(len(c.members), seed)
	c.status = statusDrawn
}

func deriveSeed(c *Circle) []byte {
	var buf []byte
	buf = append(buf, []byte(seedVersion)...)
	buf = append(buf, 0)
	buf = append(buf, []byte(strconv.Itoa(c.id))...)
	buf = append(buf, 0)
	for _, m := range c.members {
		buf = append(buf, []byte(m.addr.String())...)
		buf = append(buf, 0)
		buf = append(buf, []byte(m.nonce)...)
		buf = append(buf, 0)
	}
	sum := sha256.Sum256(buf)
	return sum[:]
}

// sattolo returns a single n-cycle: result[i] is who member i gives to.
func sattolo(n int, seed []byte) []int {
	rec := make([]int, n)
	for i := 0; i < n; i++ {
		rec[i] = i
	}
	counter := 0
	for i := n - 1; i > 0; i-- {
		j := randIndex(seed, counter, i) // 0..i-1, never i, so no fixed points
		counter++
		rec[i], rec[j] = rec[j], rec[i]
	}
	return rec
}

func randIndex(seed []byte, counter, modulo int) int {
	var buf []byte
	buf = append(buf, seed...)
	buf = append(buf, 0)
	buf = append(buf, []byte(strconv.Itoa(counter))...)
	sum := sha256.Sum256(buf)
	var n uint64
	for i := 0; i < 8; i++ {
		n = (n << 8) | uint64(sum[i])
	}
	return int(n % uint64(modulo))
}

// MyAssignment returns the address and display name of the person the
// caller should give a gift to. The data is still public on-chain.
func MyAssignment(cur realm, id int) (address, string) {
	caller := mustUser(cur)
	return Gifttee(id, caller)
}

// Gifttee returns who giver is assigned to after the draw.
// Exported because on-chain state is public anyway; useful for tests.
func Gifttee(id int, giver address) (address, string) {
	c := mustCircle(id)
	require(c.status == statusDrawn, "names have not been drawn")
	i := memberIndex(c, giver)
	require(i >= 0, "not a member")
	j := c.assignment[i]
	return c.members[j].addr, c.members[j].name
}

// ConfirmReceived is called by the recipient once their gift arrives.
// It refunds their Santa's deposit.
func ConfirmReceived(cur realm, id int) {
	caller := mustUser(cur)
	c := mustCircle(id)
	require(c.status == statusDrawn, "names have not been drawn")
	recv := memberIndex(c, caller)
	require(recv >= 0, "not a member")
	require(!c.members[recv].receivedGift, "already confirmed")
	santa := santaIndex(c, recv)
	require(!c.members[santa].depositReturned, "deposit already returned")
	c.members[recv].receivedGift = true
	c.members[santa].depositReturned = true
	sendUgnot(cur, c.members[santa].addr, c.members[santa].deposit)
}

func santaIndex(c *Circle, recipient int) int {
	for i, to := range c.assignment {
		if to == recipient {
			return i
		}
	}
	panic("assignment is missing a santa")
}

// ResolveUnconfirmed is called by the organizer after the confirm
// deadline, for a giver whose recipient never confirmed.
// refundGiver=true sends the deposit back to the giver (use this when
// the gift almost certainly arrived). refundGiver=false pays the
// deposit to the recipient (use this when the giver ghosted).
func ResolveUnconfirmed(cur realm, id int, giver address, refundGiver bool) {
	caller := mustUser(cur)
	c := mustCircle(id)
	require(c.status == statusDrawn, "names have not been drawn")
	require(caller == c.organizer, "only the organizer can resolve")
	require(!time.Now().Before(c.confirmDeadline), "confirm deadline has not been reached")
	gi := memberIndex(c, giver)
	require(gi >= 0, "giver is not a member")
	require(!c.members[gi].depositReturned, "deposit already returned")
	ri := c.assignment[gi]
	require(!c.members[ri].receivedGift, "recipient already confirmed")
	c.members[gi].depositReturned = true
	if refundGiver {
		sendUgnot(cur, c.members[gi].addr, c.members[gi].deposit)
	} else {
		sendUgnot(cur, c.members[ri].addr, c.members[gi].deposit)
	}
}

// Read-only getters, for tests and clients.

func CircleCount() int {
	if allCircles == nil {
		return 0
	}
	return len(allCircles) - 1
}

func Status(id int) string {
	return mustCircle(id).status
}

func MemberCount(id int) int {
	return len(mustCircle(id).members)
}

func DepositOf(id int, addr address) int64 {
	c := mustCircle(id)
	i := memberIndex(c, addr)
	require(i >= 0, "not a member")
	if c.members[i].depositReturned {
		return 0
	}
	return c.members[i].deposit
}

func SeedHex(id int) string {
	c := mustCircle(id)
	require(c.status == statusDrawn, "names have not been drawn")
	return c.seedHex
}

func Organizer(id int) address {
	return mustCircle(id).organizer
}

func MemberAt(id, index int) address {
	c := mustCircle(id)
	require(index >= 0 && index < len(c.members), "member index out of range")
	return c.members[index].addr
}

func WishlistOf(id int, addr address) string {
	c := mustCircle(id)
	i := memberIndex(c, addr)
	require(i >= 0, "not a member")
	return c.members[i].wishlist
}

func Revealed(id int, addr address) bool {
	c := mustCircle(id)
	i := memberIndex(c, addr)
	require(i >= 0, "not a member")
	return c.members[i].revealed
}

func ReceivedGift(id int, addr address) bool {
	c := mustCircle(id)
	i := memberIndex(c, addr)
	require(i >= 0, "not a member")
	return c.members[i].receivedGift
}

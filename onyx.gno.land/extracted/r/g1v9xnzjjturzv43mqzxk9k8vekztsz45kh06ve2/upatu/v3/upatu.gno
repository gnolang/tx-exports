package upatu

import (
	"strconv"
	"strings"
	"time"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/g1v9xnzjjturzv43mqzxk9k8vekztsz45kh06ve2/rosca/v2"
	"gno.land/p/nt/avl/v0"
)

// Lifecycle states of a circle.
const (
	StateForming   = 0 // collecting members; creator may Start or Cancel
	StateActive    = 1 // rounds running; joins closed
	StateCompleted = 2 // every member has received a payout; deposits refunded
	StateCancelled = 3 // cancelled while forming; deposits refunded
)

// Circle is one rotating savings group (a chama) held entirely in realm state.
// Members contribute the same fixed amount of ugnot every round. When every
// member has contributed, the whole pot is paid to the next member in join
// order. If a round deadline passes first, CloseRound pays out what was
// collected (plus forfeited deposits) and flags defaulters in their
// cross-circle reputation (see Rep).
type Circle struct {
	id               int
	name             string
	creator          address
	contribution     int64 // ugnot owed by each member per round
	maxMembers       int
	deposit          int64 // optional security deposit held per member
	roundDays        int   // days per round before CloseRound unlocks
	members          []address
	contributed      []bool // parallel to members: paid this round?
	depositPaid      []bool // parallel: deposit currently held
	depositForfeited []bool // parallel: deposit already forfeited to a recipient
	roundPot         int64  // ugnot collected this round (contributions only)
	round            int    // 1-based current round
	payoutIndex      int    // payouts already made; next recipient = members[payoutIndex % len]
	roundDeadline    int64  // unix seconds; 0 while forming
	totalPaidOut     int64  // ugnot paid out across all rounds (incl. forfeits paid on)
	state            int
	activity         []string // recent events, oldest first, capped at 10 (rendered on the circle page)
}

// Rep is a portable per-address savings reputation, accumulated across every
// circle in this realm: rounds paid on time, rounds defaulted, circles completed.
type Rep struct {
	PaidOnTime int
	Defaults   int
	Completed  int
}

var circlesTree avl.Tree
var repTree avl.Tree
var nextCircleID int

func circleKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}

func getCircle(circleID int) *Circle {
	v := circlesTree.Get(circleKey(circleID))
	c, ok := v.(*Circle)
	if !ok || c == nil {
		panic("upatu: circle not found")
	}
	return c
}

func addActivity(c *Circle, entry string) {
	c.activity = append(c.activity, entry)
	if len(c.activity) > 10 {
		c.activity = c.activity[len(c.activity)-10:]
	}
}

func memberIndex(c *Circle, who address) int {
	for i, m := range c.members {
		if m == who {
			return i
		}
	}
	return -1
}

func stateName(state int) string {
	switch state {
	case StateActive:
		return "Active"
	case StateCompleted:
		return "Completed"
	case StateCancelled:
		return "Cancelled"
	default:
		return "Forming"
	}
}

func nowUnix() int64 {
	return time.Now().Unix()
}

func repOf(who address) Rep {
	if v, ok := repTree.Get(who.String()).(Rep); ok {
		return v
	}
	return Rep{}
}

func repBump(who address, onTime int, defaults int, completed int) {
	r := repOf(who)
	r.PaidOnTime += onTime
	r.Defaults += defaults
	r.Completed += completed
	repTree.Set(who.String(), r)
}

// checkSend requires the transaction to carry exactly `expected` ugnot and nothing else.
func checkSend(expected int64, what string) {
	sent := unsafe.OriginSend()
	for _, coin := range sent {
		if coin.Denom != "ugnot" {
			panic("upatu: only ugnot is accepted")
		}
	}
	if sent.AmountOf("ugnot") != expected {
		panic("upatu: " + what)
	}
}

func payFromRealm(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

func setRoundDeadline(c *Circle) {
	c.roundDeadline = nowUnix() + int64(c.roundDays)*86400
}

func activate(c *Circle) {
	c.state = StateActive
	setRoundDeadline(c)
	addActivity(c, "circle started")

	chain.Emit("CircleStarted",
		"circleId", strconv.Itoa(c.id),
		"members", strconv.Itoa(len(c.members)),
		"roundDeadline", strconv.FormatInt(c.roundDeadline, 10),
	)
}

// completeCircle finishes a circle whose payout queue is exhausted: deposits
// that were neither refunded nor forfeited go back to their owners.
func completeCircle(cur realm, c *Circle) {
	c.state = StateCompleted
	addActivity(c, "circle completed")
	for i, m := range c.members {
		repBump(m, 0, 0, 1)
		if c.deposit > 0 && c.depositPaid[i] && !c.depositForfeited[i] {
			payFromRealm(cur, m, c.deposit)
			c.depositPaid[i] = false
		}
	}
	chain.Emit("CircleCompleted",
		"circleId", strconv.Itoa(c.id),
		"totalPaidOut", strconv.FormatInt(c.totalPaidOut, 10),
	)
}

// advanceRound moves to the next round after a payout, or completes the circle.
func advanceRound(cur realm, c *Circle) {
	for i := range c.contributed {
		c.contributed[i] = false
	}
	c.roundPot = 0
	c.payoutIndex++
	if c.payoutIndex >= len(c.members) {
		completeCircle(cur, c)
		return
	}
	c.round++
	setRoundDeadline(c)
}

// CreateCircle starts a new circle in Forming state. The creator becomes
// member #1 (and must attach the security deposit, if any, with the call).
// The circle starts automatically when the last seat is taken, or earlier
// via StartCircle once at least 2 members have joined.
func CreateCircle(cur realm, name string, contribution int64, maxMembers int, deposit int64, roundDays int) int {
	who := unsafe.PreviousRealm().Address()
	if msg := rosca.ValidateParams(name, contribution, maxMembers, deposit, roundDays); msg != "" {
		panic(msg)
	}
	checkSend(deposit, "must send exactly the security deposit in ugnot")
	nextCircleID++
	c := &Circle{
		id:               nextCircleID,
		name:             strings.TrimSpace(name),
		creator:          who,
		contribution:     contribution,
		maxMembers:       maxMembers,
		deposit:          deposit,
		roundDays:        roundDays,
		members:          []address{who},
		contributed:      []bool{false},
		depositPaid:      []bool{true},
		depositForfeited: []bool{false},
		round:            1,
		state:            StateForming,
	}
	addActivity(c, who.String()+" created the circle")
	circlesTree.Set(circleKey(c.id), c)
	chain.Emit("CircleCreated",
		"circleId", strconv.Itoa(c.id),
		"name", c.name,
		"creator", who.String(),
		"contribution", strconv.FormatInt(contribution, 10),
		"maxMembers", strconv.Itoa(maxMembers),
		"deposit", strconv.FormatInt(deposit, 10),
		"roundDays", strconv.Itoa(roundDays),
	)
	return c.id
}

// JoinCircle adds the caller to a forming circle. Joins are closed once the
// circle is Active. The caller must attach the security deposit, if any.
func JoinCircle(cur realm, circleID int) {
	who := unsafe.PreviousRealm().Address()
	c := getCircle(circleID)
	if c.state != StateForming {
		panic("upatu: circle is not forming (already started or closed)")
	}
	if memberIndex(c, who) >= 0 {
		panic("upatu: already a member")
	}
	if len(c.members) >= c.maxMembers {
		panic("upatu: circle is full")
	}
	checkSend(c.deposit, "must send exactly the security deposit in ugnot")
	c.members = append(c.members, who)
	c.contributed = append(c.contributed, false)
	c.depositPaid = append(c.depositPaid, true)
	c.depositForfeited = append(c.depositForfeited, false)
	addActivity(c, who.String()+" joined")
	chain.Emit("MemberJoined",
		"circleId", strconv.Itoa(circleID),
		"member", who.String(),
		"members", strconv.Itoa(len(c.members)),
	)
	if len(c.members) >= c.maxMembers {
		activate(c)
	}
}

// StartCircle starts a forming circle early (at least 2 members). Creator only.
func StartCircle(cur realm, circleID int) {
	who := unsafe.PreviousRealm().Address()
	c := getCircle(circleID)
	if who != c.creator {
		panic("upatu: only the creator can start the circle")
	}
	if c.state != StateForming {
		panic("upatu: circle is not forming")
	}
	if len(c.members) < 2 {
		panic("upatu: at least 2 members are needed to start")
	}
	activate(c)
}

// CancelCircle cancels a forming circle and refunds every held deposit. Creator only.
func CancelCircle(cur realm, circleID int) {
	who := unsafe.PreviousRealm().Address()
	c := getCircle(circleID)
	if who != c.creator {
		panic("upatu: only the creator can cancel the circle")
	}
	if c.state != StateForming {
		panic("upatu: only a forming circle can be cancelled")
	}
	c.state = StateCancelled
	addActivity(c, who.String()+" cancelled the circle")
	for i, m := range c.members {
		if c.deposit > 0 && c.depositPaid[i] {
			payFromRealm(cur, m, c.deposit)
			c.depositPaid[i] = false
		}
	}
	chain.Emit("CircleCancelled",
		"circleId", strconv.Itoa(c.id),
		"members", strconv.Itoa(len(c.members)),
	)
}

// Contribute pays this round's share for the caller. The transaction must
// carry exactly the circle's contribution in ugnot, and nothing else.
func Contribute(cur realm, circleID int, amount int64) {
	who := unsafe.PreviousRealm().Address()
	c := getCircle(circleID)
	if c.state != StateActive {
		panic("upatu: circle is not active")
	}
	idx := memberIndex(c, who)
	if idx < 0 {
		panic("upatu: caller is not a member")
	}
	if c.contributed[idx] {
		panic("upatu: already contributed this round")
	}
	if amount != c.contribution {
		panic("upatu: amount must equal the circle contribution")
	}
	checkSend(amount, "transaction must send exactly the contribution in ugnot")
	c.contributed[idx] = true
	c.roundPot += amount
	if nowUnix() <= c.roundDeadline {
		repBump(who, 1, 0, 0)
	}
	addActivity(c, who.String()+" contributed")
	chain.Emit("Contribution",
		"circleId", strconv.Itoa(circleID),
		"member", who.String(),
		"amount", strconv.FormatInt(amount, 10),
		"round", strconv.Itoa(c.round),
	)
}

// Payout releases the full pot to the next member in join-order queue. It can
// only be called when every member has contributed this round. Anyone may
// call it; the recipient is fixed by the queue, never by the caller.
func Payout(cur realm, circleID int) {
	c := getCircle(circleID)
	if c.state != StateActive {
		panic("upatu: circle is not active")
	}
	if !rosca.AllPaid(c.contributed) {
		panic("upatu: not all members have contributed this round")
	}
	recipient := c.members[rosca.NextRecipient(c.payoutIndex, len(c.members))]
	pot := c.roundPot
	payFromRealm(cur, recipient, pot)
	c.totalPaidOut += pot
	addActivity(c, recipient.String()+" received the pot")
	chain.Emit("Payout",
		"circleId", strconv.Itoa(circleID),
		"recipient", recipient.String(),
		"amount", strconv.FormatInt(pot, 10),
		"round", strconv.Itoa(c.round),
	)
	advanceRound(cur, c)
}

// CloseRound ends an overdue round: defaulters are flagged in their
// reputation, their deposits (if any) are forfeited to this round's
// recipient, and whatever was collected is paid out. Anyone may call it
// once the round deadline has passed.
func CloseRound(cur realm, circleID int) {
	c := getCircle(circleID)
	if c.state != StateActive {
		panic("upatu: circle is not active")
	}
	if !rosca.DeadlinePassed(nowUnix(), c.roundDeadline) {
		panic("upatu: round deadline has not passed")
	}
	forfeitTotal := int64(0)
	defaults := 0
	for i, m := range c.members {
		if c.contributed[i] {
			continue
		}
		defaults++
		repBump(m, 0, 1, 0)
		if c.deposit > 0 && c.depositPaid[i] && !c.depositForfeited[i] {
			c.depositForfeited[i] = true
			c.depositPaid[i] = false
			forfeitTotal += c.deposit
		}
	}
	recipient := c.members[rosca.NextRecipient(c.payoutIndex, len(c.members))]
	amount := c.roundPot + forfeitTotal
	payFromRealm(cur, recipient, amount)
	c.totalPaidOut += amount
	addActivity(c, "round closed with "+strconv.Itoa(defaults)+" default(s)")
	chain.Emit("RoundClosed",
		"circleId", strconv.Itoa(circleID),
		"recipient", recipient.String(),
		"amount", strconv.FormatInt(amount, 10),
		"defaults", strconv.Itoa(defaults),
		"round", strconv.Itoa(c.round),
	)
	advanceRound(cur, c)
}

// GetCircleCount returns how many circles exist, in any state.
func GetCircleCount() int {
	return circlesTree.Size()
}

// GetCircleIDs returns a comma-separated list of circle IDs in creation order.
func GetCircleIDs() string {
	ids := []string{}
	circlesTree.Iterate("", "", func(key string, value any) bool {
		id, err := strconv.Atoi(key)
		if err == nil {
			ids = append(ids, strconv.Itoa(id))
		}
		return false
	})
	return strings.Join(ids, ",")
}

// GetCircleSummary is a machine-readable one-line view for indexers/tools:
// id|name|creator|contributionUgnot|members|maxMembers|roundPotUgnot|round|nextRecipient|state|depositUgnot|deadlineUnix
func GetCircleSummary(circleID int) string {
	c := getCircle(circleID)
	next := ""
	if len(c.members) > 0 && c.state == StateActive {
		next = c.members[rosca.NextRecipient(c.payoutIndex, len(c.members))].String()
	}
	parts := []string{
		strconv.Itoa(c.id),
		c.name,
		c.creator.String(),
		strconv.FormatInt(c.contribution, 10),
		strconv.Itoa(len(c.members)),
		strconv.Itoa(c.maxMembers),
		strconv.FormatInt(c.roundPot, 10),
		strconv.Itoa(c.round),
		next,
		stateName(c.state),
		strconv.FormatInt(c.deposit, 10),
		strconv.FormatInt(c.roundDeadline, 10),
	}
	return strings.Join(parts, "|")
}

// GetCircleMembers returns comma-separated member addresses in payout (join) order.
func GetCircleMembers(circleID int) string {
	c := getCircle(circleID)
	parts := make([]string, len(c.members))
	for i, m := range c.members {
		parts[i] = m.String()
	}
	return strings.Join(parts, ",")
}

// GetCircleContributed returns comma-separated 1/0 flags parallel to GetCircleMembers.
func GetCircleContributed(circleID int) string {
	c := getCircle(circleID)
	parts := make([]string, len(c.contributed))
	for i, paid := range c.contributed {
		if paid {
			parts[i] = "1"
		} else {
			parts[i] = "0"
		}
	}
	return strings.Join(parts, ",")
}

func jsonEscape(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, "\"", "\\\"")
	s = strings.ReplaceAll(s, "\n", "\\n")
	return s
}

func circleJSON(c *Circle) string {
	members := make([]string, len(c.members))
	flags := make([]string, len(c.contributed))
	for i, m := range c.members {
		members[i] = "\"" + m.String() + "\""
	}
	for i, paid := range c.contributed {
		if paid {
			flags[i] = "true"
		} else {
			flags[i] = "false"
		}
	}
	next := ""
	if len(c.members) > 0 && c.state == StateActive {
		next = c.members[rosca.NextRecipient(c.payoutIndex, len(c.members))].String()
	}
	return "{\"id\":" + strconv.Itoa(c.id) +
		",\"name\":\"" + jsonEscape(c.name) + "\"" +
		",\"creator\":\"" + c.creator.String() + "\"" +
		",\"contributionUgnot\":" + strconv.FormatInt(c.contribution, 10) +
		",\"members\":[" + strings.Join(members, ",") + "]" +
		",\"contributed\":[" + strings.Join(flags, ",") + "]" +
		",\"maxMembers\":" + strconv.Itoa(c.maxMembers) +
		",\"depositUgnot\":" + strconv.FormatInt(c.deposit, 10) +
		",\"roundDays\":" + strconv.Itoa(c.roundDays) +
		",\"roundPotUgnot\":" + strconv.FormatInt(c.roundPot, 10) +
		",\"round\":" + strconv.Itoa(c.round) +
		",\"nextRecipient\":\"" + next + "\"" +
		",\"state\":\"" + stateName(c.state) + "\"" +
		",\"roundDeadlineUnix\":" + strconv.FormatInt(c.roundDeadline, 10) +
		",\"totalPaidOutUgnot\":" + strconv.FormatInt(c.totalPaidOut, 10) + "}"
}

// GetCircleJSON returns one circle as a JSON object string.
func GetCircleJSON(circleID int) string {
	return circleJSON(getCircle(circleID))
}

// GetCirclesJSON returns all circles as a JSON array string (creation order).
func GetCirclesJSON() string {
	parts := []string{}
	circlesTree.Iterate("", "", func(key string, value any) bool {
		if c, ok := value.(*Circle); ok {
			parts = append(parts, circleJSON(c))
		}
		return false
	})
	return "[" + strings.Join(parts, ",") + "]"
}

// GetUserCirclesJSON returns a JSON array of circle IDs the address belongs to.
func GetUserCirclesJSON(addrStr string) string {
	who := address(addrStr)
	ids := []string{}
	circlesTree.Iterate("", "", func(key string, value any) bool {
		if c, ok := value.(*Circle); ok && memberIndex(c, who) >= 0 {
			ids = append(ids, strconv.Itoa(c.id))
		}
		return false
	})
	return "[" + strings.Join(ids, ",") + "]"
}

// GetStatsJSON returns global counters as a JSON object string.
func GetStatsJSON() string {
	counts := map[int]int{}
	var totalPaid int64
	circlesTree.Iterate("", "", func(key string, value any) bool {
		if c, ok := value.(*Circle); ok {
			counts[c.state]++
			totalPaid += c.totalPaidOut
		}
		return false
	})
	return "{\"total\":" + strconv.Itoa(circlesTree.Size()) +
		",\"forming\":" + strconv.Itoa(counts[StateForming]) +
		",\"active\":" + strconv.Itoa(counts[StateActive]) +
		",\"completed\":" + strconv.Itoa(counts[StateCompleted]) +
		",\"cancelled\":" + strconv.Itoa(counts[StateCancelled]) +
		",\"totalPaidOutUgnot\":" + strconv.FormatInt(totalPaid, 10) + "}"
}

// GetReputation returns a portable savings reputation for an address across
// all circles in this realm: address|paidOnTime|defaults|completed
func GetReputation(addrStr string) string {
	who := address(addrStr)
	r := repOf(who)
	return strings.Join([]string{
		addrStr,
		strconv.Itoa(r.PaidOnTime),
		strconv.Itoa(r.Defaults),
		strconv.Itoa(r.Completed),
	}, "|")
}

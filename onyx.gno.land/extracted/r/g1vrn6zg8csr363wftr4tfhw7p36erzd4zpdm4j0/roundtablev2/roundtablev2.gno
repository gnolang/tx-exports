// Package roundtable implements "Round Table": an on-chain arisan
// (rotating savings circle) realm for the Gnome Tavern Hackathon.
//
// Arisan mechanics:
//   - A circle has N members and a fixed contribution per round.
//   - Each round, every member pays the contribution into the realm.
//   - When all members have paid, the whole pot goes to one member.
//   - The recipient rotates until every member has received the pot once,
//     then the circle completes.
//
// Hardening (v2, after weakness review):
//   - Recipient order is shuffled when the circle fills, seeded by
//     SHA-256 over the block height, circle ID and member list, so the
//     creator is not guaranteed the first pot.
//   - Every round has a deadline in blocks. After it passes, anyone can
//     expire the round: payers are refunded and non-payers are removed,
//     so one defaulter cannot lock everyone's funds forever.
//   - The creator can cancel a circle, refunding the current pot.
//   - Contribution is capped so pot arithmetic cannot overflow int64.
//   - Events are emitted for indexers, and Render speaks in GNOT with
//     plain-language next steps.
//
// Known limits (documented honestly):
//   - A member who already received the pot and then defaults cannot be
//     clawed back; expiry only protects future rounds. This mirrors
//     real-world arisan risk.
//   - Gno.land account signatures are Ed25519, which is not post-quantum.
//     Realm-level ordering uses SHA-256 (preimage resistance ~128-bit
//     against Grover), but signature-level post-quantum security depends
//     on the chain, not on this realm.
package roundtablev2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"sort"
	"strconv"
	"strings"
)

const (
	maxContribution     int64 = 1_000_000_000_000 // 1e12 ugnot = 1,000,000 GNOT
	defaultDeadline           = 100_000           // blocks per round if 0 given
	minDeadline         int64 = 10
	maxDeadline         int64 = 10_000_000
	ugnotPerGnot        int64 = 1_000_000
)

// Circle is one arisan group.
type Circle struct {
	ID               int
	Creator          address
	Contribution     int64 // per-member contribution per round, in ugnot
	MaxMembers       int
	Members          []address
	Queue            []address // members who have not received the pot yet, in payout order
	PaidThisRound    map[address]bool
	Received         map[address]bool
	Removed          map[address]bool // defaulters removed by ExpireRound
	Round            int              // completed rounds so far
	Pot              int64
	Payouts          []address // recipient of each completed round, in order
	DeadlineBlocks   int64
	RoundStartHeight int64
	Filled           bool // true once the circle filled and rounds started
	Completed        bool
	Cancelled        bool
}

// Global realm state.
var (
	circles []*Circle
	nextID  int
)

func getCircle(circleID int) *Circle {
	if circleID < 0 || circleID >= len(circles) {
		panic("circle not found")
	}
	return circles[circleID]
}

func isMember(c *Circle, who address) bool {
	for _, m := range c.Members {
		if m == who {
			return true
		}
	}
	return false
}

func (c *Circle) active() bool {
	return !c.Completed && !c.Cancelled
}

func (c *Circle) full() bool {
	return len(c.Members) >= c.MaxMembers
}

// shuffledOrder returns members sorted by SHA-256(seed || address), where
// the seed binds the block height at fill time, the circle ID and the
// member list. Deterministic and verifiable by anyone, unpredictable
// before the circle fills.
func shuffledOrder(c *Circle, height int64) []address {
	seedInput := strconv.FormatInt(height, 10) + "|" + strconv.Itoa(c.ID)
	for _, m := range c.Members {
		seedInput += "|" + string(m)
	}
	seed := sha256.Sum256([]byte(seedInput))
	keys := make([]string, 0, len(c.Members))
	byKey := make(map[string]address, len(c.Members))
	for _, m := range c.Members {
		h := sha256.Sum256(append(seed[:], []byte(string(m))...))
		k := hex.EncodeToString(h[:])
		keys = append(keys, k)
		byKey[k] = m
	}
	sort.Strings(keys)
	order := make([]address, 0, len(keys))
	for _, k := range keys {
		order = append(order, byKey[k])
	}
	return order
}

func sendUGNOT(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// refundPot returns the current round's contributions to everyone who paid.
func refundPot(cur realm, c *Circle) {
	for _, m := range c.Members {
		if c.PaidThisRound[m] {
			sendUGNOT(cur, m, c.Contribution)
		}
	}
	c.PaidThisRound = make(map[address]bool)
	c.Pot = 0
}

// CreateCircle opens a new arisan circle. The creator is the first member.
// deadlineBlocks is the per-round payment window in blocks (0 = default).
func CreateCircle(cur realm, contribution int64, maxMembers int, deadlineBlocks int64) int {
	if contribution <= 0 || contribution > maxContribution {
		panic("contribution must be between 1 and 1000000000000 ugnot")
	}
	if maxMembers < 2 || maxMembers > 50 {
		panic("member count must be between 2 and 50")
	}
	if deadlineBlocks == 0 {
		deadlineBlocks = defaultDeadline
	}
	if deadlineBlocks < minDeadline || deadlineBlocks > maxDeadline {
		panic("deadline must be between 10 and 10000000 blocks")
	}
	caller := cur.Previous().Address()
	c := &Circle{
		ID:             nextID,
		Creator:        caller,
		Contribution:   contribution,
		MaxMembers:     maxMembers,
		Members:        []address{caller},
		PaidThisRound:  make(map[address]bool),
		Received:       make(map[address]bool),
		Removed:        make(map[address]bool),
		DeadlineBlocks: deadlineBlocks,
	}
	circles = append(circles, c)
	nextID++
	chain.Emit("CircleCreated", "circle", strconv.Itoa(c.ID), "creator", string(caller),
		"contribution", strconv.FormatInt(contribution, 10), "members", strconv.Itoa(maxMembers))
	return c.ID
}

// JoinCircle adds the caller to an open circle. When the last seat fills,
// the payout order is shuffled and the first round's deadline starts.
func JoinCircle(cur realm, circleID int) {
	c := getCircle(circleID)
	caller := cur.Previous().Address()
	if !c.active() {
		panic("circle is closed")
	}
	if c.full() {
		panic("circle is full")
	}
	if isMember(c, caller) {
		panic("already a member")
	}
	c.Members = append(c.Members, caller)
	chain.Emit("MemberJoined", "circle", strconv.Itoa(c.ID), "member", string(caller))
	if c.full() {
		c.Filled = true
		height := runtime.ChainHeight()
		c.Queue = shuffledOrder(c, height)
		c.RoundStartHeight = height
		chain.Emit("CircleFilled", "circle", strconv.Itoa(c.ID), "height", strconv.FormatInt(height, 10))
	}
}

// Contribute pays the caller's round contribution into the pot.
// The sent coins must match Circle.Contribution exactly.
func Contribute(cur realm, circleID int) {
	c := getCircle(circleID)
	caller := cur.Previous().Address()
	if !c.active() {
		panic("circle is closed")
	}
	if !c.Filled {
		panic("circle is not full yet")
	}
	if !isMember(c, caller) {
		panic("only members can contribute")
	}
	if c.PaidThisRound[caller] {
		panic("already paid this round")
	}
	sent := unsafe.OriginSend()
	if sent.AmountOf("ugnot") != c.Contribution || len(sent) != 1 {
		panic("sent amount must equal the circle contribution in ugnot")
	}
	c.PaidThisRound[caller] = true
	c.Pot += c.Contribution
	chain.Emit("Contribution", "circle", strconv.Itoa(c.ID), "member", string(caller),
		"round", strconv.Itoa(c.Round+1))
}

// PayoutRound sends the pot to the next member in the shuffled queue once
// everyone paid, then starts the next round's deadline.
func PayoutRound(cur realm, circleID int) {
	c := getCircle(circleID)
	if !c.active() {
		panic("circle is closed")
	}
	if !c.Filled {
		panic("circle is not full yet")
	}
	for _, m := range c.Members {
		if !c.PaidThisRound[m] {
			panic("not all members have paid this round")
		}
	}
	if len(c.Queue) == 0 {
		panic("no recipients left")
	}
	recipient := c.Queue[0]
	if c.Received[recipient] {
		panic("recipient already received the pot")
	}
	pot := c.Pot
	if pot != c.Contribution*int64(len(c.Members)) {
		panic("pot does not match contribution times members")
	}
	// Update state before sending coins out.
	c.Received[recipient] = true
	c.Payouts = append(c.Payouts, recipient)
	c.Queue = c.Queue[1:]
	c.PaidThisRound = make(map[address]bool)
	c.Pot = 0
	c.Round++
	c.RoundStartHeight = runtime.ChainHeight()
	if len(c.Queue) == 0 {
		c.Completed = true
	}
	sendUGNOT(cur, recipient, pot)
	chain.Emit("Payout", "circle", strconv.Itoa(c.ID), "recipient", string(recipient),
		"amount", strconv.FormatInt(pot, 10), "round", strconv.Itoa(c.Round))
}

// ExpireRound can be called by anyone after the round deadline passes
// without everyone paying. Payers are refunded, non-payers are removed,
// and the circle continues with the remaining members (or is cancelled
// if fewer than two remain).
func ExpireRound(cur realm, circleID int) {
	c := getCircle(circleID)
	if !c.active() {
		panic("circle is closed")
	}
	if !c.Filled {
		panic("circle is not full yet")
	}
	if runtime.ChainHeight() <= c.RoundStartHeight+c.DeadlineBlocks {
		panic("round deadline has not passed yet")
	}
	allPaid := true
	for _, m := range c.Members {
		if !c.PaidThisRound[m] {
			allPaid = false
			break
		}
	}
	if allPaid {
		panic("everyone paid; call PayoutRound instead")
	}
	// Snapshot who paid before refundPot resets the map. Non-payers are
	// removed so they cannot stall later rounds; if a removed member
	// already received the pot, they keep it (documented arisan risk).
	paid := make(map[address]bool, len(c.Members))
	for _, m := range c.Members {
		paid[m] = c.PaidThisRound[m]
	}
	refundPot(cur, c)
	for _, m := range c.Members {
		if !paid[m] {
			c.Removed[m] = true
			chain.Emit("MemberRemoved", "circle", strconv.Itoa(c.ID), "member", string(m),
				"reason", "missed round deadline")
		}
	}
	stay := make([]address, 0, len(c.Members))
	for _, m := range c.Members {
		if !c.Removed[m] {
			stay = append(stay, m)
		}
	}
	c.Members = stay
	newQueue := make([]address, 0, len(c.Queue))
	for _, m := range c.Queue {
		if !c.Removed[m] {
			newQueue = append(newQueue, m)
		}
	}
	c.Queue = newQueue
	c.RoundStartHeight = runtime.ChainHeight()
	if len(c.Members) < 2 || len(c.Queue) == 0 {
		c.Cancelled = true
		chain.Emit("CircleCancelled", "circle", strconv.Itoa(c.ID), "reason", "too few members after expiry")
		return
	}
	chain.Emit("RoundExpired", "circle", strconv.Itoa(c.ID), "members", strconv.Itoa(len(c.Members)))
}

// CancelCircle lets the creator abort a circle, refunding the current pot.
func CancelCircle(cur realm, circleID int) {
	c := getCircle(circleID)
	caller := cur.Previous().Address()
	if caller != c.Creator {
		panic("only the creator can cancel")
	}
	if !c.active() {
		panic("circle is closed")
	}
	refundPot(cur, c)
	c.Cancelled = true
	chain.Emit("CircleCancelled", "circle", strconv.Itoa(c.ID), "reason", "creator cancelled")
}

// formatGNOT renders ugnot as a human GNOT amount, e.g. 1500000 -> "1.5".
func formatGNOT(ugnot int64) string {
	whole := ugnot / ugnotPerGnot
	frac := ugnot % ugnotPerGnot
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fracStr := strconv.FormatInt(frac+ugnotPerGnot, 10)[1:]
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr
}

// Render shows every circle in plain language: amounts in GNOT, who still
// needs to pay, the payout order, and the round deadline.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Round Table — on-chain arisan\n\n")
	b.WriteString("A rotating savings circle: everyone pays the same amount each round, ")
	b.WriteString("and each round one member takes the whole pot, until everyone has had a turn.\n\n")
	if len(circles) == 0 {
		b.WriteString("No circles yet. Create the first one from the Actions tab.\n")
		return b.String()
	}
	for _, c := range circles {
		b.WriteString("## Circle #" + strconv.Itoa(c.ID) + "\n\n")
		b.WriteString("- Everyone pays: **" + formatGNOT(c.Contribution) + " GNOT** per round\n")
		b.WriteString("- Members: " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) + "\n")
		switch {
		case c.Cancelled:
			b.WriteString("- Status: **Cancelled** — contributions were refunded.\n")
		case c.Completed:
			b.WriteString("- Status: **Completed** — every member received the pot once.\n")
		case !c.Filled:
			b.WriteString("- Status: **Open** — waiting for " + strconv.Itoa(c.MaxMembers-len(c.Members)) + " more member(s) to join.\n")
		default:
			b.WriteString("- Status: **Active**, round " + strconv.Itoa(c.Round+1) + "\n")
			b.WriteString("- Pot so far: " + formatGNOT(c.Pot) + " GNOT\n")
			if len(c.Queue) > 0 {
				b.WriteString("- Next to receive: `" + string(c.Queue[0]) + "`\n")
			}
			waiting := []string{}
			for _, m := range c.Members {
				if !c.PaidThisRound[m] {
					waiting = append(waiting, "`"+string(m)+"`")
				}
			}
			if len(waiting) == 0 {
				b.WriteString("- Everyone has paid. Anyone can trigger the payout now.\n")
			} else {
				b.WriteString("- Still needs to pay: " + strings.Join(waiting, ", ") + "\n")
			}
			b.WriteString("- Round deadline: block " + strconv.FormatInt(c.RoundStartHeight+c.DeadlineBlocks, 10) +
				" (after that, anyone can expire the round and refund payers)\n")
		}
		b.WriteString("\n| Member | Paid this round | Received pot |\n|---|---|---|\n")
		for _, m := range c.Members {
			paid := "no"
			if c.PaidThisRound[m] {
				paid = "yes"
			}
			recv := "no"
			if c.Received[m] {
				recv = "yes"
			}
			b.WriteString("| `" + string(m) + "` | " + paid + " | " + recv + " |\n")
		}
		if len(c.Queue) > 0 && c.Filled && c.active() {
			b.WriteString("\nPayout order (shuffled when the circle filled):\n")
			for i, m := range c.Queue {
				b.WriteString(strconv.Itoa(i+1) + ". `" + string(m) + "`\n")
			}
		}
		if len(c.Payouts) > 0 {
			b.WriteString("\nPayout history:\n")
			for i, p := range c.Payouts {
				b.WriteString(strconv.Itoa(i+1) + ". `" + string(p) + "`\n")
			}
		}
		b.WriteString("\n")
	}
	return b.String()
}

// Package lanternpost is Lantern Post: red-envelope drops on Gno.land.
//
// A sender locks GNOT into a "lantern" split into N envelopes — equal
// shares, or lucky-draw shares pre-computed on chain. Anyone holding the
// pass-phrase (or nobody, for a public drop) claims one envelope, first
// come first served, one per address. Whatever is left when the lantern
// burns out goes back to the sender. The realm takes no fee and has no
// admin: coins leave only to a claimer or back to the sender.
//
// Pass-phrases are stored as sha256(normalize(answer)); see HashAnswer.
// A short pass-phrase can be brute-forced off chain, so treat it like a
// party password, not a vault key — the demo page says the same.
package lanternpost

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	Denom      = "ugnot"
	MinSlots   = 1
	MaxSlots   = 100
	MinExpiry  = int64(60)             // seconds
	MaxExpiry  = int64(30 * 24 * 3600) // 30 days
	MaxMessage = 140
	ModeEqual  = 0
	ModeLucky  = 1
)

// Drop is one lantern: a pot split into claimable envelopes.
type Drop struct {
	ID        uint64
	Sender    address
	Message   string
	AnswerH   string // hex sha256 of normalized pass-phrase, "" = public
	Mode      int
	Total     int64 // ugnot locked at creation
	Shares    []int64
	Claimed   int // envelopes taken
	PaidOut   int64
	ExpiresAt int64 // unix seconds
	CreatedAt int64
	Height    int64
	Refunded  bool
	Claimers  *avl.Tree // address string -> int64 share paid
}

var (
	drops       = avl.NewTree() // id string -> *Drop
	nextID      uint64
	totalLocked int64 // ugnot ever locked
	totalPaid   int64 // ugnot paid to claimers
	totalRefund int64
	sentBy      = avl.NewTree() // address -> int64 drops created
	claimedBy   = avl.NewTree() // address -> int64 ugnot won
)

// HashAnswer returns the commitment a sender passes to CreateDrop.
// Normalization: trim, lower-case, collapse inner whitespace.
func HashAnswer(answer string) string {
	h := sha256.Sum256([]byte(normalize(answer)))
	return hexEncode(h[:])
}

func hexEncode(b []byte) string {
	const digits = "0123456789abcdef"
	out := make([]byte, len(b)*2)
	for i, c := range b {
		out[i*2] = digits[c>>4]
		out[i*2+1] = digits[c&0xf]
	}
	return string(out)
}

func normalize(s string) string {
	return strings.Join(strings.Fields(strings.ToLower(strings.TrimSpace(s))), " ")
}

// CreateDrop locks the ugnot sent with the call into a new lantern.
// slots envelopes, mode 0=equal 1=lucky, answerHash from HashAnswer
// ("" for a public drop), expirySeconds from now. Returns the drop id.
func CreateDrop(cur realm, message, answerHash string, slots, mode int, expirySeconds int64) uint64 {
	sender, sent := receive(cur)
	if slots < MinSlots || slots > MaxSlots {
		panic("slots must be 1..100")
	}
	if mode != ModeEqual && mode != ModeLucky {
		panic("mode must be 0 (equal) or 1 (lucky)")
	}
	if expirySeconds < MinExpiry || expirySeconds > MaxExpiry {
		panic("expiry must be 60s..30d")
	}
	if len(message) > MaxMessage {
		panic("message too long (140 chars)")
	}
	if answerHash != "" && !isHex64(answerHash) {
		panic("answerHash must be 64 hex chars or empty")
	}
	if sent < int64(slots) {
		panic("send at least 1 ugnot per envelope")
	}
	now := time.Now().Unix()
	nextID++
	d := &Drop{
		ID: nextID, Sender: sender, Message: message,
		AnswerH: strings.ToLower(answerHash), Mode: mode, Total: sent,
		ExpiresAt: now + expirySeconds, CreatedAt: now,
		Height: runtime.ChainHeight(), Claimers: avl.NewTree(),
	}
	if mode == ModeEqual {
		d.Shares = equalShares(sent, slots)
	} else {
		d.Shares = luckyShares(sent, slots, sender, d.ID, d.Height)
	}
	drops.Set(strconv.FormatUint(d.ID, 10), d)
	totalLocked += sent
	bump(sentBy, sender, 1)
	return d.ID
}

// Claim takes one envelope from drop id. Pass the pass-phrase ("" for a
// public drop). One envelope per address; sender may not claim own drop.
func Claim(cur realm, id uint64, answer string) int64 {
	d := mustDrop(id)
	caller := cur.Previous().Address()
	if d.Refunded {
		panic("drop already refunded")
	}
	if time.Now().Unix() >= d.ExpiresAt {
		panic("drop expired")
	}
	if d.Claimed >= len(d.Shares) {
		panic("all envelopes claimed")
	}
	if caller == d.Sender {
		panic("sender cannot claim own drop")
	}
	if d.Claimers.Has(caller.String()) {
		panic("already claimed from this drop")
	}
	if d.AnswerH != "" && HashAnswer(answer) != d.AnswerH {
		panic("wrong pass-phrase")
	}
	share := d.Shares[d.Claimed]
	d.Claimed++
	d.PaidOut += share
	d.Claimers.Set(caller.String(), share)
	totalPaid += share
	bump(claimedBy, caller, share)
	pay(cur, caller, share)
	return share
}

// Refund returns every unclaimed envelope to the sender once the drop
// has expired. Anyone may call it; coins only ever go to the sender.
func Refund(cur realm, id uint64) int64 {
	d := mustDrop(id)
	if d.Refunded {
		panic("already refunded")
	}
	if time.Now().Unix() < d.ExpiresAt {
		panic("drop not expired yet")
	}
	left := d.Total - d.PaidOut
	d.Refunded = true
	totalRefund += left
	if left > 0 {
		pay(cur, d.Sender, left)
	}
	return left
}

// Cancel refunds the whole pot to the sender, only before any claim.
func Cancel(cur realm, id uint64) int64 {
	d := mustDrop(id)
	if cur.Previous().Address() != d.Sender {
		panic("only the sender can cancel")
	}
	if d.Refunded {
		panic("already refunded")
	}
	if d.Claimed > 0 {
		panic("already claimed; wait for expiry to refund the rest")
	}
	d.Refunded = true
	totalRefund += d.Total
	pay(cur, d.Sender, d.Total)
	return d.Total
}

// Stats returns realm-wide totals.
func Stats() (dropsCreated uint64, locked, paid, refunded int64) {
	return nextID, totalLocked, totalPaid, totalRefund
}

// DropInfo returns a one-line summary of a drop ("" if missing).
func DropInfo(id uint64) string {
	v := drops.Get(strconv.FormatUint(id, 10))
	if v == nil {
		return ""
	}
	d := v.(*Drop)
	return ufmt.Sprintf("id=%d sender=%s mode=%d total=%d claimed=%d/%d paid=%d expires=%d refunded=%v",
		d.ID, d.Sender, d.Mode, d.Total, d.Claimed, len(d.Shares), d.PaidOut, d.ExpiresAt, d.Refunded)
}

// Held returns ugnot the realm should currently hold for live drops.
func Held() int64 { return totalLocked - totalPaid - totalRefund }

// ---- internals ----

func receive(cur realm) (address, int64) {
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user with -send")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("attach ugnot with -send")
	}
	return cur.Previous().Address(), sent[0].Amount
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(Denom, amount)))
}

func mustDrop(id uint64) *Drop {
	v := drops.Get(strconv.FormatUint(id, 10))
	if v == nil {
		panic("no such drop")
	}
	return v.(*Drop)
}

func bump(t *avl.Tree, addr address, delta int64) {
	k := addr.String()
	if v := t.Get(k); v != nil {
		t.Set(k, v.(int64)+delta)
	} else {
		t.Set(k, delta)
	}
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
			return false
		}
	}
	return true
}

// equalShares splits total into slots; remainder goes 1 ugnot at a time
// to the first envelopes. Sum is always exactly total.
func equalShares(total int64, slots int) []int64 {
	shares := make([]int64, slots)
	base := total / int64(slots)
	rem := total - base*int64(slots)
	for i := range shares {
		shares[i] = base
		if int64(i) < rem {
			shares[i]++
		}
	}
	return shares
}

// luckyShares pre-computes a WeChat-style lucky split: each envelope gets
// a pseudo-random weight in [1,100] seeded by sender+id+height, shares
// are proportional with a 1-ugnot floor, and the last envelope takes the
// remainder so the sum is exact. Shares are fixed at creation and public
// in state — the luck is which envelope you reach first, not hidden math.
func luckyShares(total int64, slots int, sender address, id uint64, height int64) []int64 {
	if slots == 1 {
		return []int64{total}
	}
	seed := sha256.Sum256([]byte(sender.String() + ":" + strconv.FormatUint(id, 10) + ":" + strconv.FormatInt(height, 10)))
	weights := make([]int64, slots)
	var wsum int64
	x := uint64(seed[0])<<56 | uint64(seed[1])<<48 | uint64(seed[2])<<40 | uint64(seed[3])<<32 |
		uint64(seed[4])<<24 | uint64(seed[5])<<16 | uint64(seed[6])<<8 | uint64(seed[7])
	for i := range weights {
		// xorshift64*
		x ^= x >> 12
		x ^= x << 25
		x ^= x >> 27
		w := int64((x*2685821657736338717)>>59)%100 + 1
		weights[i] = w
		wsum += w
	}
	shares := make([]int64, slots)
	rest := total - int64(slots) // 1 ugnot floor each
	var assigned int64
	for i := 0; i < slots-1; i++ {
		s := 1 + rest*weights[i]/wsum
		shares[i] = s
		assigned += s
	}
	shares[slots-1] = total - assigned
	return shares
}

// escapeMD neutralizes markdown/HTML in user text for Render pages.
func escapeMD(s string) string {
	r := strings.NewReplacer("\\", "\\\\", "`", "\\`", "*", "\\*", "_", "\\_",
		"[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;", "|", "\\|", "\n", " ")
	return r.Replace(s)
}

func gnot(ugnot int64) string {
	return ufmt.Sprintf("%d.%06d GNOT", ugnot/1000000, ugnot%1000000)
}

func status(d *Drop, now int64) string {
	switch {
	case d.Refunded:
		return "refunded"
	case d.Claimed >= len(d.Shares):
		return "fully claimed 🎉"
	case now >= d.ExpiresAt:
		return "expired — refundable"
	default:
		return "open 🏮"
	}
}

// Render draws the public board (""), one drop ("<id>"), or leaders.
func Render(path string) string {
	now := time.Now().Unix()
	if path == "leaders" {
		return renderLeaders()
	}
	if path != "" {
		id, err := strconv.ParseUint(path, 10, 64)
		if err != nil || drops.Get(path) == nil {
			return "# Lantern Post\n\nNo such drop."
		}
		_ = id
		return renderDrop(mustDrop(id), now)
	}
	var sb strings.Builder
	sb.WriteString("# 🏮 Lantern Post — red envelopes on Gno.land\n\n")
	sb.WriteString("Lock GNOT into a lantern, split it into envelopes (equal or lucky-draw), " +
		"share the pass-phrase, and friends claim one envelope each. " +
		"Unclaimed GNOT returns to the sender at expiry. No fees, no admin.\n\n")
	sb.WriteString(ufmt.Sprintf("**%d drops · %s locked · %s claimed · %s refunded · %s still held**\n\n",
		nextID, gnot(totalLocked), gnot(totalPaid), gnot(totalRefund), gnot(Held())))
	if nextID == 0 {
		sb.WriteString("No lanterns yet. Light the first one with `CreateDrop`.\n")
	}
	for i := nextID; i >= 1; i-- {
		d := mustDrop(i)
		sb.WriteString(ufmt.Sprintf("- **#%d** %s — %s · %d/%d envelopes · %s · expires %s\n",
			d.ID, escapeMD(d.Message), status(d, now), d.Claimed, len(d.Shares),
			gnot(d.Total), time.Unix(d.ExpiresAt, 0).UTC().Format("2006-01-02 15:04 UTC")))
		if i == 1 {
			break
		}
	}
	sb.WriteString("\n## How to play\n\n")
	sb.WriteString("1. Sender: `CreateDrop(message, HashAnswer(passPhrase), slots, mode, expirySeconds)` with `-send <ugnot>` (mode 0 equal, 1 lucky; empty hash = public).\n")
	sb.WriteString("2. Friend: `Claim(id, passPhrase)` — one envelope per address.\n")
	sb.WriteString("3. After expiry anyone calls `Refund(id)`; leftovers return to the sender.\n")
	return sb.String()
}

func renderDrop(d *Drop, now int64) string {
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# 🏮 Lantern #%d\n\n", d.ID))
	sb.WriteString(ufmt.Sprintf("> %s\n\n", escapeMD(d.Message)))
	mode := "equal"
	if d.Mode == ModeLucky {
		mode = "lucky-draw"
	}
	lock := "public (no pass-phrase)"
	if d.AnswerH != "" {
		lock = "pass-phrase required"
	}
	sb.WriteString(ufmt.Sprintf("- Status: **%s**\n- Sender: `%s`\n- Pot: %s (%s, %s)\n- Claimed: %d/%d envelopes, %s paid\n- Expires: %s\n\n",
		status(d, now), d.Sender, gnot(d.Total), mode, lock, d.Claimed, len(d.Shares),
		gnot(d.PaidOut), time.Unix(d.ExpiresAt, 0).UTC().Format("2006-01-02 15:04 UTC")))
	sb.WriteString("## Envelopes\n\n")
	for i, s := range d.Shares {
		mark := "🧧 waiting"
		if i < d.Claimed {
			mark = "opened"
		}
		sb.WriteString(ufmt.Sprintf("- #%d %s — %s\n", i+1, gnot(s), mark))
	}
	if d.Claimers.Size() > 0 {
		sb.WriteString("\n## Claimers\n\n")
		d.Claimers.Iterate("", "", func(k string, v interface{}) bool {
			sb.WriteString(ufmt.Sprintf("- `%s` took %s\n", k, gnot(v.(int64))))
			return false
		})
	}
	return sb.String()
}

func renderLeaders() string {
	var sb strings.Builder
	sb.WriteString("# 🏮 Lantern Post leaders\n\n## Most claimed\n\n")
	claimedBy.Iterate("", "", func(k string, v interface{}) bool {
		sb.WriteString(ufmt.Sprintf("- `%s` — %s\n", k, gnot(v.(int64))))
		return false
	})
	sb.WriteString("\n## Lanterns lit\n\n")
	sentBy.Iterate("", "", func(k string, v interface{}) bool {
		sb.WriteString(ufmt.Sprintf("- `%s` — %d drops\n", k, v.(int64)))
		return false
	})
	return sb.String()
}

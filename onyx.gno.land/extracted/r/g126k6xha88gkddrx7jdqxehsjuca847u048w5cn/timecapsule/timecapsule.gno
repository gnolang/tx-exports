// Package timecapsule implements "Capsule": on-chain time capsules.
//
// Anyone can seal a short text message (max 280 runes), optionally locking
// ugnot with it, until a chosen future block height. Once that height is
// reached, anyone can reveal the capsule. Any locked coins are then paid to
// the author.
//
// HONESTY NOTE: "sealed" is NOT encrypted. The message is stored on-chain in
// plaintext. Anyone can read it in the Seal transaction's data and in the
// realm's state. "Sealed" only means that this realm's own views (Render and
// GetCapsule) hide the message until it is revealed. Do not put secrets in a
// capsule.
package timecapsule

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	runtime "chain/runtime"
	unsafe "chain/runtime/unsafe"
)

const (
	denom           = "ugnot"
	maxMessageRunes = 280
	// maxHorizon is the furthest in the future (in blocks) a capsule may be sealed.
	maxHorizon int64 = 5000000
	// maxListed caps how many capsules the home view lists (newest first).
	maxListed = 100
)

// Capsule is a single time capsule.
// Message is stored in plaintext (see the package doc). It is hidden only in views.
type Capsule struct {
	ID           int64
	Author       address
	Message      string
	SealedAt     int64
	UnlockHeight int64
	Locked       int64 // ugnot locked with the capsule
	Revealed     bool
	Paid         bool
}

// capsules holds all capsules. A capsule's ID is its index + 1.
var capsules []*Capsule

// Seal stores a new capsule that stays hidden in this realm's views until
// unlockHeight. Any ugnot sent with the call are locked and paid to the
// author on reveal. It returns the new capsule ID as a string.
//
// The locked amount comes from OriginSend, which describes the origin tx's
// coin envelope. That envelope alone can't be trusted: if the call came
// through an intermediate realm, that realm may have kept the coins. Instead
// of checking the caller type, Seal checks that this realm's real ugnot
// balance covers every outstanding obligation: the Locked amounts of all
// unpaid capsules, plus the new one. Coins sent with the call have already
// landed in the realm before Seal runs, so they count toward the balance. If
// the declared coins never arrived, the balance falls short and Seal panics.
//
// Limitation: any surplus balance (coins sent to the realm outside of Seal)
// can cover a declaration whose coins never arrived. Existing capsules stay
// fully funded either way.
func Seal(cur realm, message string, unlockHeight int64) string {
	prev := cur.Previous()

	if strings.TrimSpace(message) == "" {
		panic("timecapsule: message is empty")
	}
	if n := len([]rune(message)); n > maxMessageRunes {
		panic("timecapsule: message too long (" + itoa(int64(n)) + " runes, max " + itoa(maxMessageRunes) + ")")
	}

	height := runtime.ChainHeight()
	if unlockHeight <= height {
		panic("timecapsule: unlock height must be greater than current height " + itoa(height))
	}
	if unlockHeight > height+maxHorizon {
		panic("timecapsule: unlock height too far in the future (max " + itoa(height+maxHorizon) + ")")
	}

	sent := unsafe.OriginSend()
	for _, c := range sent {
		if c.Denom != denom && c.Amount > 0 {
			panic("timecapsule: only " + denom + " can be locked, got " + c.Denom)
		}
	}
	locked := sent.AmountOf(denom)
	if locked < 0 {
		locked = 0
	}

	// The realm's real balance must cover everything it still owes authors,
	// including the coins this capsule declares.
	obligations := locked
	for _, existing := range capsules {
		if !existing.Paid {
			obligations += existing.Locked
		}
	}
	rb := banker.NewReadonlyBanker()
	bal := rb.GetCoin(cur.Address(), denom)
	if bal < obligations {
		panic("timecapsule: realm balance does not cover locked obligations")
	}

	c := &Capsule{
		ID:           int64(len(capsules)) + 1,
		Author:       prev.Address(),
		Message:      message,
		SealedAt:     height,
		UnlockHeight: unlockHeight,
		Locked:       locked,
	}
	capsules = append(capsules, c)
	return itoa(c.ID)
}

// Reveal opens capsule id once its unlock height has been reached. Anyone may
// call it. Locked coins (if any) are paid to the author exactly once.
func Reveal(cur realm, id int64) {
	c := mustGet(id)
	if c.Revealed {
		panic("timecapsule: capsule " + itoa(id) + " already revealed")
	}
	height := runtime.ChainHeight()
	if height < c.UnlockHeight {
		panic("timecapsule: capsule " + itoa(id) + " is sealed until block " + itoa(c.UnlockHeight) +
			" (" + itoa(c.UnlockHeight-height) + " blocks remaining)")
	}

	// Update state before moving coins. If the send panics, the whole tx reverts.
	c.Revealed = true
	if c.Locked > 0 && !c.Paid {
		c.Paid = true
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), c.Author, chain.NewCoins(chain.NewCoin(denom, c.Locked)))
	}
}

// GetCapsule returns a one-line summary of capsule id. The message is shown
// only if the capsule is revealed or the caller is its author. Otherwise it
// shows <sealed>. This is view-level hiding only. The plaintext is still in
// chain state.
func GetCapsule(cur realm, id int64) string {
	c := mustGet(id)
	viewer := cur.Previous().Address()
	msg := "<sealed>"
	if c.Revealed || viewer == c.Author {
		msg = c.Message
	}
	return "#" + itoa(c.ID) +
		" | author: " + c.Author.String() +
		" | sealed at: " + itoa(c.SealedAt) +
		" | unlocks at: " + itoa(c.UnlockHeight) +
		" | locked: " + itoa(c.Locked) + denom +
		" | status: " + statusWord(c) +
		" | message: " + msg
}

// Render serves the gnoweb views:
//
//	""            -> home: intro, current height, capsule table
//	"capsule/<id>" -> capsule detail
//	anything else -> not found
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "capsule/") {
		idStr := strings.TrimPrefix(path, "capsule/")
		id, err := strconv.ParseInt(idStr, 10, 64)
		if err != nil {
			return renderNotFound("capsule " + idStr)
		}
		c := getCapsule(id)
		if c == nil {
			return renderNotFound("capsule " + idStr)
		}
		return renderDetail(c)
	}
	return renderNotFound(path)
}

// ---- views ----

func renderHome() string {
	height := runtime.ChainHeight()
	out := "# ⏳ Capsule: on-chain time capsules\n\n"
	out += "Seal a short message (up to 280 characters) until a future block height, " +
		"optionally locking ugnot with it. After that height, anyone can reveal it, " +
		"and any locked coins are paid to the author.\n\n"
	out += "> **Note:** \"sealed\" means hidden in this realm's views, **not encrypted**. " +
		"Messages are stored on-chain in plaintext and are visible in transaction data and realm state.\n\n"
	out += "**Current height:** " + itoa(height) + " · **Capsules:** " + itoa(int64(len(capsules))) + "\n\n"

	if len(capsules) == 0 {
		out += "_No capsules yet. Be the first to seal one._\n"
		return out
	}

	out += "| ID | Author | Sealed at | Unlock height | Locked | Status |\n"
	out += "|---|---|---|---|---|---|\n"
	listed := 0
	for i := len(capsules) - 1; i >= 0 && listed < maxListed; i-- {
		c := capsules[i]
		out += "| [#" + itoa(c.ID) + "](:capsule/" + itoa(c.ID) + ")" +
			" | " + escapeMD(c.Author.String()) +
			" | " + itoa(c.SealedAt) +
			" | " + itoa(c.UnlockHeight) +
			" | " + formatLocked(c.Locked) +
			" | " + statusLine(c, height) + " |\n"
		listed++
	}
	if len(capsules) > maxListed {
		out += "\n_Showing the newest " + itoa(maxListed) + " capsules._\n"
	}
	return out
}

func renderDetail(c *Capsule) string {
	height := runtime.ChainHeight()
	out := "# Capsule #" + itoa(c.ID) + "\n\n"
	out += "[← All capsules](:)\n\n"
	out += "- **Author:** " + escapeMD(c.Author.String()) + "\n"
	out += "- **Sealed at block:** " + itoa(c.SealedAt) + "\n"
	out += "- **Unlocks at block:** " + itoa(c.UnlockHeight) + "\n"
	out += "- **Locked:** " + formatLocked(c.Locked)
	if c.Locked > 0 {
		if c.Paid {
			out += " (paid to author)"
		} else {
			out += " (paid to author on reveal)"
		}
	}
	out += "\n"
	out += "- **Status:** " + statusLine(c, height) + "\n\n"

	out += "## Message\n\n"
	if c.Revealed {
		out += "> " + escapeMD(c.Message) + "\n"
	} else {
		out += "_Hidden until revealed._ (Reminder: hidden in this view only. The message is plaintext on-chain.)\n"
	}
	return out
}

func renderNotFound(what string) string {
	return "# Not found\n\n" +
		"Nothing here for `" + strings.ReplaceAll(what, "`", "'") + "`.\n\n" +
		"[← All capsules](:)\n"
}

// ---- helpers ----

func getCapsule(id int64) *Capsule {
	if id < 1 || id > int64(len(capsules)) {
		return nil
	}
	return capsules[id-1]
}

func mustGet(id int64) *Capsule {
	c := getCapsule(id)
	if c == nil {
		panic("timecapsule: capsule " + itoa(id) + " not found")
	}
	return c
}

func statusWord(c *Capsule) string {
	if c.Revealed {
		return "REVEALED"
	}
	return "SEALED"
}

func statusLine(c *Capsule, height int64) string {
	if c.Revealed {
		return "🔓 revealed"
	}
	if height >= c.UnlockHeight {
		return "🔒 sealed (unlockable now)"
	}
	return "🔒 sealed (" + itoa(c.UnlockHeight-height) + " blocks remaining)"
}

func formatLocked(amount int64) string {
	if amount <= 0 {
		return "none"
	}
	return itoa(amount) + " ugnot"
}

func itoa(n int64) string {
	return strconv.FormatInt(n, 10)
}

// escapeMD makes user text safe for inline markdown and table cells. It
// backslash-escapes markdown control characters and turns newlines and tabs
// into spaces.
func escapeMD(s string) string {
	out := ""
	for _, r := range s {
		switch r {
		case '\n', '\r', '\t':
			out += " "
		case '\\', '`', '*', '_', '[', ']', '(', ')', '|', '<', '>', '#', '!', '~':
			out += "\\" + string(r)
		default:
			out += string(r)
		}
	}
	return out
}

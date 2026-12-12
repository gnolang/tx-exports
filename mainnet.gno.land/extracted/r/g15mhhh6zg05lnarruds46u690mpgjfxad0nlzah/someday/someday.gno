// Someday is a small time-capsule realm.
//
// A capsule holds a letter, an optional GNOT gift, and a date. The letter can
// be public (readable by anyone once the date arrives) or encrypted by the
// sender's browser before it ever reaches the chain. Only the recipient can
// collect the gift, and only after the unlock time. The sender can cancel a
// still-locked capsule and get the gift back; after the unlock time the gift
// belongs to the recipient, whether or not they have shown up yet.
//
// There is no owner, pause switch, fee, or upgrade key here. The rules are the
// whole product.
package someday

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	// MinLockSeconds keeps a capsule from being opened in the same breath.
	// Five minutes also makes the testnet demo practical.
	MinLockSeconds int64 = 300
	// MaxLockSeconds is 100 years. A typo should not create a capsule that
	// outlives the heat death of the UI.
	MaxLockSeconds int64 = 100 * 365 * 24 * 60 * 60

	MaxTitleBytes   = 120
	MaxPayloadBytes = 4096
	MaxGiftUgnot    = int64(1_000_000_000_000) // 1,000,000 GNOT

	// realmPath is only used to make gnoweb links absolute. The deploy script
	// replaces it together with the module path in gnomod.toml.
	realmPath = "gno.land/r/g15mhhh6zg05lnarruds46u690mpgjfxad0nlzah/someday"

	StatusSealed   = "sealed"
	StatusOpened   = "opened"
	StatusCanceled = "canceled"
)

// Capsule is the complete on-chain record. Payload is plain text for a public
// capsule and browser-encrypted ciphertext for a private one.
type Capsule struct {
	ID        uint64
	Sender    address
	Recipient address
	CreatedAt int64
	UnlockAt  int64
	OpenedAt  int64
	Title     string
	Payload   string
	Encrypted bool
	Gift      int64
	Status    string
}

var (
	capsules          = map[uint64]*Capsule{}
	inboxIDs          = map[address][]uint64{}
	outboxIDs         = map[address][]uint64{}
	nextID     uint64 = 1
	totalGifts int64
	opened     uint64
)

// Seal creates a capsule and returns its ID. Any ugnot included with the call
// becomes the recipient's gift. Public letters are visible on-chain from day
// one; private letters must be encrypted before calling Seal.
func Seal(
	cur realm,
	recipient address,
	unlockAt int64,
	title string,
	payload string,
	encrypted bool,
) uint64 {
	caller := directCaller(cur)
	now := time.Now().Unix()

	if recipient == "" {
		panic("recipient is required")
	}
	if !recipient.IsValid() {
		panic("invalid recipient address")
	}
	if unlockAt < now+MinLockSeconds {
		panic("unlock must be at least 5 minutes in the future")
	}
	if unlockAt > now+MaxLockSeconds {
		panic("unlock is too far in the future")
	}

	title = strings.TrimSpace(title)
	title = strings.ReplaceAll(title, "\n", " ")
	title = strings.ReplaceAll(title, "\r", " ")
	payload = strings.TrimSpace(payload)
	if title == "" {
		panic("title is required")
	}
	if len(title) > MaxTitleBytes {
		panic("title is too long")
	}
	if payload == "" {
		panic("letter is required")
	}
	if len(payload) > MaxPayloadBytes {
		panic("letter is too long")
	}

	gift := originUgnot()
	if gift > MaxGiftUgnot {
		panic("gift is too large")
	}

	id := nextID
	nextID++

	c := &Capsule{
		ID:        id,
		Sender:    caller,
		Recipient: recipient,
		CreatedAt: now,
		UnlockAt:  unlockAt,
		Title:     title,
		Payload:   payload,
		Encrypted: encrypted,
		Gift:      gift,
		Status:    StatusSealed,
	}
	capsules[id] = c
	inboxIDs[recipient] = append(inboxIDs[recipient], id)
	outboxIDs[caller] = append(outboxIDs[caller], id)
	totalGifts += gift

	chain.Emit(
		"CapsuleSealed",
		"id", strconv.FormatUint(id, 10),
		"sender", caller.String(),
		"recipient", recipient.String(),
		"unlockAt", strconv.FormatInt(unlockAt, 10),
		"gift", strconv.FormatInt(gift, 10),
	)
	return id
}

// Open is called by the recipient after the unlock time. It releases the
// attached gift and marks the capsule opened. Opening is deliberately
// separate from reading: a public letter becomes readable at UnlockAt even if
// its recipient never opens it.
func Open(cur realm, id uint64) {
	caller := directCaller(cur)
	c := mustCapsule(id)

	if c.Recipient != caller {
		panic("only the recipient can open this capsule")
	}
	if c.Status == StatusCanceled {
		panic("capsule was canceled")
	}
	if c.Status == StatusOpened {
		panic("capsule is already open")
	}

	now := time.Now().Unix()
	if now < c.UnlockAt {
		panic("capsule is still locked")
	}

	c.Status = StatusOpened
	c.OpenedAt = now
	opened++

	if c.Gift > 0 {
		totalGifts -= c.Gift
		sendUgnot(cur, caller, c.Gift)
	}

	chain.Emit(
		"CapsuleOpened",
		"id", strconv.FormatUint(id, 10),
		"recipient", caller.String(),
		"gift", strconv.FormatInt(c.Gift, 10),
	)
}

// Cancel lets the sender recover the gift while the capsule is still locked.
// Once UnlockAt arrives this door closes, even if the recipient has not opened
// the capsule yet.
func Cancel(cur realm, id uint64) {
	caller := directCaller(cur)
	c := mustCapsule(id)

	if c.Sender != caller {
		panic("only the sender can cancel this capsule")
	}
	if c.Status == StatusCanceled {
		panic("capsule is already canceled")
	}
	if c.Status == StatusOpened {
		panic("capsule is already open")
	}
	if time.Now().Unix() >= c.UnlockAt {
		panic("unlock time has passed")
	}

	c.Status = StatusCanceled
	if c.Gift > 0 {
		totalGifts -= c.Gift
		sendUgnot(cur, caller, c.Gift)
	}

	chain.Emit(
		"CapsuleCanceled",
		"id", strconv.FormatUint(id, 10),
		"sender", caller.String(),
		"gift", strconv.FormatInt(c.Gift, 10),
	)
}

// --- read helpers -----------------------------------------------------------

func CapsuleJSON(id uint64) string {
	c := capsules[id]
	if c == nil {
		return ""
	}
	return marshalCapsule(c)
}

func RecentJSON(limit uint64) string {
	if limit == 0 || limit > 50 {
		limit = 20
	}

	ids := make([]uint64, 0, limit)
	for id := nextID - 1; id > 0 && uint64(len(ids)) < limit; id-- {
		ids = append(ids, id)
	}
	return marshalIDs(ids)
}

func InboxJSON(recipient address, limit uint64) string {
	return marshalIDs(lastIDs(inboxIDs[recipient], limit))
}

func OutboxJSON(sender address, limit uint64) string {
	return marshalIDs(lastIDs(outboxIDs[sender], limit))
}

func StatsJSON() string {
	return `{"capsules":` + strconv.FormatUint(nextID-1, 10) +
		`,"opened":` + strconv.FormatUint(opened, 10) +
		`,"lockedUgnot":` + strconv.FormatInt(totalGifts, 10) + `}`
}

func TotalCapsules() uint64 { return nextID - 1 }
func LockedUgnot() int64    { return totalGifts }

// --- internals --------------------------------------------------------------

func directCaller(cur realm) address {
	// OriginSend only describes the coins that actually reached this realm
	// when the call came straight from a user wallet.
	if !cur.Previous().IsUserCall() {
		panic("direct wallet calls only")
	}
	return cur.Previous().Address()
}

func originUgnot() int64 {
	var total int64
	for _, coin := range unsafe.OriginSend() {
		if coin.Denom != "ugnot" {
			panic("only ugnot gifts are supported")
		}
		if coin.Amount <= 0 {
			panic("invalid gift amount")
		}
		if coin.Amount > MaxGiftUgnot || total > MaxGiftUgnot-coin.Amount {
			panic("gift is too large")
		}
		total += coin.Amount
	}
	return total
}

func sendUgnot(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

func mustCapsule(id uint64) *Capsule {
	c := capsules[id]
	if c == nil {
		panic("capsule not found")
	}
	return c
}

func lastIDs(ids []uint64, limit uint64) []uint64 {
	if limit == 0 || limit > 50 {
		limit = 20
	}
	if uint64(len(ids)) < limit {
		limit = uint64(len(ids))
	}
	out := make([]uint64, 0, limit)
	for i := len(ids) - 1; i >= 0 && uint64(len(out)) < limit; i-- {
		out = append(out, ids[i])
	}
	return out
}

func marshalIDs(ids []uint64) string {
	var b strings.Builder
	b.WriteString("[")
	for i, id := range ids {
		if i > 0 {
			b.WriteString(",")
		}
		if c := capsules[id]; c != nil {
			b.WriteString(marshalCapsule(c))
		}
	}
	b.WriteString("]")
	return b.String()
}

func marshalCapsule(c *Capsule) string {
	return `{"id":` + jsonString(strconv.FormatUint(c.ID, 10)) +
		`,"sender":` + jsonString(c.Sender.String()) +
		`,"recipient":` + jsonString(c.Recipient.String()) +
		`,"createdAt":` + strconv.FormatInt(c.CreatedAt, 10) +
		`,"unlockAt":` + strconv.FormatInt(c.UnlockAt, 10) +
		`,"openedAt":` + strconv.FormatInt(c.OpenedAt, 10) +
		`,"title":` + jsonString(c.Title) +
		`,"payload":` + jsonString(c.Payload) +
		`,"encrypted":` + strconv.FormatBool(c.Encrypted) +
		`,"gift":` + jsonString(strconv.FormatInt(c.Gift, 10)) +
		`,"status":` + jsonString(c.Status) + `}`
}

// jsonString quotes a UTF-8 string for the read API. Gno's standard library
// does not include encoding/json, and this realm deliberately has no package
// dependencies, so the small encoder lives here.
func jsonString(s string) string {
	const hex = "0123456789abcdef"
	var b strings.Builder
	b.WriteString(`"`)
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"', '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(`\u00`)
				b.WriteByte(hex[c>>4])
				b.WriteByte(hex[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteString(`"`)
	return b.String()
}

// --- gnoweb -----------------------------------------------------------------

func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "about":
		return renderAbout()
	case strings.HasPrefix(path, "c/"):
		id, ok := parseID(strings.TrimPrefix(path, "c/"))
		if !ok {
			return "# Not found\n\nThat capsule does not exist."
		}
		return renderCapsule(id)
	case strings.HasPrefix(path, "inbox/"):
		return renderMailbox("Inbox", inboxIDs[address(strings.TrimPrefix(path, "inbox/"))])
	case strings.HasPrefix(path, "sent/"):
		return renderMailbox("Sent", outboxIDs[address(strings.TrimPrefix(path, "sent/"))])
	default:
		return "# Not found\n\nTry the [capsule list](/r/" + realmWebPath() + ") or [about](/r/" + realmWebPath() + ":about) page."
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Someday\n\n")
	b.WriteString("A letter. A little GNOT. A date worth waiting for.\n\n")
	b.WriteString("Write something now, choose when it can be opened, and let the chain keep it until then. ")
	b.WriteString("The recipient can collect an attached gift only after the unlock time.\n\n")
	b.WriteString("**" + strconv.FormatUint(nextID-1, 10) + "** capsules sealed · **")
	b.WriteString(formatGnot(totalGifts) + " GNOT** waiting to be opened\n\n")
	b.WriteString("[About Someday](/r/" + realmWebPath() + ":about) · Use the Someday web app to seal or open a capsule\n\n")

	if nextID == 1 {
		b.WriteString("No capsules yet. The first one is yours.\n")
		return b.String()
	}

	b.WriteString("## Latest capsules\n\n")
	shown := 0
	for id := nextID - 1; id > 0 && shown < 12; id-- {
		c := capsules[id]
		if c == nil {
			continue
		}
		b.WriteString("- [" + mdInline(c.Title) + "](/r/" + realmWebPath() + ":c/" + strconv.FormatUint(id, 10) + ") — ")
		b.WriteString(capsuleStatus(c) + "\n")
		shown++
	}
	return b.String()
}

func renderCapsule(id uint64) string {
	c := capsules[id]
	if c == nil {
		return "# Not found\n\nThat capsule does not exist."
	}

	var b strings.Builder
	b.WriteString("# " + mdInline(c.Title) + "\n\n")
	b.WriteString("**" + capsuleStatus(c) + "**\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| From | `" + short(c.Sender) + "` |\n")
	b.WriteString("| To | `" + short(c.Recipient) + "` |\n")
	b.WriteString("| Opens | " + formatTime(c.UnlockAt) + " |\n")
	if c.Gift > 0 {
		b.WriteString("| Gift | " + formatGnot(c.Gift) + " GNOT |\n")
	}
	if c.OpenedAt > 0 {
		b.WriteString("| Opened | " + formatTime(c.OpenedAt) + " |\n")
	}
	b.WriteString("\n")

	if c.Status == StatusCanceled {
		b.WriteString("The sender canceled this capsule before it opened. The gift was returned.\n")
		return b.String()
	}
	if c.Encrypted {
		b.WriteString("This letter was encrypted in the sender's browser. ")
		if time.Now().Unix() >= c.UnlockAt {
			b.WriteString("Open it in the Someday web app with the passphrase shared by the sender.\n")
		} else {
			b.WriteString("It can be decrypted after the unlock time with the passphrase shared by the sender.\n")
		}
		return b.String()
	}
	if time.Now().Unix() < c.UnlockAt {
		b.WriteString("The letter is sealed. Come back at the unlock time.\n")
		return b.String()
	}

	b.WriteString("## The letter\n\n")
	for _, line := range strings.Split(md(c.Payload), "\n") {
		b.WriteString("> " + line + "\n")
	}
	return b.String()
}

func renderMailbox(title string, ids []uint64) string {
	var b strings.Builder
	b.WriteString("# " + title + "\n\n")
	if len(ids) == 0 {
		b.WriteString("Nothing here yet.\n")
		return b.String()
	}
	for i := len(ids) - 1; i >= 0; i-- {
		c := capsules[ids[i]]
		if c == nil {
			continue
		}
		b.WriteString("- [" + mdInline(c.Title) + "](/r/" + realmWebPath() + ":c/" + strconv.FormatUint(c.ID, 10) + ") — " + capsuleStatus(c) + "\n")
	}
	return b.String()
}

func renderAbout() string {
	return `# About Someday

Someday keeps a letter and, if you like, a little GNOT until a date you choose.
It is for the note you want your future self to read, the birthday message you
want to send early, and the small gift that should arrive with it.

## The rules

- The sender picks the recipient and unlock time (5 minutes to 100 years).
- Before the unlock time, the sender may cancel and recover the gift.
- At the unlock time, a public letter becomes readable by everyone.
- Only the recipient can open the capsule and collect its gift.
- After the unlock time the sender cannot take the gift back, even if the
  recipient has not opened the capsule.
- There is no admin, fee, pause button, or upgrade key.

## Public and private letters

A public letter is stored as plain text and is visible on-chain immediately;
the app simply waits to show it. A private letter is encrypted in your browser
with a passphrase before it is sent. Only the ciphertext is stored. Share the
passphrase separately and use a strong one: Someday cannot recover it, and the
chain cannot enforce who may decrypt a ciphertext.

Private encryption protects the words, not the metadata. Sender, recipient,
title, unlock time, and gift amount are public.

## For builders

Seal, Open, Cancel, and the read helpers are the entire realm. The web app in
this repository is static; it talks directly to a Gno RPC and Adena wallet.
No server, database, or indexer is needed.
`
}

func capsuleStatus(c *Capsule) string {
	switch c.Status {
	case StatusCanceled:
		return "Canceled"
	case StatusOpened:
		return "Opened"
	default:
		if time.Now().Unix() >= c.UnlockAt {
			return "Ready to open"
		}
		return "Opens " + formatTime(c.UnlockAt)
	}
}

func parseID(s string) (uint64, bool) {
	id, err := strconv.ParseUint(s, 10, 64)
	if err != nil || id == 0 {
		return 0, false
	}
	return id, true
}

func realmWebPath() string {
	return strings.TrimPrefix(realmPath, "gno.land/r/")
}

func formatTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2 Jan 2006, 15:04 UTC")
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	fraction := ugnot % 1_000_000
	if fraction == 0 {
		return strconv.FormatInt(whole, 10)
	}
	frac := strconv.FormatInt(fraction+1_000_000, 10)[1:]
	frac = strings.TrimRight(frac, "0")
	return strconv.FormatInt(whole, 10) + "." + frac
}

func short(a address) string {
	s := a.String()
	if len(s) <= 16 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func mdInline(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	return md(s)
}

func md(s string) string {
	r := strings.NewReplacer(
		"\\", "\\\\",
		"*", "\\*",
		"_", "\\_",
		"[", "\\[",
		"]", "\\]",
		"<", "\\<",
		">", "\\>",
		"`", "\\`",
	)
	return r.Replace(s)
}

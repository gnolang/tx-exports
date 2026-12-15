// Package waxseal is WaxSeal, a sealed-letter registry for Gno.land.
//
// Anyone can seal a letter: publish a SHA-256 commitment to a message
// (plus a secret salt) together with a public title, a category and an
// unlock block height. The message itself never touches the chain at
// seal time. Once the chain reaches the unlock height, anyone holding
// the message and salt can reveal it; the realm recomputes the
// commitment and only opens the letter if it matches exactly.
//
// A revealed letter therefore proves: this exact message was committed
// to by its author no later than the seal height, and was not changed
// afterwards. Use cases: predictions you cannot edit after the fact,
// embargoed announcements, letters to your future self, and
// proof-of-priority for ideas and documents.
//
// WaxSeal holds no coins and has no admin. Authorship is fixed at seal
// time; the revealer is recorded but gains nothing.
package waxseal

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Limits keep permanent state bounded. Every byte stored on Gno.land
// locks a storage deposit paid by the caller, so caps protect both the
// chain and the caller's wallet.
const (
	maxTitleLen    = 120
	maxCategoryLen = 32
	maxMessageLen  = 4000
	maxSaltLen     = 128
	minSaltLen     = 8
	pageSize       = 20
)

// Letter is one sealed (and possibly revealed) letter.
type Letter struct {
	ID           int
	Author       address
	Title        string
	Category     string
	Commitment   string // lowercase hex SHA-256, 64 chars
	SealHeight   int64
	UnlockHeight int64
	Revealed     bool
	Message      string // empty until revealed
	Salt         string // empty until revealed
	Revealer     address
	RevealHeight int64
}

var (
	letters   = avl.NewTree() // zero-padded id -> *Letter
	byAuthor  = avl.NewTree() // author + "/" + zero-padded id -> int
	nextID    int
	openCount int
)

// CommitmentFor computes the commitment for a message and salt exactly
// as Reveal verifies it:
//
//	sha256("waxseal/v1|" + len(message) + "|" + message + "|" + salt)
//
// The length prefix makes the encoding unambiguous. Compute this
// off-chain (see web/seal-helper.html) so the message stays secret
// until reveal; this exported copy exists so anyone can audit the
// scheme or verify a commitment with a read-only query.
func CommitmentFor(message, salt string) string {
	preimage := "waxseal/v1|" + strconv.Itoa(len(message)) + "|" + message + "|" + salt
	sum := sha256.Sum256([]byte(preimage))
	return hex.EncodeToString(sum[:])
}

// Seal publishes a new sealed letter and returns its ID.
//
// commitment must be the lowercase hex output of CommitmentFor.
// unlockHeight is the first block height at which Reveal will accept
// the preimage; it must not be in the past. Use a long, random salt:
// the commitment is public, so a short or predictable message with a
// weak salt can be guessed by brute force.
func Seal(cur realm, title, category, commitment string, unlockHeight int64) int {
	return seal(cur.Previous().Address(), title, category, commitment, unlockHeight)
}

// seal is the internal implementation; tests call it directly because
// panics crossing a realm boundary cannot be recovered.
func seal(author address, title, category, commitment string, unlockHeight int64) int {
	title = strings.TrimSpace(title)
	category = strings.TrimSpace(category)
	commitment = strings.ToLower(strings.TrimSpace(commitment))

	if title == "" || len(title) > maxTitleLen {
		panic("waxseal: title must be 1-" + strconv.Itoa(maxTitleLen) + " bytes")
	}
	if len(category) > maxCategoryLen {
		panic("waxseal: category must be at most " + strconv.Itoa(maxCategoryLen) + " bytes")
	}
	if !isCommitment(commitment) {
		panic("waxseal: commitment must be 64 lowercase hex characters (sha256)")
	}
	height := runtime.ChainHeight()
	if unlockHeight < height {
		panic("waxseal: unlock height is in the past")
	}

	nextID++
	letter := &Letter{
		ID:           nextID,
		Author:       author,
		Title:        title,
		Category:     category,
		Commitment:   commitment,
		SealHeight:   height,
		UnlockHeight: unlockHeight,
	}
	letters.Set(padID(letter.ID), letter)
	byAuthor.Set(author.String()+"/"+padID(letter.ID), letter.ID)
	return letter.ID
}

// Reveal opens a sealed letter by presenting its message and salt.
// Anyone may reveal (the author is already fixed on-chain), but only
// at or after the unlock height, and only if the preimage hashes to
// the sealed commitment. A wrong preimage changes nothing.
func Reveal(cur realm, id int, message, salt string) {
	reveal(cur.Previous().Address(), id, message, salt)
}

// reveal is the internal implementation (see seal).
func reveal(revealer address, id int, message, salt string) {
	letter := getLetter(id)
	if letter == nil {
		panic("waxseal: no letter with that id")
	}
	if letter.Revealed {
		panic("waxseal: letter already revealed")
	}
	height := runtime.ChainHeight()
	if height < letter.UnlockHeight {
		panic("waxseal: letter is still sealed until height " +
			strconv.FormatInt(letter.UnlockHeight, 10) +
			" (current height " + strconv.FormatInt(height, 10) + ")")
	}
	if len(message) > maxMessageLen {
		panic("waxseal: message too long")
	}
	if len(salt) < minSaltLen || len(salt) > maxSaltLen {
		panic("waxseal: salt must be " + strconv.Itoa(minSaltLen) + "-" +
			strconv.Itoa(maxSaltLen) + " bytes")
	}
	if CommitmentFor(message, salt) != letter.Commitment {
		panic("waxseal: message and salt do not match the sealed commitment")
	}
	letter.Revealed = true
	letter.Message = message
	letter.Salt = salt
	letter.Revealer = revealer
	letter.RevealHeight = height
	openCount++
}

// Stats returns (letters sealed, letters revealed, current height).
func Stats() (int, int, int64) {
	return nextID, openCount, runtime.ChainHeight()
}

// LetterSummary returns a one-line, machine-readable summary of a
// letter, or "" if the ID does not exist. Format:
//
//	id|author|sealed-or-open|sealHeight|unlockHeight|title
func LetterSummary(id int) string {
	letter := getLetter(id)
	if letter == nil {
		return ""
	}
	status := "sealed"
	if letter.Revealed {
		status = "open"
	}
	return strconv.Itoa(letter.ID) + "|" + letter.Author.String() + "|" + status +
		"|" + strconv.FormatInt(letter.SealHeight, 10) +
		"|" + strconv.FormatInt(letter.UnlockHeight, 10) +
		"|" + letter.Title
}

func getLetter(id int) *Letter {
	if id <= 0 {
		return nil
	}
	raw := letters.Get(padID(id))
	if raw == nil {
		return nil
	}
	return raw.(*Letter)
}

func isCommitment(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func padID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

// escape renders user-supplied text safely inside gnoweb markdown:
// no raw HTML, no table/link/heading injection, no line breaks except
// where the caller explicitly allows them.
func escape(s string) string {
	r := strings.NewReplacer(
		"\\", "\\\\",
		"`", "\\`",
		"*", "\\*",
		"_", "\\_",
		"#", "\\#",
		"|", "\\|",
		"[", "\\[",
		"]", "\\]",
		"<", "&lt;",
		">", "&gt;",
	)
	return r.Replace(s)
}

func escapeInline(s string) string {
	s = strings.ReplaceAll(s, "\r\n", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return escape(s)
}

// Render is the gnoweb interface.
//
//	""              home: stats, how it works, most recent letters
//	"opened"        most recently revealed letters
//	"letter/<id>"   one letter, with proof details once opened
//	"author/<addr>" letters sealed by one address
//	"about"         scheme, limits and honest caveats
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "opened":
		return renderOpened()
	case path == "about":
		return renderAbout()
	case strings.HasPrefix(path, "letter/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "letter/"))
		if err != nil {
			return "# WaxSeal\n\nThat letter id is not a number. [Back to the board](.)\n"
		}
		return renderLetter(id)
	case strings.HasPrefix(path, "author/"):
		return renderAuthor(strings.TrimPrefix(path, "author/"))
	default:
		return "# WaxSeal\n\nUnknown page. [Back to the board](.)\n"
	}
}

func letterRow(l *Letter) string {
	status := "🔒 sealed"
	if l.Revealed {
		status = "✉️ open"
	}
	cat := l.Category
	if cat == "" {
		cat = "—"
	}
	return "| " + strconv.Itoa(l.ID) + " | " + status + " | " + escapeInline(l.Title) +
		" | " + escapeInline(cat) + " | `" + shortAddr(l.Author) + "` | " +
		strconv.FormatInt(l.SealHeight, 10) + " | " +
		strconv.FormatInt(l.UnlockHeight, 10) + " |\n"
}

func letterTable(list []*Letter) string {
	if len(list) == 0 {
		return "_Nothing here yet._\n"
	}
	out := "| # | Status | Title | Category | Author | Sealed at | Unlocks at |\n" +
		"|---|---|---|---|---|---|---|\n"
	for _, l := range list {
		out += letterRow(l)
	}
	return out
}

// recent returns up to pageSize letters, newest first, optionally
// filtered. IDs are sequential, so this is a bounded walk backwards.
func recent(onlyOpen bool, author string) []*Letter {
	var out []*Letter
	for id := nextID; id >= 1 && len(out) < pageSize; id-- {
		l := getLetter(id)
		if l == nil {
			continue
		}
		if onlyOpen && !l.Revealed {
			continue
		}
		if author != "" && l.Author.String() != author {
			continue
		}
		out = append(out, l)
	}
	return out
}

func renderHome() string {
	sealed, opened, height := Stats()
	out := "# 🕯️ WaxSeal — sealed letters on Gno.land\n\n" +
		"**Prove you had a message by a certain block — without showing it yet.**\n\n" +
		"Seal a letter by publishing a SHA-256 commitment and an unlock height. " +
		"After that height, reveal the message: the realm verifies it against the " +
		"commitment, so a revealed letter cannot have been edited after sealing.\n\n" +
		"- Letters sealed: **" + strconv.Itoa(sealed) + "**\n" +
		"- Letters opened: **" + strconv.Itoa(opened) + "**\n" +
		"- Current block height: **" + strconv.FormatInt(height, 10) + "**\n\n" +
		"## Most recent letters\n\n" + letterTable(recent(false, "")) +
		"\nOpen one with the path `letter/<id>`, browse [opened letters](opened), " +
		"or read [how the scheme works](about).\n\n" +
		"## Seal your own\n\n" +
		"1. Pick a message and a long random salt (keep both secret).\n" +
		"2. Compute `sha256(\"waxseal/v1|\" + len(message) + \"|\" + message + \"|\" + salt)` " +
		"as lowercase hex — the repo ships a one-file browser helper for this.\n" +
		"3. Call `Seal(title, category, commitment, unlockHeight)` from the Actions tab.\n" +
		"4. At or after the unlock height, call `Reveal(id, message, salt)`.\n"
	return out
}

func renderOpened() string {
	return "# ✉️ Opened letters\n\n" +
		"Every letter below was verified on-chain against a commitment sealed " +
		"at the height shown. The message existed, in exactly this form, no " +
		"later than that height.\n\n" + letterTable(recent(true, "")) +
		"\n[Back to the board](.)\n"
}

func renderLetter(id int) string {
	l := getLetter(id)
	if l == nil {
		return "# WaxSeal\n\nNo letter with id " + strconv.Itoa(id) +
			". [Back to the board](.)\n"
	}
	_, _, height := Stats()
	out := "# Letter #" + strconv.Itoa(l.ID) + ": " + escapeInline(l.Title) + "\n\n" +
		"- Author: `" + l.Author.String() + "`\n"
	if l.Category != "" {
		out += "- Category: " + escapeInline(l.Category) + "\n"
	}
	out += "- Commitment (sha256): `" + l.Commitment + "`\n" +
		"- Sealed at height: **" + strconv.FormatInt(l.SealHeight, 10) + "**\n" +
		"- Unlock height: **" + strconv.FormatInt(l.UnlockHeight, 10) + "**" +
		" (current height " + strconv.FormatInt(height, 10) + ")\n"
	if !l.Revealed {
		if height < l.UnlockHeight {
			out += "- Status: 🔒 **sealed** — reveal opens in " +
				strconv.FormatInt(l.UnlockHeight-height, 10) + " blocks.\n"
		} else {
			out += "- Status: 🔒 **sealed, unlock height reached** — " +
				"anyone holding the message and salt can call `Reveal` now.\n"
		}
		return out + "\n[Back to the board](.)\n"
	}
	out += "- Status: ✉️ **opened** at height " +
		strconv.FormatInt(l.RevealHeight, 10) + " by `" + l.Revealer.String() + "`\n\n" +
		"## The message\n\n> " + strings.ReplaceAll(escape(l.Message), "\n", "\n> ") + "\n\n" +
		"## Proof\n\n" +
		"`sha256(\"waxseal/v1|\" + " + strconv.Itoa(len(l.Message)) +
		" + \"|\" + message + \"|\" + \"" + escapeInline(l.Salt) + "\")` = `" +
		l.Commitment + "`\n\n" +
		"The realm recomputed this at reveal time and it matched the commitment " +
		"sealed at height " + strconv.FormatInt(l.SealHeight, 10) +
		". This message, word for word, existed no later than that height.\n\n" +
		"[Back to the board](.)\n"
	return out
}

func renderAuthor(addr string) string {
	if !address(addr).IsValid() {
		return "# WaxSeal\n\nThat is not a valid g1 address. [Back to the board](.)\n"
	}
	return "# Letters by `" + addr + "`\n\n" + letterTable(recent(false, addr)) +
		"\n[Back to the board](.)\n"
}

func renderAbout() string {
	return "# About WaxSeal\n\n" +
		"WaxSeal is a commit–reveal registry: a public bulletin board for " +
		"sealed letters.\n\n" +
		"## The scheme\n\n" +
		"- Commitment: `sha256(\"waxseal/v1|\" + len(message) + \"|\" + message + \"|\" + salt)`, " +
		"lowercase hex. The length prefix prevents boundary ambiguity between " +
		"message and salt.\n" +
		"- `Seal(title, category, commitment, unlockHeight)` records the author, " +
		"the current height and the unlock height. The message is not sent.\n" +
		"- `Reveal(id, message, salt)` succeeds only at or after the unlock " +
		"height and only if the recomputed commitment matches. Authorship " +
		"never changes; anyone may reveal.\n" +
		"- `CommitmentFor(message, salt)` is exported so the scheme can be " +
		"audited with a read-only query — but compute real commitments " +
		"off-chain, or your message is public before you seal it.\n\n" +
		"## Limits\n\n" +
		"Title ≤ " + strconv.Itoa(maxTitleLen) + " bytes, category ≤ " +
		strconv.Itoa(maxCategoryLen) + " bytes, message ≤ " +
		strconv.Itoa(maxMessageLen) + " bytes, salt " + strconv.Itoa(minSaltLen) +
		"–" + strconv.Itoa(maxSaltLen) + " bytes. Lists show the " +
		strconv.Itoa(pageSize) + " most recent letters.\n\n" +
		"## Honest caveats\n\n" +
		"- A seal proves a message was committed to by a height. It does not " +
		"prove the message is true, that a prediction was honest, or that a " +
		"will is legally valid.\n" +
		"- Title, category, author and commitment are public from the moment " +
		"of sealing. The revealed message and salt become permanently public.\n" +
		"- Use a long random salt. A predictable message with a weak salt can " +
		"be brute-forced from the public commitment.\n" +
		"- WaxSeal holds no coins and has no admin keys. There is nothing to " +
		"rug and nobody who can edit or delete a letter.\n\n" +
		"[Back to the board](.)\n"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

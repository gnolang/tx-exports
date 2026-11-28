// Package rustyflagon is "The Rusty Flagon": an on-chain tavern guestbook
// and tip jar for Gno.land.
//
// Anyone can sign the guestbook with a name and a short message, and anyone
// can tip the tavern keeper in ugnot. Tips are forwarded to the keeper in
// the same transaction (the realm never custodies them), and every
// signature and tip is recorded in a public, append-only ledger rendered
// by gnoweb.
//
// Payment safety: Tip requires a direct user call (IsUserCall) paired with
// the OriginSend amount check. OriginSend describes the coins attached to
// the original transaction; only with a pure EOA caller are those coins
// guaranteed to have landed at this realm. The forwarded amount is moved
// with a BankerTypeOriginSend banker, whose authority is exactly this
// message's envelope, so the realm cannot spend pre-existing balances
// through Tip.
package rustyflagon

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

const (
	// Denom is the only coin this realm accepts.
	Denom = "ugnot"

	// Keeper receives every tip. This is the public testnet address of the
	// realm deployer; change it before deploying your own copy.
	Keeper = address("g1h76jxcxezswu7ecfn09hudmgqzqe6qqrnarn2g")

	maxNameLen    = 40
	maxMessageLen = 140
	maxNoteLen    = 80
	renderLatest  = 10
	leaderboardN  = 5
)

type guestEntry struct {
	name    string
	message string
	signer  address
	height  int64
}

type tipEntry struct {
	from   address
	amount int64 // ugnot
	note   string
	height int64
}

var (
	guests     []guestEntry
	tips       []tipEntry
	totalTips  int64 // ugnot, all time
	tipTotals  = map[address]int64{}
	leaderAddr [leaderboardN]address
	leaderAmt  [leaderboardN]int64
)

// Sign adds the caller to the guestbook. Name and message are capped in
// length; they are stored raw and escaped at render time.
func Sign(cur realm, name string, message string) int {
	name, message = cleanSignInput(name, message)
	signer := cur.Previous().Address()
	guests = append(guests, guestEntry{
		name:    name,
		message: message,
		signer:  signer,
		height:  runtime.ChainHeight(),
	})
	chain.Emit("GuestSigned",
		"signer", signer.String(),
		"name", name,
	)
	return len(guests)
}

// Tip forwards the ugnot attached to this transaction (-send) to the
// keeper and records it in the public ledger. It returns the tipped
// amount in ugnot.
func Tip(cur realm, note string) int64 {
	// Keep these two checks together: the EOA guard proves the envelope
	// landed at this realm, the amount check proves it is non-empty.
	if !cur.Previous().IsUserCall() {
		panic("tips must be sent directly by a user (maketx call)")
	}
	sent := unsafe.OriginSend()
	amount := tipAmount(sent)
	note = cleanNote(note)

	from := cur.Previous().Address()

	// Forward first: if the send fails, the whole call rolls back and
	// nothing is recorded.
	b := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	b.SendCoins(cur.Address(), Keeper, chain.NewCoins(chain.NewCoin(Denom, amount)))

	tips = append(tips, tipEntry{
		from:   from,
		amount: amount,
		note:   note,
		height: runtime.ChainHeight(),
	})
	totalTips += amount
	tipTotals[from] += amount
	updateLeaderboard(from, tipTotals[from])

	chain.Emit("TipReceived",
		"from", from.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
	return amount
}

// Sweep sends ugnot that reached the realm outside of Tip (for example a
// plain bank send to the realm address) to the keeper. Keeper only.
func Sweep(cur realm) int64 {
	if cur.Previous().Address() != Keeper {
		panic("only the keeper can sweep")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	balance := b.GetCoin(cur.Address(), Denom)
	if balance <= 0 {
		panic("nothing to sweep")
	}
	b.SendCoins(cur.Address(), Keeper, chain.NewCoins(chain.NewCoin(Denom, balance)))
	return balance
}

// --- input validation (pure helpers; panics here are unit-testable) ---

// cleanSignInput trims and validates guestbook input.
func cleanSignInput(name string, message string) (string, string) {
	name = strings.TrimSpace(name)
	message = strings.TrimSpace(message)
	if name == "" {
		panic("name must not be empty")
	}
	if len(name) > maxNameLen {
		panic("name too long (max " + strconv.Itoa(maxNameLen) + " chars)")
	}
	if len(message) > maxMessageLen {
		panic("message too long (max " + strconv.Itoa(maxMessageLen) + " chars)")
	}
	return name, message
}

// cleanNote trims and validates a tip note.
func cleanNote(note string) string {
	note = strings.TrimSpace(note)
	if len(note) > maxNoteLen {
		panic("note too long (max " + strconv.Itoa(maxNoteLen) + " chars)")
	}
	return note
}

// tipAmount validates a transaction envelope and returns the ugnot amount.
func tipAmount(sent chain.Coins) int64 {
	amount := sent.AmountOf(Denom)
	if amount <= 0 {
		panic("attach ugnot to the transaction: -send <amount>ugnot")
	}
	if len(sent) != 1 {
		panic("only ugnot tips are accepted")
	}
	return amount
}

func updateLeaderboard(who address, total int64) {
	// Remove any existing slot for this address, then re-insert ranked.
	for i := 0; i < leaderboardN; i++ {
		if leaderAddr[i] == who {
			copy(leaderAddr[i:], leaderAddr[i+1:])
			copy(leaderAmt[i:], leaderAmt[i+1:])
			leaderAddr[leaderboardN-1] = address("")
			leaderAmt[leaderboardN-1] = 0
			break
		}
	}
	for i := 0; i < leaderboardN; i++ {
		if total > leaderAmt[i] {
			copy(leaderAddr[i+1:], leaderAddr[i:])
			copy(leaderAmt[i+1:], leaderAmt[i:])
			leaderAddr[i] = who
			leaderAmt[i] = total
			return
		}
	}
}

// --- read API (queryable via vm/qeval and used by Render) ---

// GuestCount returns how many guestbook signatures exist.
func GuestCount() int { return len(guests) }

// TipCount returns how many tips have been recorded.
func TipCount() int { return len(tips) }

// TotalTips returns the all-time tipped amount in ugnot.
func TotalTips() int64 { return totalTips }

// TippedBy returns the all-time total tipped by one address, in ugnot.
func TippedBy(who address) int64 { return tipTotals[who] }

// RealmBalance returns ugnot currently held by the realm itself (tips are
// forwarded immediately, so this is normally zero).
func RealmBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(RealmAddress(), Denom)
}

// PkgPath is this realm's on-chain package path. It must match the module
// path in gnomod.toml and the -pkgpath used at deploy time.
const PkgPath = "gno.land/r/g1h76jxcxezswu7ecfn09hudmgqzqe6qqrnarn2g/rustyflagon"

// RealmAddress returns this realm's own address, derived from PkgPath.
func RealmAddress() address {
	return chain.PackageAddress(PkgPath)
}

// --- rendering ---

// Render draws the tavern board: guestbook, tip ledger and leaderboard.
// User-supplied strings are escaped so they cannot inject markdown.
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# The Rusty Flagon\n\n")
	sb.WriteString("An on-chain tavern guestbook and tip jar on Gno.land. ")
	sb.WriteString("Sign the book, tip the keeper, and it all stays on the ledger.\n\n")
	sb.WriteString("- Keeper: `" + Keeper.String() + "`\n")
	sb.WriteString("- Guests signed: " + strconv.Itoa(len(guests)) + "\n")
	sb.WriteString("- Tips received: " + strconv.Itoa(len(tips)) +
		" (" + formatGNOT(totalTips) + " GNOT all time)\n\n")

	sb.WriteString("## Guestbook\n\n")
	if len(guests) == 0 {
		sb.WriteString("_No guests yet. Be the first to sign._\n\n")
	} else {
		start := len(guests) - renderLatest
		if start < 0 {
			start = 0
		}
		for i := len(guests) - 1; i >= start; i-- {
			g := guests[i]
			sb.WriteString("- **" + escapeInline(g.name) + "**")
			if g.message != "" {
				sb.WriteString(" — " + escapeInline(g.message))
			}
			sb.WriteString(" (`" + shortAddr(g.signer) + "`, block " +
				strconv.FormatInt(g.height, 10) + ")\n")
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Top tippers\n\n")
	anyLeader := false
	for i := 0; i < leaderboardN; i++ {
		if leaderAmt[i] > 0 {
			anyLeader = true
			sb.WriteString(strconv.Itoa(i+1) + ". `" + shortAddr(leaderAddr[i]) +
				"` — " + formatGNOT(leaderAmt[i]) + " GNOT\n")
		}
	}
	if !anyLeader {
		sb.WriteString("_No tips yet. The keeper is thirsty._\n")
	}
	sb.WriteString("\n")

	sb.WriteString("## Recent tips\n\n")
	if len(tips) == 0 {
		sb.WriteString("_No tips recorded._\n")
	} else {
		start := len(tips) - renderLatest
		if start < 0 {
			start = 0
		}
		for i := len(tips) - 1; i >= start; i-- {
			t := tips[i]
			sb.WriteString("- `" + shortAddr(t.from) + "` tipped " +
				formatGNOT(t.amount) + " GNOT")
			if t.note != "" {
				sb.WriteString(" — " + escapeInline(t.note))
			}
			sb.WriteString(" (block " + strconv.FormatInt(t.height, 10) + ")\n")
		}
	}
	return sb.String()
}

// formatGNOT renders ugnot as a GNOT amount with up to 6 decimals.
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fracStr := strconv.FormatInt(frac+1_000_000, 10)[1:]
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// escapeInline neutralizes markdown-significant characters in user input.
func escapeInline(s string) string {
	replacer := strings.NewReplacer(
		`\`, `\\`,
		"`", "\\`",
		"*", `\*`,
		"_", `\_`,
		"[", `\[`,
		"]", `\]`,
		"<", `\<`,
		">", `\>`,
		"#", `\#`,
		"|", `\|`,
		"\n", " ",
		"\r", " ",
	)
	return replacer.Replace(s)
}

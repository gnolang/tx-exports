package driptavern

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"sort"
	"strconv"
	"strings"
	"time"
)

// Drip Tavern — faucet gamified + streak leaderboard (testnet only).
//
// Pool test GNOT didanai deployer dari faucet Onyx resmi; alamat mana pun bisa
// Claim 0,1 GNOT sekali per hari UTC. Klaim hari berurutan membangun streak;
// bolong sehari → streak reset ke 1 pada klaim berikutnya.

const (
	claimAmount int64 = 100000 // 0.1 GNOT (1 GNOT = 1_000_000 ugnot)
	daySeconds  int64 = 86400  // satu hari UTC
	maxTop      int   = 10     // entri leaderboard di Render / TopStreaks
)

type user struct {
	lastClaimDay int64
	streak       int64
	total        int64
}

var (
	realmAddr   address
	poolFunded  int64
	totalClaims int64
	users       map[address]*user
)

func init(cur realm) {
	realmAddr = cur.Address()
	users = make(map[address]*user)
}

// Today returns the current UTC day number (unix / 86400), the unit Claim
// uses for its once-per-day cooldown.
func Today() int64 {
	return time.Now().Unix() / daySeconds
}

// Claim pays 0.1 GNOT from the pool to the caller, once per UTC day.
// Returns the caller's new streak. No payment is accepted, so no
// IsUserCall guard is needed: the per-address cooldown is the protection,
// and a code-realm caller can only drip to its own address.
func Claim(cur realm) int64 {
	caller := cur.Previous().Address()
	u := users[caller]
	if u == nil {
		u = &user{}
		users[caller] = u
	}
	today := Today()
	if u.lastClaimDay == today {
		panic("already claimed today — come back tomorrow")
	}
	// Banker dibuat segar tiap panggilan dan TIDAK PERNAH disimpan:
	// banker RealmSend = capability belanja yang tidak bisa dicabut.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(realmAddr, "ugnot") < claimAmount {
		panic("pool is empty — ask the deployer to fund it")
	}
	if u.lastClaimDay == today-1 {
		u.streak++
	} else {
		u.streak = 1
	}
	u.lastClaimDay = today
	u.total++
	totalClaims++
	b.SendCoins(realmAddr, caller, chain.Coins{chain.NewCoin("ugnot", claimAmount)})
	return u.streak
}

// Fund accepts ugnot sent with the call and adds it to the pool.
// Payment check pair (docs/resources/effective-gno.md § Verifying inbound
// Coin payments): IsUserCall() guarantees the -send coins landed at this
// realm, so unsafe.OriginSend() agrees with actual receipt. Keep the two
// checks together — either one alone reopens the bypass.
func Fund(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("Fund must be called directly by an EOA (maketx call)")
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("Fund requires ugnot sent with the call")
	}
	poolFunded += sent
	return PoolBalance()
}

// PoolBalance returns the realm's actual ugnot balance from bank state
// (the source of truth; poolFunded is only an informational counter).
func PoolBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(realmAddr, "ugnot")
}

// PoolFunded returns the total ugnot ever funded (informational).
func PoolFunded() int64 {
	return poolFunded
}

// TotalClaims returns the total number of successful claims.
func TotalClaims() int64 {
	return totalClaims
}

// StreakOf returns the current streak of an address (0 if never claimed).
func StreakOf(addr address) int64 {
	if u := users[addr]; u != nil {
		return u.streak
	}
	return 0
}

// TotalOf returns the total claims of an address (0 if never claimed).
func TotalOf(addr address) int64 {
	if u := users[addr]; u != nil {
		return u.total
	}
	return 0
}

// CanClaim reports whether an address can claim right now (not yet
// claimed today and pool non-empty).
func CanClaim(addr address) bool {
	if u := users[addr]; u != nil && u.lastClaimDay == Today() {
		return false
	}
	return PoolBalance() >= claimAmount
}

// LeaderEntry is one row of the streak leaderboard.
type LeaderEntry struct {
	Addr   address
	Streak int64
	Total  int64
}

type leaderboard []LeaderEntry

func (l leaderboard) Len() int { return len(l) }
func (l leaderboard) Less(i, j int) bool {
	if l[i].Streak != l[j].Streak {
		return l[i].Streak > l[j].Streak
	}
	if l[i].Total != l[j].Total {
		return l[i].Total > l[j].Total
	}
	return l[i].Addr.String() < l[j].Addr.String()
}
func (l leaderboard) Swap(i, j int) { l[i], l[j] = l[j], l[i] }

// TopStreaks returns the top streaks (max 10), sorted by streak desc,
// then total claims desc, then address asc (fully deterministic).
func TopStreaks() []LeaderEntry {
	entries := make(leaderboard, 0, len(users))
	for addr, u := range users {
		entries = append(entries, LeaderEntry{Addr: addr, Streak: u.streak, Total: u.total})
	}
	sort.Sort(entries)
	if len(entries) > maxTop {
		entries = entries[:maxTop]
	}
	return entries
}

// formatGNOT renders ugnot as GNOT with 6 decimals (100000 -> "0.100000").
func formatGNOT(v int64) string {
	whole := v / 1000000
	frac := v % 1000000
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr
}

// Render returns the realm home page as Markdown. The path is ignored on
// purpose: no user-supplied input is ever interpolated into the output.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# 🚰 Drip Tavern\n\n")
	b.WriteString("Claim **0.1 GNOT per day**. Come back tomorrow to grow your streak.\n\n")
	b.WriteString("- **Pool:** " + formatGNOT(PoolBalance()) + " GNOT\n")
	b.WriteString("- **Total funded:** " + formatGNOT(PoolFunded()) + " GNOT\n")
	b.WriteString("- **Total claims:** " + strconv.FormatInt(TotalClaims(), 10) + "\n\n")
	b.WriteString("## 🏆 Top streaks\n\n")
	top := TopStreaks()
	if len(top) == 0 {
		b.WriteString("_No claims yet — be the first!_\n")
		return b.String()
	}
	b.WriteString("| # | Address | Streak | Total |\n")
	b.WriteString("|---|---------|--------|-------|\n")
	for i, e := range top {
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + e.Addr.String() + " | " +
			strconv.FormatInt(e.Streak, 10) + " | " + strconv.FormatInt(e.Total, 10) + " |\n")
	}
	return b.String()
}

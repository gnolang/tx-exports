// Package dailyquest is the Daily Quest Streak realm: on-chain daily quests
// with streaks, GRC20 "Quest Ale" (QALE) rewards and a leaderboard.
// Entry for the Gnome Tavern Hackathon (DoraHacks), Gno.land testnet.
// Deployed at gno.land/r/g1wfzjrfyvysgj6y76lrh2c8zu6xj5df9s4gyuvr/dailyquest
package dailyquest

import (
	"strings"
	"time"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Rewards (QALE, 0 decimals: 1 QALE = 1 unit).
const (
	checkInReward   int64 = 10
	hodlerThreshold int64 = 100
	hodlerReward    int64 = 25
	streak7Bonus    int64 = 50
	streak30Bonus   int64 = 200
	secondsPerDay   int64 = 86400
)

// adminAddress is the deployer (questdev key). Only the admin can change
// quest texts via SetQuest.
const adminAddress = "g1wfzjrfyvysgj6y76lrh2c8zu6xj5df9s4gyuvr"

var (
	Token         *grc20.Token
	privateLedger *grc20.PrivateLedger

	admin address

	// defaultQuests is the original rotating quest list. quests is a
	// working copy so tests can reset it after SetQuest mutations.
	defaultQuests = []string{
		"Check in today and keep the flame alive.",
		"Hold at least 100 QALE and claim the Hodler bonus.",
		"Reach a 7-day streak to unlock the Week Warrior bonus.",
		"Check in before midnight UTC to keep your streak.",
		"Stack check-ins toward the 30-day Legend bonus.",
		"Hold 100 QALE: the Hodler quest pays 25 QALE once a day.",
		"Rest day? No — streaks never sleep. Check in!",
	}
	quests []string

	streaks       map[address]streak
	hodlerClaimed map[address]int64 // last day the Hodler quest was claimed

	totalCheckIns int
	totalMinted   int64
)

// streak tracks one address's daily check-in run.
type streak struct {
	lastDay   int64
	count     int
	claimed7  bool
	claimed30 bool
}

func init(cur realm) {
	Token, privateLedger = grc20.NewToken("Quest Ale", "QALE", 0, 0, cur)
	admin = address(adminAddress)
	quests = append([]string{}, defaultQuests...)
	streaks = make(map[address]streak)
	hodlerClaimed = make(map[address]int64)
}

// today returns the current UTC day index (unix days since epoch).
func today() int64 {
	return time.Now().Unix() / secondsPerDay
}

// Today returns the current UTC day index. Exposed for frontends/tests.
func Today() int64 {
	return today()
}

// QuestOfDay returns today's rotating quest text.
func QuestOfDay() string {
	return quests[today()%int64(len(quests))]
}

// CheckIn completes today's quest for the caller, extends (or starts) their
// streak and mints the daily reward. One check-in per address per day.
// Returns the caller's new streak length.
func CheckIn(cur realm) int {
	caller := cur.Previous().Address()
	day := today()
	s := streaks[caller]
	if s.lastDay == day {
		panic("already checked in today")
	}
	if s.lastDay == day-1 {
		s.count++
	} else {
		// Streak broken: restart at 1 and re-arm the milestone bonuses
		// so a fresh run can earn them again (once per streak).
		s.count = 1
		s.claimed7 = false
		s.claimed30 = false
	}
	s.lastDay = day
	streaks[caller] = s

	reward := checkInReward
	if s.count == 7 && !s.claimed7 {
		reward += streak7Bonus
		s.claimed7 = true
		streaks[caller] = s
	}
	if s.count == 30 && !s.claimed30 {
		reward += streak30Bonus
		s.claimed30 = true
		streaks[caller] = s
	}
	mustMint(caller, reward)
	totalCheckIns++
	return s.count
}

// HodlerQuest pays a daily bonus to callers holding at least 100 QALE.
// One claim per address per day. Returns the bonus paid.
func HodlerQuest(cur realm) int64 {
	caller := cur.Previous().Address()
	if Token.BalanceOf(caller) < hodlerThreshold {
		panic("need at least 100 QALE to claim the Hodler quest")
	}
	day := today()
	if hodlerClaimed[caller] == day {
		panic("Hodler quest already claimed today")
	}
	hodlerClaimed[caller] = day
	mustMint(caller, hodlerReward)
	return hodlerReward
}

// StreakOf returns the current streak length of an address.
func StreakOf(addr address) int {
	return streaks[addr].count
}

// LastCheckInDay returns the UTC day index of an address's last check-in
// (0 if never checked in).
func LastCheckInDay(addr address) int64 {
	return streaks[addr].lastDay
}

// TotalCheckIns returns the number of successful check-ins so far.
func TotalCheckIns() int {
	return totalCheckIns
}

// TotalMinted returns the total QALE minted as rewards so far.
func TotalMinted() int64 {
	return totalMinted
}

// TotalSupply returns the QALE total supply.
func TotalSupply() int64 {
	return Token.TotalSupply()
}

// BalanceOf returns the QALE balance of an address.
func BalanceOf(addr address) int64 {
	return Token.BalanceOf(addr)
}

// Admin returns the admin address.
func Admin() address {
	return admin
}

// SetQuest updates one rotating quest text. Admin only.
func SetQuest(cur realm, index int, text string) {
	if cur.Previous().Address() != admin {
		panic("only admin can set quests")
	}
	if index < 0 || index >= len(quests) {
		panic("quest index out of range")
	}
	if text == "" {
		panic("quest text must not be empty")
	}
	quests[index] = text
}

func mustMint(to address, amount int64) {
	if err := privateLedger.Mint(to, amount); err != nil {
		panic(err.Error())
	}
	// Single place where minted supply is accounted, so totalMinted
	// always equals the sum of all mints (rewards and test setup alike).
	totalMinted += amount
}

// streakEntry is one row of the leaderboard.
type streakEntry struct {
	addr  address
	count int
}

// topStreaks returns the n longest streaks, longest first.
func topStreaks(n int) []streakEntry {
	all := make([]streakEntry, 0, len(streaks))
	for addr, s := range streaks {
		if s.count > 0 {
			all = append(all, streakEntry{addr, s.count})
		}
	}
	// Selection sort, longest first. n is tiny, clarity beats speed here.
	for i := 0; i < len(all); i++ {
		for j := i + 1; j < len(all); j++ {
			if all[j].count > all[i].count {
				all[i], all[j] = all[j], all[i]
			}
		}
	}
	if len(all) > n {
		all = all[:n]
	}
	return all
}

// Render renders the realm as Markdown for gnoweb.
// Paths: "" (home), "/balance/<addr>", "/streak/<addr>".
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 2 && parts[0] == "balance":
		return ufmt.Sprintf("%d\n", Token.BalanceOf(address(parts[1])))
	case len(parts) == 2 && parts[0] == "streak":
		return ufmt.Sprintf("%d\n", streaks[address(parts[1])].count)
	default:
		return "404\n"
	}
}

func renderHome() string {
	out := "# Daily Quest Streak\n\n"
	out += "Today's quest: " + QuestOfDay() + "\n\n"
	out += ufmt.Sprintf("Total check-ins: %d\n", totalCheckIns)
	out += ufmt.Sprintf("Total QALE minted: %d\n", totalMinted)
	out += ufmt.Sprintf("QALE supply: %d\n\n", Token.TotalSupply())
	out += "## Top streaks\n\n"
	top := topStreaks(5)
	if len(top) == 0 {
		out += "No check-ins yet. Be the first!\n"
		return out
	}
	for i, e := range top {
		out += ufmt.Sprintf("%d. %s — %d day streak\n", i+1, string(e.addr), e.count)
	}
	return out
}

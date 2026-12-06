package tavern_inn

import (
	"chain/runtime/unsafe"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	secondsPerDay    = 86400
	feedLimit        = 50
	todayLimit       = 50
	leaderboardLimit = 20
)

// Regular is a value snapshot of one regular's profile.
type Regular struct {
	Addr           address
	Nickname       string
	LastCheckInDay int64
	CurrentStreak  int64
	BestStreak     int64
	TotalCheckIns  int64
	InnPoints      int64
	CheersReceived int64
	CheersGiven    int64
	LastCheerDay   int64
	FavoriteDrink  string
}

type feedEntry struct {
	ID     int64
	Kind   string
	Day    int64
	Actor  address
	Target address
	Drink  string
	Note   string
}

type ranking struct {
	addr           address
	score          int64
	lastCheckInDay int64
	currentStreak  int64
}

type leaderboard struct {
	entries [leaderboardLimit]ranking
	count   int
}

var (
	regulars = avl.NewTree()

	feed        [feedLimit]feedEntry
	feedHead    int
	feedCount   int
	nextEventID int64

	todayDay   int64
	todayCount int64
	todayAddrs [todayLimit]address

	topByPoints      leaderboard
	topByBestStreak  leaderboard
	topByHospitality leaderboard

	totalRegulars int64
	totalCheckIns int64
	totalCheers   int64
)

func requireUser(_ int, caller realm) address {
	if caller == nil || !caller.IsUserCall() {
		panic("direct user call required")
	}
	if !unsafe.OriginSend().IsZero() {
		panic("attached coins are not accepted")
	}
	return caller.Address()
}

func currentDay() int64 {
	return time.Now().Unix() / secondsPerDay
}

func writableDay() int64 {
	day := currentDay()
	if day <= 0 {
		panic("invalid block day")
	}
	return day
}

func findRegular(addr address) *Regular {
	profile, _ := regulars.Get(addr.String()).(*Regular)
	return profile
}

func requireRegular(addr address) *Regular {
	profile := findRegular(addr)
	if profile == nil {
		panic("check in first")
	}
	return profile
}

// CheckIn records one check-in per regular per UTC day.
func CheckIn(cur realm, drink string, note string) string {
	caller := requireUser(0, cur.Previous())
	if !validDrink(drink) {
		panic("choose ale, mead, cider, tea, or coffee")
	}
	validateNote(note)
	day := writableDay()

	profile := findRegular(caller)
	if profile == nil {
		profile = &Regular{Addr: caller}
		regulars.Set(caller.String(), profile)
		totalRegulars++
	} else if day <= profile.LastCheckInDay {
		panic("already checked in today")
	}

	if profile.TotalCheckIns > 0 && day == profile.LastCheckInDay+1 {
		profile.CurrentStreak++
	} else {
		profile.CurrentStreak = 1
	}
	if profile.CurrentStreak > profile.BestStreak {
		profile.BestStreak = profile.CurrentStreak
	}
	bonus := profile.CurrentStreak
	if bonus > 14 {
		bonus = 14
	}
	profile.LastCheckInDay = day
	profile.TotalCheckIns++
	profile.InnPoints += 10 + bonus
	profile.FavoriteDrink = drink

	totalCheckIns++
	recordToday(day, caller)
	appendFeed(feedEntry{Kind: "checkin", Day: day, Actor: caller, Drink: drink, Note: note})
	topByPoints.update(ranking{addr: caller, score: profile.InnPoints})
	topByBestStreak.update(ranking{
		addr: caller, score: profile.BestStreak,
		lastCheckInDay: day, currentStreak: profile.CurrentStreak,
	})
	topByHospitality.update(ranking{addr: caller, score: profile.CheersReceived})
	return "Checked in. Welcome to the Hearth!"
}

// RaiseGlass records one non-monetary cheer per sender per UTC day.
func RaiseGlass(cur realm, target address, note string) string {
	caller := requireUser(0, cur.Previous())
	from := requireRegular(caller)
	if !validAddress(target) {
		panic("invalid target address")
	}
	if caller == target {
		panic("cannot raise a glass to yourself")
	}
	to := findRegular(target)
	if to == nil {
		panic("target is not a regular")
	}
	validateNote(note)
	day := writableDay()
	if day <= from.LastCheerDay {
		panic("already raised a glass today")
	}

	from.LastCheerDay = day
	from.CheersGiven++
	to.CheersReceived++
	to.InnPoints += 2
	totalCheers++
	appendFeed(feedEntry{Kind: "cheers", Day: day, Actor: caller, Target: target, Note: note})
	topByPoints.update(ranking{addr: target, score: to.InnPoints})
	topByHospitality.update(ranking{addr: target, score: to.CheersReceived})
	return "Glass raised!"
}

// SetNickname updates a registered regular's display name.
func SetNickname(cur realm, name string) {
	profile := requireRegular(requireUser(0, cur.Previous()))
	if !validText(name, 1, nicknameRunes, nicknameBytes) {
		panic("nickname must be 1 to 24 safe characters")
	}
	profile.Nickname = name
}

func recordToday(day int64, addr address) {
	if day != todayDay {
		todayDay = day
		todayCount = 0
		todayAddrs = [todayLimit]address{}
	}
	if todayCount < todayLimit {
		todayAddrs[todayCount] = addr
	}
	todayCount++
}

func appendFeed(entry feedEntry) {
	nextEventID++
	entry.ID = nextEventID
	feed[feedHead] = entry
	feedHead = (feedHead + 1) % feedLimit
	if feedCount < feedLimit {
		feedCount++
	}
}

func recentFeed(index int) feedEntry {
	return feed[(feedHead+feedLimit-1-index)%feedLimit]
}

// Each score is monotonic. Updating the changed regular is enough to maintain
// the full top 20 without revisiting the tree or any other regular.
func (board *leaderboard) update(candidate ranking) {
	for i := 0; i < board.count; i++ {
		if board.entries[i].addr == candidate.addr {
			copy(board.entries[i:board.count-1], board.entries[i+1:board.count])
			board.count--
			break
		}
	}

	index := 0
	for index < board.count {
		entry := board.entries[index]
		if candidate.score > entry.score || (candidate.score == entry.score && candidate.addr.String() < entry.addr.String()) {
			break
		}
		index++
	}
	if index == leaderboardLimit {
		return
	}
	if board.count < leaderboardLimit {
		board.count++
	}
	copy(board.entries[index+1:board.count], board.entries[index:board.count-1])
	board.entries[index] = candidate
}

// GetRegular returns a detached value and whether the address has checked in.
func GetRegular(addr address) (Regular, bool) {
	profile := findRegular(addr)
	if profile == nil {
		return Regular{}, false
	}
	return *profile, true
}

// EffectiveStreak is zero after a regular misses a full intervening UTC day.
func EffectiveStreak(addr address) int64 {
	profile := findRegular(addr)
	if profile == nil {
		return 0
	}
	return effectiveStreak(currentDay(), profile.LastCheckInDay, profile.CurrentStreak)
}

func effectiveStreak(day, lastCheckInDay, streak int64) int64 {
	if lastCheckInDay < day-1 {
		return 0
	}
	return streak
}

// TitleOf returns the title earned by the regular's best streak.
func TitleOf(addr address) string {
	profile := findRegular(addr)
	if profile == nil {
		return ""
	}
	return titleFor(profile.BestStreak)
}

func titleFor(best int64) string {
	switch {
	case best >= 30:
		return "Immortal Patron"
	case best >= 14:
		return "Tavern Legend"
	case best >= 7:
		return "Hearthkeeper"
	case best >= 3:
		return "Regular"
	case best >= 1:
		return "Wayfarer"
	default:
		return ""
	}
}

// IsRegular reports whether the address has ever checked in.
func IsRegular(addr address) bool {
	return findRegular(addr) != nil
}

// Stats returns global totals and the current UTC day's check-in count.
func Stats() (regulars, checkIns, cheers, checkedInToday int64) {
	if todayDay == currentDay() {
		checkedInToday = todayCount
	}
	return totalRegulars, totalCheckIns, totalCheers, checkedInToday
}

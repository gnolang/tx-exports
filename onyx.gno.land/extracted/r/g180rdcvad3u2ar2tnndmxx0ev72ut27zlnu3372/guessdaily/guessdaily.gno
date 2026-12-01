package guessdaily

import "strconv"

// GuessDaily is a daily number-guessing game realm.
//
// Every day has one secret number between 1 and 100, chosen by the
// owner (the deployer) when starting the day with SetDay. The secret
// is never derived from public data, so it cannot be computed from
// the code. Players call Guess(n); the realm replies "too low" /
// "too high" / "correct", counts attempts per player, and keeps a
// leaderboard of the day's winners (fewest guesses wins; first win
// wins ties).
//
// The owner (the deployer, captured in init) starts each new day
// with SetDay.
//
// Caller identity uses the threaded `cur realm` parameter
// (cur.Previous().Address()), the v1.8.0 idiom — never tx.origin.

var (
	owner    address
	day      int64
	secret   int
	attempts map[address]int
	winners  map[address]int
	total    int
)

func init(cur realm) {
	owner = cur.Previous().Address()
	day = 1
	secret = 42 // placeholder until the owner starts day 1 with SetDay
	attempts = make(map[address]int)
	winners = make(map[address]int)
}

// SetDay starts a new day (owner only) with a secret number the owner
// chooses (1..100). Resets the secret, attempts and winners.
func SetDay(cur realm, d int64, s int) string {
	if cur.Previous().Address() != owner {
		return "error: only the owner can start a new day"
	}
	if s < 1 || s > 100 {
		return "error: secret must be between 1 and 100"
	}
	day = d
	secret = s
	attempts = make(map[address]int)
	winners = make(map[address]int)
	return "day " + strconv.FormatInt(d, 10) + " started"
}

// Guess tries a number. Returns a hint, or the win message.
func Guess(cur realm, n int) string {
	if n < 1 || n > 100 {
		return "error: guess a number between 1 and 100"
	}
	caller := cur.Previous().Address()
	if _, won := winners[caller]; won {
		return "you already won today"
	}
	attempts[caller]++
	total++
	if n < secret {
		return "too low"
	}
	if n > secret {
		return "too high"
	}
	winners[caller] = attempts[caller]
	return "correct! you won in " + strconv.Itoa(attempts[caller]) + " guesses"
}

// Owner returns the address that deployed the realm.
func Owner() address {
	return owner
}

// WhoAmI reports the caller's address. Debug helper for tests.
func WhoAmI(cur realm) string {
	return cur.Previous().Address().String()
}

// Day returns the current day number.
func Day() int64 {
	return day
}

// Attempts returns how many guesses the caller made today.
func Attempts(cur realm) int {
	return attempts[cur.Previous().Address()]
}

// TotalGuesses returns the total guesses made today (all players).
func TotalGuesses() int {
	return total
}

// Leaderboard renders the day's winners, fewest guesses first.
func Leaderboard() string {
	if len(winners) == 0 {
		return "No winners yet today."
	}
	addrs := make([]address, 0, len(winners))
	for a := range winners {
		addrs = append(addrs, a)
	}
	// Sort by attempts, ascending (selection sort).
	for i := 0; i < len(addrs); i++ {
		for j := i + 1; j < len(addrs); j++ {
			if winners[addrs[j]] < winners[addrs[i]] {
				addrs[i], addrs[j] = addrs[j], addrs[i]
			}
		}
	}
	s := ""
	for i, a := range addrs {
		s += strconv.Itoa(i+1) + ". " + a.String() + " — " + strconv.Itoa(winners[a]) + " guesses\n"
	}
	return s
}

// Render is called by gnoweb to display the realm in the browser.
func Render(path string) string {
	s := "# GuessDaily\n\n"
	s += "Day " + strconv.FormatInt(day, 10) + " — guess the secret number (1-100).\n\n"
	s += "Call `Guess(n)` with n between 1 and 100.\n\n"
	s += "## Leaderboard\n\n" + Leaderboard() + "\n"
	s += "Total guesses today: " + strconv.Itoa(total) + "\n"
	return s
}

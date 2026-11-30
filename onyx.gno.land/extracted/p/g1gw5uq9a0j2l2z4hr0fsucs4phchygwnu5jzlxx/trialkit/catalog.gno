package trialkit

// Trial describes one challenge.
type Trial struct {
	ID        string
	Num       int
	Title     string
	Skill     string // what it teaches
	Brief     string
	Submit    string // the journeyman function to call
	Signature string // what your function must look like
	Starter   string // a body that compiles but is wrong on purpose
}

// Trials is the ordered catalog.
var Trials = []Trial{
	{
		ID: "greet", Num: 1, Title: "Greet the patron", Skill: "strings, your first realm",
		Brief:     "Return `Hello, <name>!` for any name, including names like `Zoë` and `Ñuño`.",
		Submit:    "SubmitGreet",
		Signature: "func Greet(name string) string",
		Starter:   "func Greet(name string) string {\n\treturn \"hello \" + name\n}",
	},
	{
		ID: "fizzbuzz", Num: 2, Title: "FizzBuzz at the bar", Skill: "control flow, strconv",
		Brief:     "Multiples of 3 give `Fizz`, of 5 give `Buzz`, of both give `FizzBuzz`; any other n gives the number as text. Inputs go up to 100 000.",
		Submit:    "SubmitFizzBuzz",
		Signature: "func FizzBuzz(n int) string",
		Starter:   "func FizzBuzz(n int) string {\n\treturn strconv.Itoa(n)\n}",
	},
	{
		ID: "reverse", Num: 3, Title: "Read the rune backwards", Skill: "runes vs bytes",
		Brief:     "Reverse a string by characters, not bytes: `¡Hola, 世界!` becomes `!界世 ,aloH¡`.",
		Submit:    "SubmitReverse",
		Signature: "func Reverse(s string) string",
		Starter:   "func Reverse(s string) string {\n\tb := []byte(s)\n\tfor i, j := 0, len(b)-1; i < j; i, j = i+1, j-1 {\n\t\tb[i], b[j] = b[j], b[i]\n\t}\n\treturn string(b)\n}",
	},
	{
		ID: "primes", Num: 4, Title: "Count the prime kegs", Skill: "slices, loops, gas",
		Brief:     "Return every prime p with 2 ≤ p < n in ascending order (n up to 1 000). Every step costs gas, so a sieve beats trial division.",
		Submit:    "SubmitPrimes",
		Signature: "func Primes(n int) []int",
		Starter:   "func Primes(n int) []int {\n\treturn []int{2, 3, 5, 7}\n}",
	},
	{
		ID: "tally", Num: 5, Title: "Tally the tavern talk", Skill: "maps, sort",
		Brief:     "Split on whitespace, count words, return `word:count` pairs joined by commas: most frequent first, ties in alphabetical order. Empty text gives an empty string. Tip: Gno has no `sort.Slice`; use `sort.Sort` or a small insertion sort.",
		Submit:    "SubmitTally",
		Signature: "func Tally(text string) string",
		Starter:   "func Tally(text string) string {\n\treturn text\n}",
	},
	{
		ID: "counter", Num: 6, Title: "Keep the tab", Skill: "realm state that persists",
		Brief:     "Keep a counter in your realm. `Inc()` adds one and returns the new value; `Get()` returns it. The value must survive between transactions: the grader reads it, increments it a few times and checks it.",
		Submit:    "SubmitCounter",
		Signature: "func Inc() int\nfunc Get() int",
		Starter:   "var tab int\n\nfunc Inc() int { return tab + 1 }\nfunc Get() int { return tab }",
	},
	{
		ID: "ledger", Num: 7, Title: "Run the house ledger", Skill: "state machines, invariants",
		Brief:     "Every account the realm has never seen starts with 100 coins. `Transfer(from, to, amount)` moves coins and returns true only when amount > 0, from ≠ to and from can afford it; otherwise nothing changes and it returns false. `Balance(who)` returns the balance.",
		Submit:    "SubmitLedger",
		Signature: "func Transfer(from, to string, amount int) bool\nfunc Balance(who string) int",
		Starter:   "var balances = map[string]int{}\n\nfunc Transfer(from, to string, amount int) bool {\n\tbalances[from] -= amount\n\tbalances[to] += amount\n\treturn true\n}\n\nfunc Balance(who string) int { return balances[who] }",
	},
}

// Find returns the trial with id.
func Find(id string) (Trial, bool) {
	for _, t := range Trials {
		if t.ID == id {
			return t, true
		}
	}
	return Trial{}, false
}

// Rank names the guild rank for a number of solved trials.
func Rank(solved int) string {
	switch {
	case solved >= len(Trials):
		return "Master"
	case solved >= 5:
		return "Artisan"
	case solved >= 3:
		return "Journeyman"
	case solved >= 1:
		return "Apprentice"
	}
	return "Visitor"
}

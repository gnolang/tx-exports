// Package emberdeck is shared spaced repetition on Gno.land.
//
// A deck is written once and studied by many people: cards belong to
// the deck, while every learner keeps a private-to-them schedule over
// those same cards (no copies). Scheduling is the public SM-2 method
// (Wozniak, 1987), implemented here from scratch in fixed-point
// integer arithmetic, so a review costs the same and lands on the
// same day on every validator. Decks are public by design: anything
// written on a card is visible to everyone, forever, until deleted.
package emberdeck

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// Limits keep one spammer from making the realm expensive for all.
const (
	MaxDecksPerOwner = 20
	MaxCardsPerDeck  = 200
	MaxPendingTips   = 50 // unreviewed card suggestions per deck
	MaxTitle         = 80
	MaxDesc          = 280
	MaxFront         = 240
	MaxBack          = 480

	easeStart = 250 // ease factor x100: 2.50
	easeMin   = 130 // 1.30, the SM-2 floor
	easeMax   = 280 // 2.80, stops runaway intervals
	leechAt   = 4   // lapses before a card is flagged a leech
	matureAt  = 21  // interval days that count as mastered
	maxGap    = 730 // longest interval, days
)

type card struct {
	id          int
	front, back string
	gone        bool
}

type tip struct { // a suggested card awaiting the owner
	id          int
	by          address
	front, back string
}

type deck struct {
	id          int
	owner       address
	title, desc string
	cards       []card
	tips        []tip
	followers   map[address]bool
	nextCard    int
	nextTip     int
	gone        bool
}

// prog is one learner's schedule for one card. A missing prog means
// the card is new to that learner and due today.
type prog struct {
	ease     int   // x100
	interval int   // days
	reps     int   // consecutive passes
	lapses   int   // failures after first sight
	due      int64 // day number, days since the Unix epoch (UTC)
	reviews  int
	passes   int
}

var (
	decks    []deck
	owned    = map[address]int{}
	progress = map[string]prog{}
)

// today is the UTC day number of the current block. In Gno, time.Now
// is the block timestamp from the execution context, not a node's
// wall clock, so every validator agrees on the day.
func today() int64 { return time.Now().Unix() / 86400 }

func key(who address, deckID, cardID int) string {
	return who.String() + "/" + strconv.Itoa(deckID) + "/" + strconv.Itoa(cardID)
}

func need(ok bool, msg string) {
	if !ok {
		panic(msg)
	}
}

func sized(s string, max int, what string) {
	need(strings.TrimSpace(s) != "" && len(s) <= max,
		what+" must be 1-"+strconv.Itoa(max)+" bytes")
}

func getDeck(id int) *deck {
	need(id >= 1 && id <= len(decks), "no such deck")
	d := &decks[id-1]
	need(!d.gone, "deck deleted")
	return d
}

func getCard(d *deck, id int) *card {
	for i := range d.cards {
		if d.cards[i].id == id && !d.cards[i].gone {
			return &d.cards[i]
		}
	}
	panic("no such card")
}

func liveCards(d *deck) int {
	n := 0
	for _, c := range d.cards {
		if !c.gone {
			n++
		}
	}
	return n
}

func onlyOwner(who address, d *deck) { need(who == d.owner, "deck owner only") }

// Crossing wrappers stay thin: logic takes the caller address, which
// also makes every guard directly testable (a panic across a realm
// boundary cannot be recovered in a test).

// --- decks and cards -------------------------------------------------

// CreateDeck opens a public deck and returns its id.
func CreateDeck(cur realm, title, desc string) int {
	return createDeck(cur.Previous().Address(), title, desc)
}

func createDeck(who address, title, desc string) int {
	sized(title, MaxTitle, "title")
	need(len(desc) <= MaxDesc, "description too long")
	need(owned[who] < MaxDecksPerOwner, "deck limit reached")
	owned[who]++
	d := deck{id: len(decks) + 1, owner: who, title: title, desc: desc,
		followers: map[address]bool{who: true}, nextCard: 1, nextTip: 1}
	decks = append(decks, d)
	chain.Emit("DeckCreated", "deck", strconv.Itoa(d.id), "owner", who.String())
	return d.id
}

// AddCard appends a card to your deck and returns its id. Card ids
// are never reused, so learner schedules can never point at a
// different card after a deletion.
func AddCard(cur realm, deckID int, front, back string) int {
	return addCardAs(cur.Previous().Address(), deckID, front, back)
}

func addCardAs(who address, deckID int, front, back string) int {
	d := getDeck(deckID)
	onlyOwner(who, d)
	return addCard(d, front, back)
}

func addCard(d *deck, front, back string) int {
	sized(front, MaxFront, "front")
	sized(back, MaxBack, "back")
	need(liveCards(d) < MaxCardsPerDeck, "card limit reached")
	id := d.nextCard
	d.nextCard++
	d.cards = append(d.cards, card{id: id, front: front, back: back})
	return id
}

// EditCard rewrites a card in your deck. Schedules are kept: fixing a
// typo should not reset everyone who is learning the card.
func EditCard(cur realm, deckID, cardID int, front, back string) {
	editCard(cur.Previous().Address(), deckID, cardID, front, back)
}

func editCard(who address, deckID, cardID int, front, back string) {
	d := getDeck(deckID)
	onlyOwner(who, d)
	sized(front, MaxFront, "front")
	sized(back, MaxBack, "back")
	c := getCard(d, cardID)
	c.front, c.back = front, back
}

// DeleteCard removes a card and its text, returning its storage.
func DeleteCard(cur realm, deckID, cardID int) { deleteCard(cur.Previous().Address(), deckID, cardID) }

func deleteCard(who address, deckID, cardID int) {
	d := getDeck(deckID)
	onlyOwner(who, d)
	c := getCard(d, cardID)
	*c = card{id: c.id, gone: true}
}

// DeleteDeck removes your deck, its cards and its suggestions.
func DeleteDeck(cur realm, deckID int) { deleteDeck(cur.Previous().Address(), deckID) }

func deleteDeck(who address, deckID int) {
	d := getDeck(deckID)
	onlyOwner(who, d)
	owned[d.owner]--
	*d = deck{id: d.id, gone: true}
}

// FollowDeck joins a public deck. Following copies nothing; your
// schedule is created card by card as you review.
func FollowDeck(cur realm, deckID int) {
	d := getDeck(deckID)
	d.followers[cur.Previous().Address()] = true
}

// SuggestCard offers a card to a deck you follow. The owner decides.
func SuggestCard(cur realm, deckID int, front, back string) int {
	return suggest(cur.Previous().Address(), deckID, front, back)
}

func suggest(who address, deckID int, front, back string) int {
	d := getDeck(deckID)
	need(who != d.owner, "owners add cards directly")
	need(d.followers[who], "follow the deck first")
	sized(front, MaxFront, "front")
	sized(back, MaxBack, "back")
	need(len(d.tips) < MaxPendingTips, "suggestion queue full")
	id := d.nextTip
	d.nextTip++
	d.tips = append(d.tips, tip{id: id, by: who, front: front, back: back})
	chain.Emit("CardSuggested", "deck", strconv.Itoa(deckID), "by", who.String())
	return id
}

// ReviewSuggestion approves (the card joins the deck) or rejects a
// suggestion. Owner only; returns the new card id, or 0 if rejected.
func ReviewSuggestion(cur realm, deckID, tipID int, approve bool) int {
	return reviewTip(cur.Previous().Address(), deckID, tipID, approve)
}

func reviewTip(who address, deckID, tipID int, approve bool) int {
	d := getDeck(deckID)
	onlyOwner(who, d)
	for i, t := range d.tips {
		if t.id == tipID {
			d.tips = append(d.tips[:i], d.tips[i+1:]...)
			if approve {
				return addCard(d, t.front, t.back)
			}
			return 0
		}
	}
	panic("no such suggestion")
}

// --- the scheduler ---------------------------------------------------
//
// schedule is the whole SM-2 method as a pure function of the day:
// no chain, no clock, no floats, so tests can walk years of reviews
// in milliseconds and anyone can audit a due date by hand.
//
// Grade 0-5 (5 perfect recall, 3 barely passed, below 3 failed).
// Ease moves by the SM-2 correction, scaled x100:
//
//	delta = 10 - (5-g)*(8 + (5-g)*2)   g=5:+10 4:0 3:-14 2:-32 1:-54 0:-80
//
// Passes step 1 day, then 6, then interval*ease, always growing.
// A failure resets repetitions and brings the card back today,
// the way SM-2 repeats a missed item inside the same session.
func schedule(p prog, grade int, day int64) prog {
	if p.ease == 0 {
		p.ease = easeStart
	}
	d := 5 - grade
	p.ease += 10 - d*(8+d*2)
	if p.ease < easeMin {
		p.ease = easeMin
	}
	if p.ease > easeMax {
		p.ease = easeMax
	}
	p.reviews++
	if grade < 3 {
		if p.reps > 0 || p.reviews > 1 {
			p.lapses++
		}
		p.reps, p.interval, p.due = 0, 0, day
		return p
	}
	p.passes++
	switch p.reps {
	case 0:
		p.interval = 1
	case 1:
		p.interval = 6
	default:
		next := (p.interval*p.ease + 50) / 100 // rounded
		if next <= p.interval {
			next = p.interval + 1
		}
		p.interval = next
	}
	if p.interval > maxGap {
		p.interval = maxGap
	}
	p.reps++
	p.due = day + int64(p.interval)
	return p
}

func isDue(p prog, seen bool, day int64) bool { return !seen || p.due <= day }

// Review grades one due card (0-5) and reschedules it for you alone.
// Cards that are not due cannot be crammed early: spacing is the
// point. Returns a plain summary of your new schedule for the card.
func Review(cur realm, deckID, cardID, grade int) string {
	return review(cur.Previous().Address(), deckID, cardID, grade)
}

func review(who address, deckID, cardID, grade int) string {
	need(grade >= 0 && grade <= 5, "grade must be 0-5")
	d := getDeck(deckID)
	getCard(d, cardID)
	d.followers[who] = true
	day := today()
	k := key(who, deckID, cardID)
	p, seen := progress[k]
	need(isDue(p, seen, day), "card is not due yet")
	p = schedule(p, grade, day)
	progress[k] = p
	chain.Emit("Reviewed", "deck", strconv.Itoa(deckID),
		"card", strconv.Itoa(cardID), "learner", who.String(),
		"grade", strconv.Itoa(grade), "interval", strconv.Itoa(p.interval),
		"due", strconv.FormatInt(p.due, 10))
	return summary(p, day)
}

func summary(p prog, day int64) string {
	s := "ease " + strconv.Itoa(p.ease/100) + "." + two(p.ease%100) +
		", reps " + strconv.Itoa(p.reps) + ", lapses " + strconv.Itoa(p.lapses)
	if p.due <= day {
		s += ", due again today"
	} else {
		s += ", next in " + strconv.FormatInt(p.due-day, 10) + " day(s)"
	}
	if p.lapses >= leechAt {
		s += " [leech: rewrite this card]"
	}
	return s
}

func two(n int) string {
	if n < 10 {
		return "0" + strconv.Itoa(n)
	}
	return strconv.Itoa(n)
}

// DueCount is how many cards of a deck wait for a learner today.
func DueCount(deckID int, who address) int {
	return len(dueQueue(getDeck(deckID), who, today()))
}

// dueQueue is deterministic: overdue and failed cards first (oldest
// due day, then card id), then new cards in id order.
func dueQueue(d *deck, who address, day int64) []card {
	var old, fresh []card
	for _, c := range d.cards {
		if c.gone {
			continue
		}
		if p, seen := progress[key(who, d.id, c.id)]; !seen {
			fresh = append(fresh, c)
		} else if p.due <= day {
			old = append(old, c)
		}
	}
	for i := 1; i < len(old); i++ { // insertion sort, queues are small
		for j := i; j > 0 && before(d, who, old[j], old[j-1]); j-- {
			old[j], old[j-1] = old[j-1], old[j]
		}
	}
	return append(old, fresh...)
}

func before(d *deck, who address, a, b card) bool {
	da, db := progress[key(who, d.id, a.id)].due, progress[key(who, d.id, b.id)].due
	return da < db || (da == db && a.id < b.id)
}

// forecast counts cards landing on each of the next 7 days; new and
// overdue cards count as today, because that is when they wait.
func forecast(d *deck, who address, day int64) [7]int {
	var f [7]int
	for _, c := range d.cards {
		if c.gone {
			continue
		}
		p, seen := progress[key(who, d.id, c.id)]
		switch {
		case !seen || p.due <= day:
			f[0]++
		case p.due < day+7:
			f[p.due-day]++
		}
	}
	return f
}

// --- rendering -------------------------------------------------------

func esc(s string) string { // user text must not break tables/pages
	r := strings.NewReplacer("|", "\\|", "\n", " ", "\r", " ", "<", "&lt;")
	return r.Replace(s)
}

func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "" || path == "/":
		return home()
	case parts[0] == "help":
		return help
	case parts[0] == "deck" && len(parts) == 2:
		return deckPage(atoi(parts[1]))
	case parts[0] == "study" && len(parts) == 3:
		return studyPage(atoi(parts[1]), address(parts[2]))
	case parts[0] == "stats" && len(parts) == 3:
		return statsPage(atoi(parts[1]), address(parts[2]))
	}
	return "# Emberdeck\n\nUnknown page. Try the home page or `:help`.\n"
}

func atoi(s string) int {
	n, err := strconv.Atoi(s)
	if err != nil {
		return 0
	}
	return n
}

func home() string {
	out := "# Emberdeck\n\n" +
		"**Shared decks, personal memory.** Anyone can publish a deck;\n" +
		"every learner gets their own SM-2 spaced-repetition schedule\n" +
		"over the same cards — no copies, no account, no coins.\n\n"
	live := 0
	for _, d := range decks {
		if !d.gone {
			live++
		}
	}
	if live == 0 {
		return out + "No decks yet. Open **Actions** and call `CreateDeck`.\n"
	}
	out += "| Deck | Cards | Learners | Owner |\n|---|---:|---:|---|\n"
	for i := range decks {
		d := &decks[i]
		if d.gone {
			continue
		}
		out += "| " + strconv.Itoa(d.id) + ". " + esc(d.title) + " | " +
			strconv.Itoa(liveCards(d)) + " | " + strconv.Itoa(len(d.followers)) +
			" | `" + d.owner.String() + "` |\n"
	}
	return out + "\nOpen `:deck/<id>`, study at `:study/<id>/<your-address>`,\n" +
		"see your forecast at `:stats/<id>/<your-address>`. `:help` explains grades.\n"
}

func deckPage(id int) string {
	if id < 1 || id > len(decks) || decks[id-1].gone {
		return "# Emberdeck\n\nNo such deck.\n"
	}
	d := &decks[id-1]
	out := "# " + esc(d.title) + "\n\n" + esc(d.desc) + "\n\nDeck " +
		strconv.Itoa(d.id) + " · " + strconv.Itoa(liveCards(d)) + " cards · " +
		strconv.Itoa(len(d.followers)) + " learners · owner `" + d.owner.String() + "`\n\n" +
		"| # | Front | Back |\n|---:|---|---|\n"
	for _, c := range d.cards {
		if !c.gone {
			out += "| " + strconv.Itoa(c.id) + " | " + esc(c.front) + " | " + esc(c.back) + " |\n"
		}
	}
	if len(d.tips) > 0 {
		out += "\n## Suggested cards (owner: `ReviewSuggestion`)\n\n| # | Front | Back | By |\n|---:|---|---|---|\n"
		for _, t := range d.tips {
			out += "| " + strconv.Itoa(t.id) + " | " + esc(t.front) + " | " +
				esc(t.back) + " | `" + t.by.String() + "` |\n"
		}
	}
	return out + "\nStudy: `:study/" + strconv.Itoa(d.id) + "/<your-address>`\n"
}

func studyPage(id int, who address) string {
	if id < 1 || id > len(decks) || decks[id-1].gone {
		return "# Emberdeck\n\nNo such deck.\n"
	}
	d := &decks[id-1]
	q := dueQueue(d, who, today())
	out := "# Study: " + esc(d.title) + "\n\n"
	if len(q) == 0 {
		return out + "Nothing due today. The ember holds — come back tomorrow.\n"
	}
	out += strconv.Itoa(len(q)) + " card(s) due. Recall each answer before " +
		"checking the deck page, then call `Review` in **Actions** with a grade 0-5.\n\n" +
		"| Order | Card | Front | State |\n|---:|---:|---|---|\n"
	for i, c := range q {
		state := "new"
		if p, seen := progress[key(who, d.id, c.id)]; seen {
			state = "reps " + strconv.Itoa(p.reps) + ", lapses " + strconv.Itoa(p.lapses)
			if p.lapses >= leechAt {
				state += ", leech"
			}
		}
		out += "| " + strconv.Itoa(i+1) + " | " + strconv.Itoa(c.id) + " | " +
			esc(c.front) + " | " + state + " |\n"
	}
	return out
}

func statsPage(id int, who address) string {
	if id < 1 || id > len(decks) || decks[id-1].gone {
		return "# Emberdeck\n\nNo such deck.\n"
	}
	d := &decks[id-1]
	day := today()
	f := forecast(d, who, day)
	out := "# Your ember: " + esc(d.title) + "\n\n## Next 7 days\n\n" +
		"| Today | +1 | +2 | +3 | +4 | +5 | +6 |\n|---:|---:|---:|---:|---:|---:|---:|\n|"
	for _, n := range f {
		out += " " + strconv.Itoa(n) + " |"
	}
	seen, mastered, leeches, reviews, passes := 0, 0, 0, 0, 0
	rows := ""
	for _, c := range d.cards {
		if c.gone {
			continue
		}
		p, ok := progress[key(who, d.id, c.id)]
		if !ok {
			continue
		}
		seen++
		reviews += p.reviews
		passes += p.passes
		if p.interval >= matureAt {
			mastered++
		}
		if p.lapses >= leechAt {
			leeches++
		}
		rows += "| " + strconv.Itoa(c.id) + " | " + esc(c.front) + " | " +
			strconv.Itoa(p.interval) + "d | " + summary(p, day) + " |\n"
	}
	ret := "—"
	if reviews > 0 {
		ret = strconv.Itoa(passes*100/reviews) + "%"
	}
	out += "\n\nSeen " + strconv.Itoa(seen) + "/" + strconv.Itoa(liveCards(d)) +
		" · mastered (21d+) " + strconv.Itoa(mastered) + " · leeches " +
		strconv.Itoa(leeches) + " · reviews " + strconv.Itoa(reviews) +
		" · retention " + ret + "\n"
	if rows != "" {
		out += "\n| Card | Front | Interval | Schedule |\n|---:|---|---:|---|\n" + rows
	}
	return out
}

const help = "# How Emberdeck grades\n\n" +
	"| Grade | Meaning |\n|---:|---|\n" +
	"| 5 | Perfect, instant recall |\n| 4 | Correct, slight hesitation |\n" +
	"| 3 | Correct with real effort |\n| 2 | Wrong, but the answer felt close |\n" +
	"| 1 | Wrong, answer remembered on sight |\n| 0 | Blank |\n\n" +
	"Passes (3-5) stretch the interval: 1 day, 6 days, then your own\n" +
	"ease factor decides. Failures bring the card back today. Four\n" +
	"lapses flag a leech — a card worth rewriting, not re-grinding.\n\n" +
	"Everything on a card is public onchain. Write decks you would\n" +
	"pin to a tavern wall.\n"

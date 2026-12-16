package mhalf4



// The calendar. Three hackathons repeat forever, at hours nobody can move:
//
//	daily    from 00:00 UTC, judged from noon on, slots of 4 hours
//	weekly   from Monday 00:00 UTC, judged Friday to Sunday, slots of 24 hours
//	monthly  from day 1 at 00:00 UTC, judged the last 6 days, slots of 48 hours
//
// Every format reserves three slots, enough for the two group rounds and the
// final of a full hackathon. The first half of a slot is the vote: 2, 12 and 24
// hours. A vote of 12 hours or more reaches everybody awake, wherever they
// live. The other half is for runoffs: a quarter, an eighth and an eighth.
const (
	daily = iota
	weekly
	monthly

	special = -1 // opened by the house with its own dates

	hour       = int64(3600)
	day        = 24 * hour
	mainRounds = 3
	lastCall   = hour // nobody opens an edition with less time than this to enter
)

// format holds what the house may change, always for editions not opened yet.
type format struct {
	name     string
	about    string
	slot     int64
	price    int64
	step     int64
	deposit  int64
	editions int
	last     int   // id of the newest edition, -1 before the first
	starts   int64 // when the newest edition starts
	level    int64 // percent of the price, moved by how many people come
	exact    bool  // the house just set the price, so the next edition uses it as is
}

// The price follows the demand. A crowded edition makes the next one 10%
// dearer and an empty one 10% cheaper, between half and double the price the
// house set. Inside an edition it only goes up, cat by cat.
const (
	crowded  = 20 // cats
	empty    = 6
	minLevel = 50 // percent
	maxLevel = 200
)

// terms returns the price of the edition people can enter now and the level
// that led to it.
func (f *format) terms() (price, level int64) { panic("stub") }

var formats = []*format{
	{name: "Daily", about: "The ship crashed on the litter box planet and takes off tonight. Any project, with any technology.", slot: 4 * hour, price: 1_000_000, step: 100_000, deposit: 1_000_000, last: -1, level: 100},
	{name: "Weekly", about: "The yarn planet got tangled in our ship. A week to get out with a project that runs on Gno.land.", slot: day, price: 2_000_000, step: 100_000, deposit: 2_000_000, last: -1, level: 100},
	{name: "Monthly", about: "We landed on the kibble planet and nobody fits through the door anymore. A month for a big project, with any technology.", slot: 2 * day, price: 5_000_000, step: 200_000, deposit: 5_000_000, last: -1, level: 100},
}

func mustFormat(kind int) *format { panic("stub") }

// period returns when the edition running at a given time starts and ends.
func period(kind int, at int64) (int64, int64) { panic("stub") }

// upcoming is the edition people can enter now: the running one, or the next
// one once entries are about to close. So there is always one to join.
func upcoming(kind int, now int64) (starts, buildEnds, ends int64) { panic("stub") }

// Open creates the edition people can enter now and returns its id. Anyone can
// call it, because dates and prices are already decided.
func Open(cur realm, kind int) int { panic("stub") }

func openEdition(kind int, organizer address) int { panic("stub") }

// CreateHack lets the house run a special event, for example with a sponsor.
// Amounts are in ugnot, buildEnds is a unix time and slot a length in seconds.
func CreateHack(cur realm, title, about string, price, step, deposit, buildEnds, slot int64) int { panic("stub") }

// createHack is for the house only: its callers check that first.
func createHack(title, about string, price, step, deposit, buildEnds, slot int64) int { panic("stub") }

// CreateKingsHack opens a hackathon only for champions. The ticket is free, so
// sponsors put the prize, and the deposit comes back to whoever judges.
func CreateKingsHack(cur realm, title, about string, deposit, buildEnds, slot int64) int { panic("stub") }

// SetTerms changes the theme and prices of the editions still to be opened.
// Dates are not a setting.
func SetTerms(cur realm, kind int, about string, price, step, deposit int64) { panic("stub") }

func mustTerms(about string, price, step, deposit int64) { panic("stub") }

// GetCalendar returns, for each format, the edition people can enter now. Its
// hack is -1 until somebody opens it; Enter does that for the first buyer.
func GetCalendar() string { panic("stub") }

func newHack(h *hack) int { panic("stub") }

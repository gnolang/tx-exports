package headcount

import (
	"strconv"
	"strings"
	"time"
)

// How the state is laid out, and why.
//
// On gno.land a call pays for every stored object it loads and more for
// every object it saves. Measured on gno v1.8.0, one extra object on the
// path of a call costs 300,000 to 400,000 gas, and trees are made of
// many objects: a first version of this realm that kept users and days
// in avl and B+ trees spent about 10 million gas on one Hit.
//
// So the layout is built around one rule. A counted call loads three
// objects (a directory map, the realm's meter, one shard of user
// records) and saves two (the meter and the shard).
//
//	dir[64]           realm path -> meter, as 64 small maps
//	meter             totals, today's counters, labels
//	meter.shards[32]  -> shard.recs: users, as fixed-width sorted text
//	meter.past        the days before today, as fixed-width text
//
// A user's shard is picked by the first character of the address after
// "g1". That character is part of a hash, so users spread evenly. Inside
// a shard records are sorted and a lookup is a binary search in one
// string. A record is 56 bytes, so a new user adds about 0.006 GNOT to
// the caller's storage deposit.
//
// The cost of this simplicity is that a shard is loaded and saved whole.
// With 1,000 users a shard is under 2 kB and the cost is noise. With
// 100,000 users it is about 175 kB and a call would cost several million
// gas more; a realm that large should shard deeper, which this layout
// allows because a record's place depends only on its address.
//
// Days work the same way. Today's counters live in the meter itself.
// When the day changes they are appended to meter.past, where record i
// is day firstDay+i, so any past day is read by position.

const (
	secondsPerDay = 86400

	// maxHops bounds the walk from the reporting realm up to the user.
	// A call chain deeper than this is not counted rather than guessed.
	maxHops = 16

	// maxLabels bounds the labels one realm can create, so a realm
	// cannot grow its meter without limit through Tag.
	maxLabels   = 12
	maxLabelLen = 24

	dirShards  = 64
	userShards = 32 // one per bech32 character

	// A user record: the address without its "g1" prefix, then the first
	// day, the latest day, the number of different days and the number
	// of calls, each as fixed-width base-32 text.
	addrLen   = 38
	recLen    = addrLen + 4 + 4 + 3 + 7
	offFirst  = addrLen
	offLast   = addrLen + 4
	offDays   = addrLen + 8
	offCalls  = addrLen + 11
	maxDay    = 1<<20 - 1 // 4 base-32 digits; day 1,048,575 is in the year 4840
	maxDays   = 1<<15 - 1 // 3 digits
	maxCalls  = 1<<35 - 1 // 7 digits
	maxPeople = 1<<25 - 1 // 5 digits

	// A day record: calls, active, fresh, resting.
	dayLen     = 7 + 5 + 5 + 5
	offResting = 17
)

// meter is everything Headcount knows about one realm.
type meter struct {
	path      string
	firstDay  int64 // day of the first counted call
	calls     int64
	users     int64 // distinct users
	returning int64 // users seen on two or more different days

	curDay int64   // the day cur belongs to
	cur    dayStat // that day's counters
	past   *history

	labels string // "name=calls\n" for each label, in first-use order
	shards [userShards]*shard
}

// history holds one dayLen record for each day in [firstDay, curDay).
type history struct{ days string }

// shard holds recLen records sorted by address.
type shard struct{ recs string }

// visitor is one user of one realm.
type visitor struct {
	first int64 // day of first call
	last  int64 // day of latest call
	days  int64 // number of different days with a call
	calls int64
}

// dayStat is one UTC day of one realm.
type dayStat struct {
	calls  int64
	active int64 // users with a call on this day
	fresh  int64 // users whose first call was on this day
	// resting is the number of users whose latest call is on this day.
	// Each user is in exactly one day's resting count, so the users
	// active in any window of days is the sum of resting over that
	// window. This keeps rolling windows exact without per-day user
	// sets and without walking the user records.
	resting int64
}

var (
	dir    [dirShards]map[string]*meter
	realms int
)

// today returns the current UTC day as days since the Unix epoch.
// Block time is the only clock a realm has.
func today() int64 {
	return time.Now().Unix() / secondsPerDay
}

// ---- directory ----

// dirIndex spreads realm paths over the directory with FNV-1a.
func dirIndex(path string) int {
	h := uint32(2166136261)
	for i := 0; i < len(path); i++ {
		h ^= uint32(path[i])
		h *= 16777619
	}
	return int(h % dirShards)
}

func getMeter(path string) *meter {
	return dir[dirIndex(path)][path] // a nil map reads as empty
}

func openMeter(path string, day int64) *meter {
	i := dirIndex(path)
	if dir[i] == nil {
		dir[i] = map[string]*meter{}
	}
	m := &meter{path: path, firstDay: day, curDay: day, past: &history{}}
	dir[i][path] = m
	realms++
	return m
}

// eachMeter visits every meter in directory order.
func eachMeter(fn func(*meter)) {
	for _, shardMap := range dir {
		for _, m := range shardMap {
			fn(m)
		}
	}
}

// ---- fixed-width base 32 ----

// digits is in ASCII order, so encoded numbers of one width sort like
// the numbers themselves.
const digits = "0123456789abcdefghijklmnopqrstuv"

// enc writes n as exactly width base-32 digits. Callers check ranges;
// a value that does not fit is a bug and panics rather than wrap.
func enc(n int64, width int) string {
	if n < 0 {
		panic("headcount: negative counter")
	}
	var buf [7]byte
	for i := width - 1; i >= 0; i-- {
		buf[i] = digits[n&31]
		n >>= 5
	}
	if n != 0 {
		panic("headcount: counter too large to store")
	}
	return string(buf[:width])
}

// dec reads what enc wrote. The input is always our own output, so a
// foreign byte is a bug in this package and panics.
func dec(s string) int64 {
	var n int64
	for i := 0; i < len(s); i++ {
		c := s[i]
		var d byte
		switch {
		case c >= '0' && c <= '9':
			d = c - '0'
		case c >= 'a' && c <= 'v':
			d = c - 'a' + 10
		default:
			panic("headcount: corrupt record")
		}
		n = n<<5 | int64(d)
	}
	return n
}

// ---- users ----

// bech32 is the alphabet of the part of an address after "g1".
const bech32 = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"

// splitAddr returns the address without its "g1" prefix and the shard
// it belongs to, or false if the text is not a gno.land address.
func splitAddr(user address) (key string, shardAt int, ok bool) {
	a := user.String()
	if len(a) != addrLen+2 || a[0] != 'g' || a[1] != '1' {
		return "", 0, false
	}
	shardAt = strings.IndexByte(bech32, a[2])
	if shardAt < 0 {
		return "", 0, false
	}
	return a[2:], shardAt, true
}

// userKey is splitAddr for addresses that come from the VM, which are
// always well formed.
func userKey(user address) (key string, shardAt int) {
	key, shardAt, ok := splitAddr(user)
	if !ok {
		panic("headcount: unexpected address format")
	}
	return key, shardAt
}

// find returns the position of key in the shard, or the position where
// it belongs and false.
func (sh *shard) find(key string) (int, bool) {
	lo, hi := 0, len(sh.recs)/recLen
	for lo < hi {
		mid := (lo + hi) / 2
		at := mid * recLen
		switch got := sh.recs[at : at+addrLen]; {
		case got == key:
			return mid, true
		case got < key:
			lo = mid + 1
		default:
			hi = mid
		}
	}
	return lo, false
}

func (sh *shard) get(i int) visitor {
	r := sh.recs[i*recLen : (i+1)*recLen]
	return visitor{
		first: dec(r[offFirst:offLast]),
		last:  dec(r[offLast:offDays]),
		days:  dec(r[offDays:offCalls]),
		calls: dec(r[offCalls:]),
	}
}

func packVisitor(key string, v visitor) string {
	return key + enc(v.first, 4) + enc(v.last, 4) + enc(v.days, 3) + enc(v.calls, 7)
}

// put writes a record at position i, replacing the one there if replace
// is true and inserting before it otherwise.
func (sh *shard) put(i int, key string, v visitor, replace bool) {
	at := i * recLen
	rest := at
	if replace {
		rest += recLen
	}
	sh.recs = sh.recs[:at] + packVisitor(key, v) + sh.recs[rest:]
}

// visitor looks a user up. The address may come from anyone reading,
// so a malformed one is simply not found.
func (m *meter) visitor(user address) (visitor, bool) {
	key, at, ok := splitAddr(user)
	if !ok {
		return visitor{}, false
	}
	sh := m.shards[at]
	if sh == nil {
		return visitor{}, false
	}
	i, ok := sh.find(key)
	if !ok {
		return visitor{}, false
	}
	return sh.get(i), true
}

// eachVisitor visits the users in storage order: by shard, then by
// address. Returning true from fn stops the walk.
func (m *meter) eachVisitor(fn func(addr string, v visitor) bool) {
	for _, sh := range m.shards {
		if sh == nil {
			continue
		}
		for i := 0; i < len(sh.recs)/recLen; i++ {
			if fn("g1"+sh.recs[i*recLen:i*recLen+addrLen], sh.get(i)) {
				return
			}
		}
	}
}

// ---- days ----

func packDay(d dayStat) string {
	return enc(d.calls, 7) + enc(d.active, 5) + enc(d.fresh, 5) + enc(d.resting, 5)
}

func unpackDay(r string) dayStat {
	return dayStat{calls: dec(r[:7]), active: dec(r[7:12]), fresh: dec(r[12:17]), resting: dec(r[17:])}
}

// day returns the counters of any day. Days outside the realm's
// history are zero.
func (m *meter) day(day int64) dayStat {
	if day == m.curDay {
		return m.cur
	}
	if day < m.firstDay || day > m.curDay {
		return dayStat{}
	}
	at := int(day-m.firstDay) * dayLen
	return unpackDay(m.past.days[at : at+dayLen])
}

// leave takes one user out of the resting count of a past day.
func (m *meter) leave(day int64) {
	at := int(day-m.firstDay) * dayLen
	d := unpackDay(m.past.days[at : at+dayLen])
	d.resting--
	m.past.days = m.past.days[:at] + packDay(d) + m.past.days[at+dayLen:]
}

// roll closes the current day and opens day. Days with no calls in
// between get empty records, so that position always equals day.
func (m *meter) roll(day int64) {
	var b strings.Builder
	b.WriteString(m.past.days)
	b.WriteString(packDay(m.cur))
	empty := packDay(dayStat{})
	for d := m.curDay + 1; d < day; d++ {
		b.WriteString(empty)
	}
	m.past.days = b.String()
	m.curDay = day
	m.cur = dayStat{}
}

// ---- labels ----

// labelCalls returns the calls counted under label and where its line
// starts in m.labels, or -1.
func (m *meter) labelCalls(label string) (calls int64, at int) {
	rest, pos := m.labels, 0
	for rest != "" {
		end := strings.IndexByte(rest, '\n')
		line := rest[:end]
		eq := strings.IndexByte(line, '=')
		if line[:eq] == label {
			n, err := strconv.ParseInt(line[eq+1:], 10, 64)
			if err != nil {
				panic("headcount: corrupt record")
			}
			return n, pos
		}
		rest = rest[end+1:]
		pos += end + 1
	}
	return 0, -1
}

func (m *meter) labelCount() int {
	return strings.Count(m.labels, "\n")
}

func (m *meter) bumpLabel(label string) {
	n, at := m.labelCalls(label)
	line := label + "=" + strconv.FormatInt(n+1, 10) + "\n"
	if at < 0 {
		m.labels += line
		return
	}
	end := at + strings.IndexByte(m.labels[at:], '\n') + 1
	m.labels = m.labels[:at] + line + m.labels[end:]
}

// ---- the one place state changes ----

// record counts one call by user on day. It holds the invariants the
// read side relies on:
//
//	sum(day.fresh)   == users
//	sum(day.resting) == users
//	sum(day.calls)   == calls
//
// record never panics on something the calling realm cannot control,
// because a panic here would abort that realm's own transaction. A
// meter whose counters are full stops counting, and a label beyond the
// limit is dropped while the call itself is still counted. It reports
// whether the label was dropped.
func (m *meter) record(user address, day int64, label string) (labelDropped bool) {
	if day < m.curDay {
		day = m.curDay // block time does not go back; never rewrite the past
	}
	if day > maxDay || m.calls >= maxCalls || m.users >= maxPeople {
		return false // full: unreachable in practice, and harmless if reached
	}
	if label != "" {
		if _, at := m.labelCalls(label); at < 0 && m.labelCount() >= maxLabels {
			label, labelDropped = "", true
		}
	}
	key, at := userKey(user)

	if day > m.curDay {
		m.roll(day)
	}
	m.calls++
	m.cur.calls++

	sh := m.shards[at]
	if sh == nil {
		sh = &shard{}
		m.shards[at] = sh
	}
	i, known := sh.find(key)
	if !known {
		m.users++
		m.cur.active++
		m.cur.fresh++
		m.cur.resting++
		sh.put(i, key, visitor{first: day, last: day, days: 1, calls: 1}, false)
	} else {
		v := sh.get(i)
		v.calls++
		if v.last != day {
			// First call of the day by a known user: move the user's
			// resting place from the old day to this one.
			m.leave(v.last)
			m.cur.resting++
			m.cur.active++
			if v.days == 1 {
				m.returning++
			}
			if v.days < maxDays {
				v.days++
			}
			v.last = day
		}
		sh.put(i, key, v, true)
	}

	if label != "" {
		m.bumpLabel(label)
	}
	return labelDropped
}

// activeBetween returns the users with a call in [from, to], exactly.
func (m *meter) activeBetween(from, to int64) int64 {
	if from < m.firstDay {
		from = m.firstDay
	}
	if to > m.curDay {
		to = m.curDay
	}
	var n int64
	for d := from; d <= to; d++ {
		if d == m.curDay {
			n += m.cur.resting
			continue
		}
		at := int(d-m.firstDay)*dayLen + offResting
		n += dec(m.past.days[at : at+5])
	}
	return n
}

// validLabel accepts short lowercase names: letters, digits, '-' and '_'.
// A fixed alphabet means labels are safe to print anywhere and can never
// contain the '=' or newline that separate stored labels.
func validLabel(s string) bool {
	if len(s) == 0 || len(s) > maxLabelLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_'
		if !ok {
			return false
		}
	}
	return true
}

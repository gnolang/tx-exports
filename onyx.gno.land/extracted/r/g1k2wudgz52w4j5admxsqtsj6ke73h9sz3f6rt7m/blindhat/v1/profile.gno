package blindhat

import (
	"chain"
	"strings"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/ornament/v1"
)

const (
	maxNickname = 40
	maxWishlist = 1000
)

// Host perk levels, by rounds finished as host. The perks that change the
// ornament come with the art pass.
var perkLevels = []struct {
	Name     string
	Finished int
}{
	{"Host", 1},
	{"Seasoned host", 3},
	{"Grand host", 10},
}

var (
	profiles book // address -> packed profile
	stats    book // address -> packed record
)

// book keeps one packed string per wallet, spread over 32 maps by the
// address's last character. A new wallet costs a map entry rather than a
// tree node, and a write rewrites one map: about a thirty-second of them.
type book struct {
	shelves [32]map[string]string
}

// bech32Chars is the alphabet of an address's data part.
const bech32Chars = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"

func shelf(who address) int {
	s := who.String()
	if s == "" {
		return 0
	}
	if i := strings.IndexByte(bech32Chars, s[len(s)-1]); i >= 0 {
		return i
	}
	return 0
}

func (b *book) get(who address) string { return b.shelves[shelf(who)][who.String()] }

func (b *book) set(who address, v string) {
	i := shelf(who)
	if b.shelves[i] == nil {
		b.shelves[i] = map[string]string{}
	}
	b.shelves[i][who.String()] = v
}

type profile struct {
	Nickname string
	Wishlist string
}

// record counts what a wallet has done across rounds.
type record struct {
	Hosted    int // rounds created
	Finished  int // rounds hosted that reached exchange day
	Watchdog  int // flags upheld
	Spark     int // rounds created by people they referred
	Kept      int // keepsakes held
	Detective int // times they named their Santa
	Since     int // exchange day's year of their first keepsake; 0 before it
}

// SetProfile sets the caller's nickname, used on keepsakes minted from now on,
// and a standing wishlist the app offers when they join a round.
func SetProfile(cur realm, nickname, wishlist string) {
	checkText(nickname, maxNickname, "nickname", true)
	checkText(wishlist, maxWishlist, "wishlist", true)
	who := cur.Previous().Address()
	profiles.set(who, (&packer{}).str(nickname).str(wishlist).done())
	chain.Emit("SetProfile", "who", who.String())
}

func profileOf(who address) profile {
	s := profiles.get(who)
	if s == "" {
		return profile{}
	}
	u := &unpacker{s: s}
	return profile{Nickname: u.str(), Wishlist: u.str()}
}

func readStats(who address) record {
	s := stats.get(who)
	if s == "" {
		return record{}
	}
	u := &unpacker{s: s}
	s2 := record{Hosted: int(u.num()), Finished: int(u.num()), Watchdog: int(u.num()), Spark: int(u.num()), Kept: int(u.num())}
	s2.Detective, s2.Since = int(u.num()), int(u.num())
	return s2
}

func addStats(who address, f func(s *record)) {
	s := readStats(who)
	f(&s)
	p := &packer{}
	p.num(int64(s.Hosted)).num(int64(s.Finished)).num(int64(s.Watchdog)).num(int64(s.Spark)).num(int64(s.Kept))
	p.num(int64(s.Detective)).num(int64(s.Since))
	stats.set(who, p.done())
}

// Facts is what a wallet's record gives designs and award campaigns: kept,
// hosted, finished, watchdog, spark, detective and since. A keepsake adds
// group and year from its round.
func Facts(who address) []ornament.Fact {
	s := readStats(who)
	return []ornament.Fact{
		{Key: "kept", Value: s.Kept},
		{Key: "hosted", Value: s.Hosted},
		{Key: "finished", Value: s.Finished},
		{Key: "watchdog", Value: s.Watchdog},
		{Key: "spark", Value: s.Spark},
		{Key: "detective", Value: s.Detective},
		{Key: "since", Value: s.Since},
	}
}

// perkLevel is the highest level reached, or "" before the first.
func perkLevel(s record) string {
	level := ""
	for _, l := range perkLevels {
		if s.Finished >= l.Finished {
			level = l.Name
		}
	}
	return level
}

// displayName is the profile nickname, or the name given at registration.
func displayName(m *member) string {
	if p := profileOf(m.Addr); p.Nickname != "" {
		return p.Nickname
	}
	return m.Name
}

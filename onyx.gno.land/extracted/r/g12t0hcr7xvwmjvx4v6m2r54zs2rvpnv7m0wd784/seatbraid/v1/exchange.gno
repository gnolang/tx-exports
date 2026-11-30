// Package seatbraid is a consent-preserving workshop seat exchange realm.
//
// An organizer opens one exchange with a fixed roster. Each attendee may rank
// the other seats they would accept in place of their own. After the deadline,
// anyone can settle the exchange. The realm runs top trading cycles, validates
// the permutation and consent conditions, commits the receipt atomically, and
// emits one event per state change.
package seatbraid

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatmatch/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	// FormatVersion prefixes every chain-facing value string.
	FormatVersion = "seatbraid/v1"
	// RealmPath is the deployed realm path used by native links.
	RealmPath = "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"
	// RealmURLPath is the gnoweb path below the /r/ prefix.
	RealmURLPath = "g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"

	MinSeats     = 2
	MaxSeats     = 12
	MaxSlugLen   = 32
	MaxTitleLen  = 64
	MaxLabelLen  = 32
	MaxRosterLen = 1024
	MaxRankLen   = 32

	MinCloseWindow = int64(20)
	MaxCloseWindow = int64(10000)

	PageSize = 10

	// zeroAddress is the canonical bech32 encoding of 20 zero bytes.
	zeroAddress = "g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqluuxe"

	// bech32Charset is the original Bech32 data alphabet. It excludes '1',
	// so a canonical g1 address has exactly one separator at index 1.
	bech32Charset = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
	bech32Invalid = byte(0xff)

	maxUint32 = uint32(4294967295)
)

// bech32Values maps an ASCII byte to its 5-bit Bech32 value, or 0xff when the
// byte is not in the alphabet. A table avoids a 32-byte search per address
// character, which otherwise dominates Create gas for a 12-seat roster.
var bech32Values = [128]byte{
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0x0f, 0xff, 0x0a, 0x11, 0x15, 0x14, 0x1a, 0x1e, 0x07, 0x05, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0x1d, 0xff, 0x18, 0x0d, 0x19, 0x09, 0x08, 0x17, 0xff, 0x12, 0x16, 0x1f, 0x1b, 0x13, 0xff,
	0x01, 0x00, 0x03, 0x10, 0x0b, 0x1c, 0x0c, 0x0e, 0x06, 0x04, 0x02, 0xff, 0xff, 0xff, 0xff, 0xff,
}

type cycle struct {
	Count uint8
	Seats [seatmatch.MaxSeats]uint8
}

type round struct {
	CycleCount uint8
	Cycles     [seatmatch.MaxSeats]cycle
}

type seat struct {
	Holder      address
	Label       string
	Choices     [seatmatch.MaxChoices]uint8
	ChoiceCount uint8
	Revision    uint32
	Assigned    uint8
	Round       uint8
}

type exchange struct {
	Host        address
	Slug        string
	Title       string
	CloseHeight int64
	SeatCount   uint8
	Settled     bool
	RoundCount  uint8
	Rounds      [seatmatch.MaxRounds]round
	Seats       [seatmatch.MaxSeats]seat
}

// exchanges is the only persistent directory. Keys are "<host>/<slug>".
var exchanges = avl.NewTree()

func exchangeKey(host address, slug string) string {
	return host.String() + "/" + slug
}

// bech32GeneratorXor maps the five high checksum bits to the XOR of the
// selected generator polynomials. It replaces five conditional XORs per input
// value with one table lookup, which keeps realm gas bounded.
var bech32GeneratorXor = [32]uint32{
	0x00000000, 0x3b6a57b2, 0x26508e6d, 0x1d3ad9df, 0x1ea119fa, 0x25cb4e48, 0x38f19797, 0x039bc025,
	0x3d4233dd, 0x0628646f, 0x1b12bdb0, 0x2078ea02, 0x23e32a27, 0x18897d95, 0x05b3a44a, 0x3ed9f3f8,
	0x2a1462b3, 0x117e3501, 0x0c44ecde, 0x372ebb6c, 0x34b57b49, 0x0fdf2cfb, 0x12e5f524, 0x298fa296,
	0x1756516e, 0x2c3c06dc, 0x3106df03, 0x0a6c88b1, 0x09f74894, 0x329d1f26, 0x2fa7c6f9, 0x14cd914b,
}

// bech32Polymod returns the BIP-173 checksum residue. An original Bech32
// checksum residues to 1; a Bech32m checksum residues to 0x2bc830a3. The VM
// decoder accepts both variants and discards the version, so the realm must
// check the version itself.
func bech32Polymod(values []byte) uint32 {
	chk := uint32(1)
	for i := 0; i < len(values); i++ {
		chk = (chk&0x1ffffff)<<5 ^ uint32(values[i]) ^ bech32GeneratorXor[chk>>25]
	}
	return chk
}

// decodeCanonicalAddress decodes the exact original-Bech32 spelling of a
// 20-byte g1 address. It rejects uppercase and mixed case, the Bech32m
// variant, non-charset bytes, bad padding, and payloads that are not 20 bytes.
func decodeCanonicalAddress(text string) ([]byte, bool) {
	if len(text) != 40 {
		return nil, false
	}
	if text[0] != 'g' || text[1] != '1' {
		return nil, false
	}
	var words [38]byte
	for i := 2; i < len(text); i++ {
		c := text[i]
		if c >= 128 {
			return nil, false
		}
		value := bech32Values[c]
		if value == bech32Invalid {
			return nil, false
		}
		words[i-2] = value
	}
	var values [41]byte
	values[0], values[1], values[2] = 3, 0, 7 // HRP "g": high bits, 0, low 5 bits
	for i := 0; i < len(words); i++ {
		values[i+3] = words[i]
	}
	if bech32Polymod(values[:]) != 1 {
		return nil, false
	}
	out := make([]byte, 0, 20)
	acc := uint32(0)
	bits := 0
	for i := 0; i < len(words)-6; i++ {
		acc = (acc << 5) | uint32(words[i])
		bits += 5
		for bits >= 8 {
			bits -= 8
			out = append(out, byte(acc>>uint(bits)))
		}
		acc &= (1 << uint(bits)) - 1
	}
	if bits != 0 || len(out) != 20 {
		return nil, false
	}
	return out, true
}

// canonicalAddress requires the exact lowercase original-Bech32 spelling of a
// valid, nonzero 20-byte address. The VM decoder accepts uppercase input and
// the Bech32m variant, so a stored spelling could otherwise differ from the
// account's canonical rendering and defeat duplicate detection.
func canonicalAddress(a address, field string) address {
	text := a.String()
	if len(text) != 40 {
		panic(field + " must be a 40-byte bech32 g1 address")
	}
	payload, ok := decodeCanonicalAddress(text)
	if !ok {
		panic(field + " must use canonical lowercase original-bech32")
	}
	if !a.IsValid() {
		panic(field + " is not a valid bech32 address")
	}
	nonzero := false
	for i := 0; i < len(payload); i++ {
		if payload[i] != 0 {
			nonzero = true
		}
	}
	if !nonzero {
		panic(field + " must not be the zero address")
	}
	return a
}

// assertActor checks the caller shape and coin envelope after the public
// entry point has called runtime.AssertOriginCall directly. The direct call is
// required because the VM counts call boundaries to distinguish a direct
// MsgCall from a forwarded call.
func assertActor(cur realm, op string) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(op + ": direct user call required")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic(op + ": attached coins are not accepted")
	}
	return prev.Address()
}

func isAlnum(c byte) bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
}

func isLowerAlnum(c byte) bool {
	return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
}

func slugOK(slug string) bool {
	if len(slug) < 1 || len(slug) > MaxSlugLen {
		return false
	}
	for i := 0; i < len(slug); i++ {
		c := slug[i]
		if !isLowerAlnum(c) && c != '-' {
			return false
		}
	}
	return isLowerAlnum(slug[0]) && isLowerAlnum(slug[len(slug)-1])
}

func validateSlug(slug string) {
	if !slugOK(slug) {
		panic("slug must be 1-32 lowercase letters, digits, and hyphens, starting and ending with a letter or digit")
	}
}

// validateText accepts a conservative plain-text allowlist: ASCII letters,
// digits, space, hyphen, period, and apostrophe. It rejects markdown-active
// punctuation, delimiters, control bytes, and leading/trailing spaces.
func validateText(value string, maxLen int, field string) {
	if len(value) < 1 || len(value) > maxLen {
		panic(field + " length out of range")
	}
	if value[0] == ' ' || value[len(value)-1] == ' ' {
		panic(field + " must not start or end with a space")
	}
	for i := 0; i < len(value); i++ {
		c := value[i]
		ok := isAlnum(c) || c == ' ' || c == '-' || c == '.' || c == '\''
		if !ok {
			panic(field + " contains a disallowed character")
		}
	}
}

func validateTitle(title string) {
	validateText(title, MaxTitleLen, "title")
}

func validateLabel(label string) {
	validateText(label, MaxLabelLen, "label")
}

// parseRoster parses one "address,label" pair per line. It validates the whole
// roster before returning a new exchange value; the caller inserts only after
// this function succeeds.
func parseRoster(host address, slug, title string, closeHeight int64, roster string) exchange {
	if len(roster) < 1 || len(roster) > MaxRosterLen {
		panic("roster must be 1-1024 bytes")
	}
	if strings.Contains(roster, "\r") {
		panic("roster must use LF line endings")
	}
	lines := strings.Split(roster, "\n")
	if len(lines) < MinSeats || len(lines) > MaxSeats {
		panic("roster must contain 2-12 lines")
	}

	var ex exchange
	ex.Host = host
	ex.Slug = slug
	ex.Title = title
	ex.CloseHeight = closeHeight
	ex.SeatCount = uint8(len(lines))

	for i := 0; i < len(lines); i++ {
		line := lines[i]
		if line == "" {
			panic("roster contains an empty line")
		}
		if strings.Count(line, ",") != 1 {
			panic("roster line must be exactly address,label")
		}
		parts := strings.Split(line, ",")
		addrText := parts[0]
		label := parts[1]
		holder := canonicalAddress(address(addrText), "holder address")
		validateLabel(label)
		for j := 0; j < i; j++ {
			if ex.Seats[j].Holder == holder {
				panic("duplicate holder address")
			}
			if ex.Seats[j].Label == label {
				panic("duplicate seat label")
			}
		}
		ex.Seats[i].Holder = holder
		ex.Seats[i].Label = label
	}
	return ex
}

func mustExchangeKey(key string) exchange {
	value := exchanges.Get(key)
	if value == nil {
		panic("exchange not found")
	}
	return value.(exchange)
}

// Create opens an exchange. The caller becomes host. The complete roster,
// labels, and deadline become immutable at creation.
func Create(cur realm, slug, title string, closeHeight int64, roster string) {
	runtime.AssertOriginCall()
	host := assertActor(cur, "Create")
	create(host, slug, title, closeHeight, roster)
}

func create(host address, slug, title string, closeHeight int64, roster string) {
	host = canonicalAddress(host, "Create: host address")
	validateSlug(slug)
	validateTitle(title)
	now := runtime.ChainHeight()
	if closeHeight <= now {
		panic("Create: close height must be in the future")
	}
	window := closeHeight - now
	if window < MinCloseWindow || window > MaxCloseWindow {
		panic("Create: close height must be 20-10000 blocks ahead")
	}

	key := exchangeKey(host, slug)
	if exchanges.Has(key) {
		panic("Create: exchange already exists")
	}
	ex := parseRoster(host, slug, title, closeHeight, roster)
	exchanges.Set(key, ex)

	chain.Emit("ExchangeOpened",
		"host", host.String(),
		"slug", slug,
		"close_height", ufmt.Sprintf("%d", closeHeight),
		"count", ufmt.Sprintf("%d", ex.SeatCount),
	)
}

// parseChoices parses canonical comma-separated seat IDs, most preferred
// first. Empty input clears all choices. It rejects spaces, leading zeros,
// repeated IDs, unknown IDs, and the holder's own seat.
func parseChoices(input string, ownSeat uint8, seatCount uint8) ([seatmatch.MaxChoices]uint8, uint8) {
	var out [seatmatch.MaxChoices]uint8
	if input == "" {
		return out, 0
	}
	if len(input) > MaxRankLen {
		panic("Rank: ranking input must be at most 32 bytes")
	}
	parts := strings.Split(input, ",")
	if len(parts) > seatmatch.MaxChoices {
		panic("Rank: too many choices")
	}
	for i := 0; i < len(parts); i++ {
		part := parts[i]
		if len(part) < 1 || len(part) > 2 {
			panic("Rank: choice must be a canonical seat ID")
		}
		if len(part) > 1 && part[0] == '0' {
			panic("Rank: choice must not have a leading zero")
		}
		value := 0
		for j := 0; j < len(part); j++ {
			c := part[j]
			if c < '0' || c > '9' {
				panic("Rank: choice must contain digits only")
			}
			value = value*10 + int(c-'0')
		}
		if value < 1 || value > int(seatCount) {
			panic("Rank: choice ID out of range")
		}
		if value == int(ownSeat) {
			panic("Rank: own seat cannot be a choice")
		}
		for j := 0; j < i; j++ {
			if out[j] == uint8(value) {
				panic("Rank: duplicate choice")
			}
		}
		out[i] = uint8(value)
	}
	return out, uint8(len(parts))
}

// Rank replaces one holder's preference list before close. The expected
// revision makes the write compare-and-swap; a stale caller must reload.
func Rank(cur realm, host address, slug string, expectedRevision uint32, choices string) {
	runtime.AssertOriginCall()
	actor := assertActor(cur, "Rank")
	rank(actor, host, slug, expectedRevision, choices)
}

func rank(actor address, host address, slug string, expectedRevision uint32, choices string) {
	validateSlug(slug)
	key := exchangeKey(host, slug)
	ex := mustExchangeKey(key)
	if ex.Settled {
		panic("Rank: exchange already settled")
	}
	if runtime.ChainHeight() >= ex.CloseHeight {
		panic("Rank: exchange is closed")
	}

	idx := -1
	for i := 0; i < int(ex.SeatCount); i++ {
		if ex.Seats[i].Holder == actor {
			idx = i
			break
		}
	}
	if idx < 0 {
		panic("Rank: caller holds no seat in this exchange")
	}
	if ex.Seats[idx].Revision != expectedRevision {
		panic("Rank: stale revision")
	}
	if ex.Seats[idx].Revision == maxUint32 {
		panic("Rank: revision exhausted")
	}

	parsed, count := parseChoices(choices, uint8(idx+1), ex.SeatCount)
	ex.Seats[idx].Choices = parsed
	ex.Seats[idx].ChoiceCount = count
	ex.Seats[idx].Revision++
	exchanges.Set(key, ex)

	chain.Emit("RankingChanged",
		"host", host.String(),
		"slug", slug,
		"seat", ufmt.Sprintf("%d", idx+1),
		"revision", ufmt.Sprintf("%d", ex.Seats[idx].Revision),
	)
}

// Settle computes and commits the allocation after close. It validates the
// permutation and every move's consent before persisting anything. A repeat
// call on a settled exchange is a no-op and emits no second event.
func Settle(cur realm, host address, slug string) {
	runtime.AssertOriginCall()
	assertActor(cur, "Settle")
	settle(host, slug)
}

func settle(host address, slug string) {
	validateSlug(slug)
	key := exchangeKey(host, slug)
	ex := mustExchangeKey(key)
	if ex.Settled {
		return
	}
	if runtime.ChainHeight() < ex.CloseHeight {
		panic("Settle: exchange is still open")
	}

	var in seatmatch.Input
	in.SeatCount = ex.SeatCount
	for i := 0; i < int(ex.SeatCount); i++ {
		in.Choices[i] = ex.Seats[i].Choices
		in.Counts[i] = ex.Seats[i].ChoiceCount
	}
	res := seatmatch.Match(in)

	var seen [seatmatch.MaxSeats + 1]bool
	moved := 0
	for i := 0; i < int(ex.SeatCount); i++ {
		final := res.Final[i]
		if final < 1 || final > ex.SeatCount {
			panic("Settle: assignment out of range")
		}
		if seen[final] {
			panic("Settle: assignment is not a permutation")
		}
		seen[final] = true
		if final != uint8(i+1) {
			consented := false
			for c := 0; c < int(ex.Seats[i].ChoiceCount); c++ {
				if ex.Seats[i].Choices[c] == final {
					consented = true
					break
				}
			}
			if !consented {
				panic("Settle: move without consent")
			}
			moved++
		}
	}
	for s := 1; s <= int(ex.SeatCount); s++ {
		if !seen[s] {
			panic("Settle: seat missing from assignment")
		}
	}

	for i := 0; i < int(ex.SeatCount); i++ {
		ex.Seats[i].Assigned = res.Final[i]
		ex.Seats[i].Round = res.Round[i]
	}
	ex.RoundCount = res.RoundCount
	for r := 0; r < int(res.RoundCount); r++ {
		ex.Rounds[r].CycleCount = res.Rounds[r].CycleCount
		for c := 0; c < int(res.Rounds[r].CycleCount); c++ {
			src := res.Rounds[r].Cycles[c]
			ex.Rounds[r].Cycles[c].Count = src.Count
			for k := 0; k < int(src.Count); k++ {
				ex.Rounds[r].Cycles[c].Seats[k] = src.Seats[k]
			}
		}
	}
	ex.Settled = true
	exchanges.Set(key, ex)

	chain.Emit("ExchangeSettled",
		"host", host.String(),
		"slug", slug,
		"moved", ufmt.Sprintf("%d", moved),
		"rounds", ufmt.Sprintf("%d", ex.RoundCount),
	)
}

func formatChoices(s seat) string {
	var out string
	for i := 0; i < int(s.ChoiceCount); i++ {
		if i > 0 {
			out += ","
		}
		out += ufmt.Sprintf("%d", s.Choices[i])
	}
	return out
}

// Header returns the versioned, single-line exchange record. It is bounded and
// contains no mutable reference. Fields are pipe-delimited; titles, slugs, and
// labels are validated to exclude the delimiter.
func Header(host address, slug string) string {
	validateSlug(slug)
	ex := mustExchangeKey(exchangeKey(host, slug))
	return ufmt.Sprintf("%s|%s|%s|%s|%d|%d|%t|%d",
		FormatVersion,
		ex.Host.String(),
		ex.Slug,
		ex.Title,
		ex.CloseHeight,
		ex.SeatCount,
		ex.Settled,
		ex.RoundCount,
	)
}

// SeatRow returns one versioned, single-line seat record.
func SeatRow(host address, slug string, id uint8) string {
	validateSlug(slug)
	ex := mustExchangeKey(exchangeKey(host, slug))
	if id < 1 || id > ex.SeatCount {
		panic("SeatRow: seat ID out of range")
	}
	s := ex.Seats[int(id)-1]
	return ufmt.Sprintf("%s|%d|%s|%s|%s|%d|%d|%d",
		FormatVersion,
		id,
		s.Holder.String(),
		s.Label,
		formatChoices(s),
		s.Revision,
		s.Assigned,
		s.Round,
	)
}

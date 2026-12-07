package campaign

import (
	"strconv"
	"strings"

	"gno.land/p/nym-pigeon999/rc2/coo/fault/v0"
	"gno.land/p/nym-pigeon999/rc2/coo/linkkey/v0"
)

const (
	entrySeparator = ','
	fieldSeparator = ':'
)

// Entry is one parsed AddLinks entry.
type Entry struct {
	PublicKey string // normalized
	Seal      string // sealed mode: linkkey.SealLength lowercase hex chars
	Card      string // CardLength chars when the campaign has cards
}

// EntryFormat describes the entries the campaign expects.
func (c *Campaign) EntryFormat() string {
	format := "<pubkey>"
	if c.IsSealed() {
		format += ":<seal>"
	}

	if c.CardLength > 0 {
		format += ":<card>"
	}

	return format
}

// entryWidth is the length of one entry, separators excluded.
func (c *Campaign) entryWidth() int {
	width := linkkey.PublicKeyLength
	if c.IsSealed() {
		width += 1 + linkkey.SealLength
	}

	if c.CardLength > 0 {
		width += 1 + c.CardLength
	}

	return width
}

// ParseEntries splits comma-separated AddLinks entries.
// Every entry has the same width
// (pubkey, then ":<seal>" in sealed mode and ":<card>" with message cards),
// so entries are cut at fixed offsets instead of searched for separators.
// Duplicate keys within the call are rejected.
func (c *Campaign) ParseEntries(entries string) ([]Entry, error) {
	width := c.entryWidth()
	malformed := fault.InvalidArgument("links of this campaign are " + c.EntryFormat() +
		" (seal: " + strconv.Itoa(linkkey.SealLength) + " hex chars, card: " + strconv.Itoa(c.CardLength) +
		" chars), comma-separated, 1.." + strconv.Itoa(MaxLinksPerCall) + " per call")

	// Reject oversized input before any arithmetic on its length.
	if entries == "" || len(entries) > MaxLinksPerCall*(width+1) || (len(entries)+1)%(width+1) != 0 {
		return nil, malformed
	}

	count := (len(entries) + 1) / (width + 1)
	parsed := make([]Entry, count)
	seen := make(map[string]bool, count)

	for index := 0; index < count; index++ {
		start := index * (width + 1)
		if index > 0 && entries[start-1] != entrySeparator {
			return nil, malformed
		}

		entry, err := c.parseEntry(entries[start:start+width], malformed)
		if err != nil {
			return nil, err
		}

		if seen[entry.PublicKey] {
			return nil, fault.InvalidArgument("duplicate public key " + entry.PublicKey)
		}

		seen[entry.PublicKey] = true
		parsed[index] = entry
	}

	return parsed, nil
}

// parseEntry parses one entry of exactly entryWidth chars.
func (c *Campaign) parseEntry(record string, malformed error) (Entry, error) {
	publicKey, err := linkkey.NormalizePublicKey(record[:linkkey.PublicKeyLength])
	if err != nil {
		return Entry{}, err
	}

	entry := Entry{PublicKey: publicKey}
	offset := linkkey.PublicKeyLength

	if c.IsSealed() {
		if record[offset] != fieldSeparator {
			return Entry{}, malformed
		}

		seal := strings.ToLower(record[offset+1 : offset+1+linkkey.SealLength])
		if !linkkey.IsLowerHex(seal) {
			return Entry{}, fault.InvalidArgument("the seal must be " + strconv.Itoa(linkkey.SealLength) + " hex chars")
		}

		entry.Seal = seal
		offset += 1 + linkkey.SealLength
	}

	if c.CardLength > 0 {
		if record[offset] != fieldSeparator {
			return Entry{}, malformed
		}

		card := record[offset+1:]
		if !IsCard(card) {
			return Entry{}, fault.InvalidArgument(
				"a card must be base64url chars (A-Z a-z 0-9 - _) right-padded with \".\"")
		}

		entry.Card = card
	}

	return entry, nil
}

// cardChars marks the bytes of a card's base64url text: A-Z, a-z, 0-9, "-" and "_".
// A table lookup is the cheapest per-char check the VM runs.
var cardChars = func() [256]bool {
	var chars [256]bool
	for character := 'A'; character <= 'Z'; character++ {
		chars[character] = true
	}

	for character := 'a'; character <= 'z'; character++ {
		chars[character] = true
	}

	for character := '0'; character <= '9'; character++ {
		chars[character] = true
	}

	chars['-'] = true
	chars['_'] = true

	return chars
}()

// cardPadding pads a card to its fixed length.
const cardPadding = '.'

// IsCard reports whether card is base64url text (unpadded alphabet) right-padded with ".":
// the encrypted message card the web app builds.
// Cards are echoed by queries and events, so only this plain text is stored.
func IsCard(card string) bool {
	end := len(card)
	for end > 0 && card[end-1] == cardPadding {
		end--
	}

	for index := 0; index < end; index++ {
		if !cardChars[card[index]] {
			return false
		}
	}

	return true
}

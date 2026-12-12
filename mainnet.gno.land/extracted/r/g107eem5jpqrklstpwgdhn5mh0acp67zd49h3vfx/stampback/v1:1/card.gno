package stampback

import (
	"strconv"
	"strings"
)

// A postcard is stored as one string, not a struct: in a tree node a string
// is stored inline, while a struct is one more stored object, which costs
// about three times the bytes (see README, "Storage layout").

// idDigits is the width of the zero-padded id in a key, so keys of one inbox
// sort by id.
const idDigits = 10

type card struct {
	id      uint64
	to      address
	kind    byte
	from    string
	posted  int64
	expires int64
	text    string
}

func keyOf(to address, id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) < idDigits {
		s = strings.Repeat("0", idDigits-len(s)) + s
	}
	return string(to) + "/" + s
}

// inboxRange returns the key range that holds every postcard for `to`:
// '0' is the byte right after '/'.
func inboxRange(to address) (start, end string) {
	return string(to) + "/", string(to) + "0"
}

func encode(kind byte, from string, posted, expires int64, text string) string {
	return string(kind) + "|" + from + "|" +
		strconv.FormatInt(posted, 10) + "|" +
		strconv.FormatInt(expires, 10) + "|" + text
}

// decode reads a record written by encode. Records are only ever written by
// encode, so a malformed one is a bug and panics.
func decode(key, v string) card {
	f := strings.SplitN(v, "|", 5)
	if len(f) != 5 || len(f[0]) != 1 {
		panic("stampback: corrupt record " + key)
	}
	slash := strings.LastIndexByte(key, '/')
	id, err1 := strconv.ParseUint(key[slash+1:], 10, 64)
	posted, err2 := strconv.ParseInt(f[2], 10, 64)
	expires, err3 := strconv.ParseInt(f[3], 10, 64)
	if slash < 0 || err1 != nil || err2 != nil || err3 != nil {
		panic("stampback: corrupt record " + key)
	}
	return card{
		id:      id,
		to:      address(key[:slash]),
		kind:    f[0][0],
		from:    f[1],
		posted:  posted,
		expires: expires,
		text:    f[4],
	}
}

// sentBy reports whether record v was sent by `from`, without decoding it:
// the sender field starts after "<kind>|" and ends at the next '|'.
func sentBy(v, from string) bool {
	end := 2 + len(from)
	return len(v) > end && v[2:end] == from && v[end] == '|'
}

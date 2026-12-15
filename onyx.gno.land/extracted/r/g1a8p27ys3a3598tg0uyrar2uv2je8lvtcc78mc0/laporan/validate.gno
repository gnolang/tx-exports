package laporan

import (
	"strconv"
	"strings"
	"unicode/utf8"
)

// cleanText trims s and panics unless it is valid UTF-8, free of control
// characters, and between min and max bytes long.
func cleanText(field, s string, min, max int) string {
	s = strings.TrimSpace(s)
	if !utf8.ValidString(s) {
		panic(field + " is not valid UTF-8")
	}
	if len(s) < min {
		panic(field + " is required")
	}
	if len(s) > max {
		panic(field + " is " + strconv.Itoa(len(s)) + " bytes, the limit is " + strconv.Itoa(max))
	}
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			panic(field + " contains a control character")
		}
	}
	return s
}

// cleanHash panics unless h is a SHA-256 digest written as 64 lowercase hex
// characters.
func cleanHash(h string) string {
	h = strings.TrimSpace(h)
	if len(h) != 64 {
		panic("hash must be a SHA-256 digest: 64 lowercase hex characters")
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f') {
			panic("hash must be a SHA-256 digest: 64 lowercase hex characters")
		}
	}
	return h
}

// parseSeats reads "Role:address,Role:address" from the bottom seat up.
func parseSeats(s string) []seat {
	parts := strings.Split(s, ",")
	if len(parts) < minSeats || len(parts) > maxSeats {
		panic("a line needs " + strconv.Itoa(minSeats) + " to " + strconv.Itoa(maxSeats) + " seats, written as Role:address pairs separated by commas")
	}

	seats := make([]seat, 0, len(parts))
	for i, part := range parts {
		n := strconv.Itoa(i)
		pair := strings.SplitN(part, ":", 2)
		if len(pair) != 2 {
			panic("seat " + n + " must be written as Role:address")
		}
		role := cleanText("role of seat "+n, pair[0], 1, maxRole)
		holder := address(strings.TrimSpace(pair[1]))
		if !holder.IsValid() {
			panic("seat " + n + " has an invalid address")
		}
		for j, other := range seats {
			if other.holder == holder {
				panic("seats " + strconv.Itoa(j) + " and " + n + " share an address: each seat needs its own")
			}
			if other.role == role {
				panic("seats " + strconv.Itoa(j) + " and " + n + " share the role name " + role)
			}
		}
		seats = append(seats, seat{role: role, holder: holder})
	}
	return seats
}

package backgammon

import (
	"errors"
	"strings"
)

// Parse reads a play in standard notation, numbered from the mover's side:
// "24/18 13/11", "bar/22", "6/off", "8/5(2)" for the same move twice,
// "13/7/1" for one checker moving twice. A trailing "*" (hit) is accepted
// and ignored. Moves may be separated by spaces or commas. An empty string
// is the empty play (a pass).
func Parse(s string) ([]Move, error) {
	s = strings.ToLower(strings.TrimSpace(s))
	s = strings.ReplaceAll(s, ",", " ")
	var moves []Move
	for _, tok := range strings.Fields(s) {
		count := 1
		if open := strings.Index(tok, "("); open >= 0 {
			if !strings.HasSuffix(tok, ")") {
				return nil, errors.New("bad repeat in " + quote(tok))
			}
			n, ok := atoi(tok[open+1 : len(tok)-1])
			if !ok || n < 1 || n > 4 {
				return nil, errors.New("bad repeat in " + quote(tok))
			}
			count = n
			tok = tok[:open]
		}
		parts := strings.Split(tok, "/")
		if len(parts) < 2 {
			return nil, errors.New("expected from/to in " + quote(tok))
		}
		pts := make([]int, len(parts))
		for i, p := range parts {
			p = strings.TrimSuffix(p, "*")
			v, ok := pointOf(p)
			if !ok {
				return nil, errors.New("bad point " + quote(p))
			}
			pts[i] = v
		}
		for r := 0; r < count; r++ {
			for i := 0; i+1 < len(pts); i++ {
				from, to := pts[i], pts[i+1]
				if from == OffPoint || to == BarPoint || to >= from {
					return nil, errors.New("checkers move toward your 1-point: " + quote(tok))
				}
				moves = append(moves, Move{From: from, To: to})
			}
		}
		if len(moves) > 4 {
			return nil, errors.New("a turn has at most four moves")
		}
	}
	return moves, nil
}

func pointOf(s string) (int, bool) {
	switch s {
	case "bar", "b", "25":
		return BarPoint, true
	case "off", "o", "0":
		return OffPoint, true
	}
	v, ok := atoi(s)
	if !ok || v < 1 || v > 24 {
		return 0, false
	}
	return v, true
}

func atoi(s string) (int, bool) {
	if s == "" || len(s) > 3 {
		return 0, false
	}
	n := 0
	for _, r := range s {
		if r < '0' || r > '9' {
			return 0, false
		}
		n = n*10 + int(r-'0')
	}
	return n, true
}

func quote(s string) string {
	if len(s) > 20 {
		s = s[:20] + "..."
	}
	return "\"" + s + "\""
}

// String writes the move in standard notation, with "*" for a hit.
func (m Move) String() string {
	s := pointName(m.From) + "/" + pointName(m.To)
	if m.Hit {
		s += "*"
	}
	return s
}

func pointName(p int) string {
	switch p {
	case BarPoint:
		return "bar"
	case OffPoint:
		return "off"
	}
	return itoa(p)
}

// Format writes moves in standard notation separated by spaces, or "pass".
func Format(moves []Move) string {
	if len(moves) == 0 {
		return "pass"
	}
	parts := make([]string, len(moves))
	for i, m := range moves {
		parts[i] = m.String()
	}
	return strings.Join(parts, " ")
}

// Plain writes moves without hit marks, ready to be sent back to Parse.
func Plain(moves []Move) string {
	parts := make([]string, len(moves))
	for i, m := range moves {
		parts[i] = pointName(m.From) + "/" + pointName(m.To)
	}
	return strings.Join(parts, " ")
}

package marble

import (
	"errors"
	"strconv"
	"strings"
)

// The limits on a room.
const (
	MinPlanks = 3
	MaxPlanks = 8
	MinY      = 10 // planks stay clear of the top and bottom edges
	MaxY      = 68
	MinLength = 8
	MaxLength = 60
)

// ParsePlanks reads the wire format "12,20,60,30,0;40,50,80,44,1": planks
// separated by ";", each x1,y1,x2,y2,k with k 0 for wood or 1 for a spring.
// Only one spelling of a room is accepted: plain digits, no spaces, signs,
// leading zeros or trailing ";". Its errors are short sentences for a person.
func ParsePlanks(s string) ([]Plank, error) {
	parts := strings.Split(s, ";")
	if len(parts) < MinPlanks || len(parts) > MaxPlanks {
		return nil, errors.New("a room has " + strconv.Itoa(MinPlanks) + " to " + strconv.Itoa(MaxPlanks) + " planks")
	}
	planks := make([]Plank, len(parts))
	for i, part := range parts {
		p, err := parsePlank(part)
		if err != nil {
			return nil, errors.New("plank " + strconv.Itoa(i+1) + ": " + err.Error())
		}
		planks[i] = p
	}
	return planks, nil
}

func parsePlank(s string) (Plank, error) {
	var n [5]int
	fields := strings.Split(s, ",")
	if len(fields) != len(n) {
		return Plank{}, errors.New("write it as x1,y1,x2,y2,k")
	}
	for i, f := range fields {
		v, ok := plainNumber(f)
		if !ok {
			return Plank{}, errors.New("numbers are plain whole numbers of up to 3 digits, with no signs, spaces or leading zeros")
		}
		n[i] = v
	}
	p := Plank{n[0], n[1], n[2], n[3], n[4] == 1}
	switch {
	case n[0] > 100 || n[2] > 100:
		return Plank{}, errors.New("x must be 0 to 100")
	case n[1] < MinY || n[1] > MaxY || n[3] < MinY || n[3] > MaxY:
		return Plank{}, errors.New("y must be " + strconv.Itoa(MinY) + " to " + strconv.Itoa(MaxY))
	case n[4] > 1:
		return Plank{}, errors.New("k must be 0 for wood or 1 for a spring")
	}
	dx, dy := p.X2-p.X1, p.Y2-p.Y1
	if l2 := dx*dx + dy*dy; l2 < MinLength*MinLength || l2 > MaxLength*MaxLength {
		return Plank{}, errors.New("length must be " + strconv.Itoa(MinLength) + " to " + strconv.Itoa(MaxLength))
	}
	return p, nil
}

// plainNumber reads a non-negative integer of at most 3 digits that has no leading zero.
func plainNumber(s string) (int, bool) {
	if len(s) == 0 || len(s) > 3 || (len(s) > 1 && s[0] == '0') {
		return 0, false
	}
	n := 0
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
		n = n*10 + int(s[i]-'0')
	}
	return n, true
}

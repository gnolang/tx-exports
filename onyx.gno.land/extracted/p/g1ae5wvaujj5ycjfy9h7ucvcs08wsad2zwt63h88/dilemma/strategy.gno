package dilemma

import (
	"errors"
	"strings"
)

const (
	MaxStates = 5
	Cooperate = 0
	Defect    = 1
)

type Strategy struct {
	N    int
	Act  [MaxStates]int
	Next [MaxStates][2]int
}

func Parse(code string) (Strategy, error) {
	var s Strategy
	size := len(code)
	if size == 0 || size%3 != 0 {
		return s, errors.New("code length must be a multiple of 3")
	}
	n := size / 3
	if n > MaxStates {
		return s, errors.New("a strategy has at most 5 states")
	}
	s.N = n
	for i := 0; i < n; i++ {
		switch code[i*3] {
		case 'C', 'c':
			s.Act[i] = Cooperate
		case 'D', 'd':
			s.Act[i] = Defect
		default:
			return s, errors.New("action must be C or D")
		}
		for k := 0; k < 2; k++ {
			ch := code[i*3+1+k]
			if ch < '0' || ch > '4' {
				return s, errors.New("next state must be a digit from 0 to 4")
			}
			next := int(ch - '0')
			if next >= n {
				return s, errors.New("next state points past the last state")
			}
			s.Next[i][k] = next
		}
	}
	return s, nil
}

func Encode(s Strategy) string {
	const acts = "CD"
	const digits = "01234"
	var b strings.Builder
	for i := 0; i < s.N; i++ {
		b.WriteString(acts[s.Act[i] : s.Act[i]+1])
		b.WriteString(digits[s.Next[i][0] : s.Next[i][0]+1])
		b.WriteString(digits[s.Next[i][1] : s.Next[i][1]+1])
	}
	return b.String()
}

func Canonical(code string) (string, error) {
	s, err := Parse(code)
	if err != nil {
		return "", err
	}
	return Encode(s), nil
}

func Mutate(s Strategy, state int, action string, nextOnC, nextOnD int) (Strategy, error) {
	if state < 0 || state >= s.N {
		return s, errors.New("state is out of range")
	}
	switch action {
	case "":
	case "C", "c":
		s.Act[state] = Cooperate
	case "D", "d":
		s.Act[state] = Defect
	default:
		return s, errors.New("action must be C, D or empty to keep it")
	}
	if nextOnC >= s.N || nextOnD >= s.N {
		return s, errors.New("next state is out of range")
	}
	if nextOnC >= 0 {
		s.Next[state][0] = nextOnC
	}
	if nextOnD >= 0 {
		s.Next[state][1] = nextOnD
	}
	return s, nil
}

func ValidName(name string) error {
	if len(name) == 0 || len(name) > 24 {
		return errors.New("name must be 1 to 24 characters")
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == ' ' || c == '_' || c == '-'
		if !ok {
			return errors.New("name may use letters, digits, space, underscore and hyphen")
		}
	}
	if name[0] == ' ' || name[len(name)-1] == ' ' {
		return errors.New("name may not start or end with a space")
	}
	return nil
}

type Classic struct {
	Name string
	Code string
}

func Classics() []Classic {
	return []Classic{
		{"Always Defect", "D00"},
		{"Tit for Tat", "C01D01"},
		{"Always Cooperate", "C00"},
		{"Grim Trigger", "C01D11"},
		{"Pavlov", "C01D10"},
		{"Tit for Two Tats", "C01C02D02"},
		{"Alternator", "C11D00"},
	}
}

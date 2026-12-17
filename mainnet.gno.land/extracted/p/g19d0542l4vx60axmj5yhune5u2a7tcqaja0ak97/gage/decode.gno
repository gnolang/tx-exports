package gage

import (
	"errors"
	"strconv"
	"strings"
)

// Helpers for decoding the input string of a claim. Inputs are plain text so
// that anyone can type one into a form or a terminal.

// Ints decodes "3,1,2" (spaces allowed, "" is the empty list) to []int64.
func Ints(input string) ([]int64, error) {
	input = strings.TrimSpace(input)
	if input == "" {
		return []int64{}, nil
	}
	parts := strings.Split(input, ",")
	out := make([]int64, 0, len(parts))
	for _, p := range parts {
		n, err := strconv.ParseInt(strings.TrimSpace(p), 10, 64)
		if err != nil {
			return nil, errors.New("not a list of integers")
		}
		out = append(out, n)
	}
	return out, nil
}

// Int decodes a single base-10 int64.
func Int(input string) (int64, error) {
	n, err := strconv.ParseInt(strings.TrimSpace(input), 10, 64)
	if err != nil {
		return 0, errors.New("not an integer")
	}
	return n, nil
}

// Uint decodes a single base-10 uint64.
func Uint(input string) (uint64, error) {
	n, err := strconv.ParseUint(strings.TrimSpace(input), 10, 64)
	if err != nil {
		return 0, errors.New("not an unsigned integer")
	}
	return n, nil
}

// Fields splits input on sep and requires exactly n fields. Fields are not
// trimmed, so whitespace can be part of a counterexample.
func Fields(input, sep string, n int) ([]string, error) {
	parts := strings.Split(input, sep)
	if len(parts) != n {
		return nil, errors.New("expected " + strconv.Itoa(n) + " fields")
	}
	return parts, nil
}

// FormatInts is the inverse of Ints.
func FormatInts(xs []int64) string {
	var b strings.Builder
	for i, x := range xs {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(strconv.FormatInt(x, 10))
	}
	return b.String()
}

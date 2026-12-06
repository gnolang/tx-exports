package wordplay

import (
	"errors"
	"strings"
)

// Dict is a sorted, deduplicated list of five-letter words packed into one
// string with no separators ("abackabase..."). Packing keeps the storage
// tiny and makes Has a binary search with no allocation.
type Dict struct {
	packed string
}

var ErrDictFormat = errors.New("dictionary must be sorted, unique, lowercase five-letter words")

// NewDict builds a Dict from whitespace-separated words, sorting is NOT
// done for you: the words must already be sorted and unique, which is
// checked.
func NewDict(words string) (*Dict, error) {
	fields := strings.Fields(words)
	var b strings.Builder
	prev := ""
	for _, w := range fields {
		n, err := Normalize(w)
		if err != nil || n != w || (prev != "" && w <= prev) {
			return nil, ErrDictFormat
		}
		b.WriteString(w)
		prev = w
	}
	return &Dict{packed: b.String()}, nil
}

// PackedDict wraps an already packed word list ("abackabase...", sorted,
// unique, lowercase). Only the length is checked, so it is O(1) and cheap
// enough for package init even with thousands of words: validate big lists
// in a unit test with Validate instead.
func PackedDict(packed string) (*Dict, error) {
	if len(packed)%WordLen != 0 {
		return nil, ErrDictFormat
	}
	return &Dict{packed: packed}, nil
}

// MustPackedDict is PackedDict that panics.
func MustPackedDict(packed string) *Dict {
	d, err := PackedDict(packed)
	if err != nil {
		panic(err.Error())
	}
	return d
}

// Validate checks that every word is five letters a-z and that the list is
// strictly sorted (so binary search works and there are no duplicates).
func (d *Dict) Validate() error {
	prev := ""
	for i := 0; i < d.Len(); i++ {
		w := d.At(i)
		for j := 0; j < WordLen; j++ {
			if w[j] < 'a' || w[j] > 'z' {
				return ErrDictFormat
			}
		}
		if i > 0 && w <= prev {
			return ErrDictFormat
		}
		prev = w
	}
	return nil
}

// MustDict is NewDict that panics, for package-level word lists.
func MustDict(words string) *Dict {
	d, err := NewDict(words)
	if err != nil {
		panic(err.Error())
	}
	return d
}

// Len returns the number of words.
func (d *Dict) Len() int { return len(d.packed) / WordLen }

// At returns word i (0-based).
func (d *Dict) At(i int) string { return d.packed[i*WordLen : (i+1)*WordLen] }

// Has reports whether w (normalized) is in the dictionary.
func (d *Dict) Has(w string) bool {
	return d.Index(w) >= 0
}

// Index returns the position of w, or -1.
func (d *Dict) Index(w string) int {
	lo, hi := 0, d.Len()-1
	for lo <= hi {
		mid := (lo + hi) / 2
		m := d.At(mid)
		switch {
		case m == w:
			return mid
		case m < w:
			lo = mid + 1
		default:
			hi = mid - 1
		}
	}
	return -1
}

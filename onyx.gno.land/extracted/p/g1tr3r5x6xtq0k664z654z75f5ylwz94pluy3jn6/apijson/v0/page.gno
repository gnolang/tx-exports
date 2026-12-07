package apijson

import (
	"encoding/base64"
	"errors"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	cursorPrefix = "v1."
	maxCursorKey = 1024
)

// OrderedTree is the ascending range operation shared by avl.Tree and
// its read-only wrapper. The start key is inclusive and an empty end is unbounded.
type OrderedTree interface {
	Iterate(start, end string, cb avl.IterCbFn) bool
}

// Page encodes a bounded page after cursor. An empty cursor starts at the
// beginning. The encoder runs only for the rows included in the page.
func Page(tree OrderedTree, cursor string, limit int, encode func(string, any) (Value, error)) (string, error) {
	if tree == nil || encode == nil {
		return "", errors.New("pagination requires a tree and an encoder")
	}
	if !validLimit(limit) {
		return "", errors.New("invalid API page limit")
	}
	start := ""
	if cursor != "" {
		key, err := decodeCursor(cursor)
		if err != nil {
			return "", err
		}
		// AVL's lower bound is inclusive. Appending NUL is the smallest key
		// strictly greater than key, including when there are prefix matches.
		start = key + "\x00"
	}
	values := make([]Value, 0, limit)
	last := ""
	more := false
	var encodeErr error
	tree.Iterate(start, "", func(key string, value any) bool {
		if len(values) == limit {
			more = true
			return true
		}
		var item Value
		item, encodeErr = encode(key, value)
		if encodeErr != nil {
			return true
		}
		values = append(values, item)
		last = key
		return false
	})
	if encodeErr != nil {
		return "", encodeErr
	}
	next := ""
	if more {
		if len(last) > maxCursorKey {
			return "", errors.New("page key is too long for an API cursor")
		}
		next = cursorPrefix + base64.RawURLEncoding.EncodeToString([]byte(last))
	}
	return Envelope(Array(values...), next), nil
}

func decodeCursor(cursor string) (string, error) {
	if !strings.HasPrefix(cursor, cursorPrefix) ||
		len(cursor) > len(cursorPrefix)+base64.RawURLEncoding.EncodedLen(maxCursorKey) {
		return "", errors.New("invalid API cursor")
	}
	token := cursor[len(cursorPrefix):]
	key, err := base64.RawURLEncoding.DecodeString(token)
	if err != nil || len(key) > maxCursorKey || base64.RawURLEncoding.EncodeToString(key) != token {
		return "", errors.New("invalid API cursor")
	}
	return string(key), nil
}

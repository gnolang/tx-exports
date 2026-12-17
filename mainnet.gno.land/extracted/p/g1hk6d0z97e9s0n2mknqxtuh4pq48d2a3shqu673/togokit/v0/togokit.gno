// Package togokit holds the runtime helpers used by realms that TOGO
// generates from Anchor (Solana) IDLs: seed keys, an account store, caller
// checks, argument parsing, checked arithmetic, errors and Render helpers.
//
// The package is stateless and unaudited. It is not affiliated with Anchor.
//
// It has few files, functions and variables on purpose: the chain charges a
// storage deposit for each of them, but not for methods, constants or comments.
package togokit

import (
	"encoding/hex"
	"strconv"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/bptree/v0"
)

// Code identifies an error raised by togokit itself. Turn it into an error with
// Err or With before passing it to panic: the chain would print a bare number.
type Code int

// Codes 100 to 199 belong to togokit. Errors of an Anchor IDL start at 6000.
const (
	ErrUnauthorized    Code = 100
	ErrAccountExists   Code = 101
	ErrAccountNotFound Code = 102
	ErrInvalidAddress  Code = 103
	ErrInvalidArg      Code = 104
	ErrOverflow        Code = 105
)

// With returns an error that has this code and the given message.
func (c Code) With(msg string) *Error {
	name := "Unknown"
	switch c {
	case ErrUnauthorized:
		name = "Unauthorized"
	case ErrAccountExists:
		name = "AccountExists"
	case ErrAccountNotFound:
		name = "AccountNotFound"
	case ErrInvalidAddress:
		name = "InvalidAddress"
	case ErrInvalidArg:
		name = "InvalidArg"
	case ErrOverflow:
		name = "Overflow"
	}
	return NewError(int(c), name, msg)
}

// Err returns an error that has this code and its default message.
func (c Code) Err() *Error {
	switch c {
	case ErrUnauthorized:
		return c.With("caller is not the expected signer")
	case ErrAccountExists:
		return c.With("account already exists for these seeds")
	case ErrAccountNotFound:
		return c.With("no account for these seeds")
	case ErrInvalidAddress:
		return c.With("not a valid g1 address")
	case ErrInvalidArg:
		return c.With("malformed or out of range")
	case ErrOverflow:
		return c.With("arithmetic overflow or underflow")
	}
	return c.With("unknown error")
}

func (c Code) item(param, want string) *Error {
	return c.With(param + ": every item must be " + want)
}

// Error is a program error with a stable numeric code, such as the errors of
// an Anchor IDL.
type Error struct {
	Code int
	Name string
	Msg  string
}

// NewError returns an error with the given code, name and message.
func NewError(code int, name, msg string) *Error {
	return &Error{Code: code, Name: name, Msg: msg}
}

// Error formats the error as "<Name> (<Code>): <Msg>".
func (e *Error) Error() string {
	return e.Name + " (" + strconv.Itoa(e.Code) + "): " + e.Msg
}

// Seeds builds a store key from PDA seeds. Every part is written as
// "<byte length>:<value>", so ("ab", "c") and ("a", "bc") never collide.
//
// Integers are written in decimal, bools as true or false, addresses as bech32
// and byte slices as lowercase hex. A part of any other type panics with
// InvalidArg. The type of a part is not recorded: use the same types in the
// same order for every key of one store, as the seeds of a PDA already do.
func Seeds(parts ...any) string {
	key := ""
	for _, part := range parts {
		s := ""
		switch v := part.(type) {
		case string:
			s = v
		case []byte:
			s = hex.EncodeToString(v)
		case address:
			s = string(v)
		case bool:
			s = strconv.FormatBool(v)
		case int:
			s = strconv.FormatInt(int64(v), 10)
		case int8:
			s = strconv.FormatInt(int64(v), 10)
		case int16:
			s = strconv.FormatInt(int64(v), 10)
		case int32:
			s = strconv.FormatInt(int64(v), 10)
		case int64:
			s = strconv.FormatInt(v, 10)
		case uint:
			s = strconv.FormatUint(uint64(v), 10)
		case uint8:
			s = strconv.FormatUint(uint64(v), 10)
		case uint16:
			s = strconv.FormatUint(uint64(v), 10)
		case uint32:
			s = strconv.FormatUint(uint64(v), 10)
		case uint64:
			s = strconv.FormatUint(v, 10)
		default:
			panic(ErrInvalidArg.With("unsupported seed type"))
		}
		key += strconv.Itoa(len(s)) + ":" + s
	}
	return key
}

// Store holds the accounts of one Anchor account type, keyed by Seeds.
//
// Keep every Store in an unexported package variable and never return it:
// whoever holds a *Store can call Set and Remove on it.
//
// It wraps a B+ tree rather than an avl.Tree, because many entries share one
// stored node: adding one locks a little over half the storage deposit.
type Store struct {
	tree *bptree.BPTree
}

// storeFanout is the number of entries per tree node. Larger nodes make a long
// store slightly cheaper and the first entry of every store dearer.
const storeFanout = 16

// NewStore returns an empty store. A Store must be made with NewStore.
func NewStore() *Store {
	return &Store{tree: bptree.NewBPTreeN(storeFanout)}
}

// Has reports whether key is present.
func (s *Store) Has(key string) bool {
	return s.tree.Has(key)
}

// Get returns the value stored under key and whether it exists.
func (s *Store) Get(key string) (any, bool) {
	if !s.tree.Has(key) {
		return nil, false
	}
	return s.tree.Get(key), true
}

// MustGet returns the value stored under key, or panics with AccountNotFound.
func (s *Store) MustGet(key string) any {
	v, ok := s.Get(key)
	if !ok {
		panic(ErrAccountNotFound.Err())
	}
	return v
}

// MustNotExist panics with AccountExists when key is present. It is the
// equivalent of Anchor's init constraint.
func (s *Store) MustNotExist(key string) {
	if s.tree.Has(key) {
		panic(ErrAccountExists.Err())
	}
}

// Set stores v under key, replacing any earlier value.
func (s *Store) Set(key string, v any) {
	s.tree.Set(key, v)
}

// Remove deletes key and reports whether it was present.
func (s *Store) Remove(key string) bool {
	_, removed := s.tree.Remove(key)
	return removed
}

// Size returns the number of entries.
func (s *Store) Size() int {
	return s.tree.Size()
}

// IterateByPrefix calls fn for each entry whose key starts with prefix, in key
// order, until fn returns true. The walk is not bounded: stop it from fn when
// the number of entries is controlled by users. fn must not change the store.
func (s *Store) IterateByPrefix(prefix string, fn func(key string, v any) bool) {
	// end is the smallest key after every key that starts with prefix, or ""
	// (no upper bound) when there is none.
	end := ""
	for i := len(prefix) - 1; i >= 0; i-- {
		if prefix[i] < 0xff {
			end = prefix[:i] + string([]byte{prefix[i] + 1})
			break
		}
	}
	s.tree.Iterate(prefix, end, fn)
}

// Page calls fn for at most limit entries starting at offset, in key order,
// until fn returns true. fn must not change the store.
func (s *Store) Page(offset, limit int, fn func(key string, v any) bool) {
	if offset < 0 || limit <= 0 || offset >= s.tree.Size() {
		return
	}
	s.tree.IterateByOffset(offset, limit, fn)
}

// Caller returns the address that called the crossing function owning rlm.
// Pass the function's own cur:
//
//	caller := togokit.Caller(0, cur)
//
// For a user transaction this is the user; when another realm makes the call
// it is that realm's address, like a PDA signing through invoke_signed. The
// origin of the transaction is never consulted.
func Caller(_ int, rlm realm) address {
	if !rlm.IsCurrent() {
		panic(ErrUnauthorized.With("realm value is not the current one"))
	}
	return rlm.Previous().Address()
}

// RequireSigner panics with Unauthorized unless the caller is expected.
// account names the Anchor account being checked.
func RequireSigner(_ int, rlm realm, expected address, account string) {
	if Caller(0, rlm) != expected {
		panic(ErrUnauthorized.With("unauthorized: " + account))
	}
}

// RequireEq panics with Unauthorized and msg unless got equals want. It is the
// equivalent of Anchor's has_one constraint.
func RequireEq(got, want, msg string) {
	if got != want {
		panic(ErrUnauthorized.With(msg))
	}
}

// ParseAddress converts a bech32 g1 address, or panics with InvalidAddress.
func ParseAddress(s, param string) address {
	a := address(s)
	if !a.IsValid() {
		panic(ErrInvalidAddress.With(param + ": not a valid g1 address"))
	}
	return a
}

// ParseHex decodes a hex string without 0x prefix, or panics with InvalidArg.
func ParseHex(s, param string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(ErrInvalidArg.With(param + ": not valid hex"))
	}
	return b
}

// ParseCSVString splits a comma-separated list. An empty string is an empty
// list. Items are kept as written, so they cannot contain a comma.
func ParseCSVString(s, param string) []string {
	if s == "" {
		return nil
	}
	return strings.Split(s, ",")
}

// ParseCSVUint parses a comma-separated list of unsigned integers that each
// fit in the given number of bits, or panics with InvalidArg.
func ParseCSVUint(s, param string, bits int) []uint64 {
	var out []uint64
	for _, item := range ParseCSVString(s, param) {
		n, err := strconv.ParseUint(strings.TrimSpace(item), 10, bits)
		if err != nil {
			panic(ErrInvalidArg.item(param, "a "+strconv.Itoa(bits)+"-bit unsigned integer"))
		}
		out = append(out, n)
	}
	return out
}

// ParseCSVInt parses a comma-separated list of signed integers that each fit
// in the given number of bits, or panics with InvalidArg.
func ParseCSVInt(s, param string, bits int) []int64 {
	var out []int64
	for _, item := range ParseCSVString(s, param) {
		n, err := strconv.ParseInt(strings.TrimSpace(item), 10, bits)
		if err != nil {
			panic(ErrInvalidArg.item(param, "a "+strconv.Itoa(bits)+"-bit integer"))
		}
		out = append(out, n)
	}
	return out
}

// ParseCSVBool parses a comma-separated list of true and false.
func ParseCSVBool(s, param string) []bool {
	var out []bool
	for _, item := range ParseCSVString(s, param) {
		switch strings.TrimSpace(item) {
		case "true":
			out = append(out, true)
		case "false":
			out = append(out, false)
		default:
			panic(ErrInvalidArg.item(param, "true or false"))
		}
	}
	return out
}

// ParseCSVAddress parses a comma-separated list of g1 addresses.
func ParseCSVAddress(s, param string) []address {
	var out []address
	for _, item := range ParseCSVString(s, param) {
		out = append(out, ParseAddress(strings.TrimSpace(item), param))
	}
	return out
}

// RequireMaxLen panics with InvalidArg when s has more than max characters.
func RequireMaxLen(s string, max int, param string) {
	if utf8.RuneCountInString(s) > max {
		panic(ErrInvalidArg.With(param + ": longer than " + strconv.Itoa(max) + " characters"))
	}
}

// AddU64 returns a + b, or panics with Overflow.
func AddU64(a, b uint64) uint64 {
	if a+b < a {
		panic(ErrOverflow.Err())
	}
	return a + b
}

// SubU64 returns a - b, or panics with Overflow when b is larger than a.
func SubU64(a, b uint64) uint64 {
	if b > a {
		panic(ErrOverflow.Err())
	}
	return a - b
}

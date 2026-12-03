// Package claimable defines the shape of "something an address can collect"
// and the interface an app implements to report it.
//
// An app (or an adapter written for it) implements Source and registers it
// with the hub realm. The hub then lists every approved source's items on an
// address's page, each with a link that opens the collect transaction on the
// app's own realm. The hub never moves funds.
package claimable

import (
	"errors"
	"strconv"
	"strings"
)

const (
	MaxLabelLen  = 120
	MaxAssetLen  = 160
	MaxSymbolLen = 16
	MaxPathLen   = 400
	MaxDecimals  = 18
	MaxHints     = 64
	MaxHintLen   = 64
)

var (
	ErrEmptyLabel     = errors.New("claimable: empty label")
	ErrLabelTooLong   = errors.New("claimable: label too long")
	ErrEmptyAsset     = errors.New("claimable: empty asset")
	ErrAssetTooLong   = errors.New("claimable: asset too long")
	ErrSymbolTooLong  = errors.New("claimable: symbol too long")
	ErrNegativeAmount = errors.New("claimable: negative amount")
	ErrBadDecimals    = errors.New("claimable: decimals out of range")
	ErrBadActionPath  = errors.New("claimable: action path must be a gno.land path starting with /r/")
)

// Item is one amount an address can collect right now.
type Item struct {
	// Label says what the amount is, e.g. "LP fees, position #1366".
	Label string
	// Asset identifies the coin or token: "ugnot" for native GNOT, or a
	// grc20reg key such as "gno.land/r/gnoswap/gns.GNS".
	Asset string
	// Symbol is the display symbol, e.g. "GNS".
	Symbol string
	// Amount is in the asset's base units.
	Amount int64
	// Decimals converts base units to display units.
	Decimals int
	// ActionPath is a gnoweb path, relative to the chain domain, that opens
	// the collect transaction on the app's own realm, for example
	// "/r/gnoswap/position$help&func=CollectFee&positionId=1366".
	// It must start with "/r/" so a source cannot point users off-chain.
	ActionPath string
}

// Validate reports the first problem with the item, or nil.
func (it Item) Validate() error {
	if strings.TrimSpace(it.Label) == "" {
		return ErrEmptyLabel
	}
	if len(it.Label) > MaxLabelLen {
		return ErrLabelTooLong
	}
	if it.Asset == "" {
		return ErrEmptyAsset
	}
	if len(it.Asset) > MaxAssetLen {
		return ErrAssetTooLong
	}
	if len(it.Symbol) > MaxSymbolLen {
		return ErrSymbolTooLong
	}
	if it.Amount < 0 {
		return ErrNegativeAmount
	}
	if it.Decimals < 0 || it.Decimals > MaxDecimals {
		return ErrBadDecimals
	}
	if !ValidActionPath(it.ActionPath) {
		return ErrBadActionPath
	}
	return nil
}

// ValidActionPath reports whether p is a safe on-chain gnoweb path:
// it starts with "/r/", stays short, and contains no characters that could
// break out of a markdown link or form a scheme ("//", "\\", spaces, parens,
// brackets, quotes, angle brackets).
func ValidActionPath(p string) bool {
	if len(p) < 4 || len(p) > MaxPathLen {
		return false
	}
	if !strings.HasPrefix(p, "/r/") || strings.Contains(p, "//") {
		return false
	}
	for _, c := range p {
		switch {
		case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9':
		case strings.ContainsRune("/_-.:$&=%+,~", c):
		default:
			return false
		}
	}
	return true
}

// Source reports what an address can collect from one app.
//
// Pending must be read-only and cheap: the hub calls it while rendering a
// page, inside a query with a bounded gas budget. hints carries optional
// identifiers the caller already knows (for example GnoSwap position IDs
// found by an off-chain indexer); sources that can enumerate on their own
// may ignore it.
type Source interface {
	// Name is the human-readable app name, e.g. "GnoSwap".
	Name() string
	// Pending lists the non-zero amounts owner can collect now.
	Pending(owner address, hints []string) []Item
}

// FormatAmount renders base units as a decimal string without trailing
// zeros, e.g. FormatAmount(12504228, 6) == "12.504228" and
// FormatAmount(1500000, 6) == "1.5".
func FormatAmount(amount int64, decimals int) string {
	neg := amount < 0
	s := strconv.FormatInt(amount, 10)
	if neg {
		s = s[1:]
	}
	if decimals > 0 {
		for len(s) <= decimals {
			s = "0" + s
		}
		whole := s[:len(s)-decimals]
		frac := strings.TrimRight(s[len(s)-decimals:], "0")
		s = whole
		if frac != "" {
			s += "." + frac
		}
	}
	if neg {
		s = "-" + s
	}
	return s
}

// ParseHints splits a comma-separated hint list, dropping empty entries and
// anything over the length and count limits.
func ParseHints(raw string) []string {
	if raw == "" {
		return nil
	}
	out := []string{}
	for _, h := range strings.Split(raw, ",") {
		h = strings.TrimSpace(h)
		if h == "" || len(h) > MaxHintLen {
			continue
		}
		out = append(out, h)
		if len(out) == MaxHints {
			break
		}
	}
	return out
}

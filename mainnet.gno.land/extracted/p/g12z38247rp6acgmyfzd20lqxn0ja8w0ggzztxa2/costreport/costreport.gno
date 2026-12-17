// Package costreport defines the on-chain wire format for a published cost
// report: stateless types, parsing and validation.
//
// The local workspace resolves this package from gno/r/budgetboard; deployment
// rewrites the module path to the deployer namespace (ROADMAP 2.5).
package costreport

import (
	"errors"
	"strconv"
	"strings"
)

// MaxFunctions bounds every stored entry. All loops over an entry are limited
// by this value.
//
// It stays at 64 because the chain can pay for it: measured with RealmBudget on
// 2026-12-06 (ROADMAP 2.7), a full entry costs about 52,700,000 gas, 1.8% of
// the 3,000,000,000 a block allows on onyx-1, and a real 64 function publish
// landed on a local gnodev with -gas-wanted 64000000. A cap of 16 was tried and
// rejected (D18) because it made the tool refuse entries the deployed realm
// already accepts.
const MaxFunctions = 64

// MaxRealmPath is the realm path limit in bytes.
const MaxRealmPath = 200

// MaxFuncName is the function name limit in bytes.
const MaxFuncName = 64

// FuncCost is one measured call. Max of 0 means the call was unbudgeted.
// Status is one of pass, over, unbudgeted, failed.
type FuncCost struct {
	Name   string
	Gas    int64
	Max    int64
	Status string
}

// Summary is the summary stored on chain. The full report never goes on chain
// (D3); the hash points at it.
type Summary struct {
	Realm       string
	Publisher   address
	ToolVersion string
	Source      string
	Funcs       []FuncCost
	LintErrors  int
	LintWarns   int
	ReportHash  string
	Height      int64
}

// ParseFuncs decodes the wire form
// "Name:gas:max:status;Name:gas:max:status" (D6).
//
// It checks syntax only; Validate checks the limits.
func ParseFuncs(raw string) ([]FuncCost, error) {
	if raw == "" {
		return nil, nil
	}
	parts := strings.Split(raw, ";")
	if len(parts) > MaxFunctions {
		return nil, errors.New("ParseFuncs: " + strconv.Itoa(len(parts)) +
			" functions, limit " + strconv.Itoa(MaxFunctions))
	}
	funcs := make([]FuncCost, 0, len(parts))
	for i := 0; i < len(parts); i++ {
		fields := strings.Split(parts[i], ":")
		if len(fields) != 4 {
			return nil, errors.New("ParseFuncs: function " + strconv.Itoa(i) +
				" has " + strconv.Itoa(len(fields)) + " fields, want 4")
		}
		gas, err := strconv.ParseInt(fields[1], 10, 64)
		if err != nil {
			return nil, errors.New("ParseFuncs: function " + strconv.Itoa(i) +
				" gas: " + err.Error())
		}
		max, err := strconv.ParseInt(fields[2], 10, 64)
		if err != nil {
			return nil, errors.New("ParseFuncs: function " + strconv.Itoa(i) +
				" max: " + err.Error())
		}
		funcs = append(funcs, FuncCost{
			Name:   fields[0],
			Gas:    gas,
			Max:    max,
			Status: fields[3],
		})
	}
	return funcs, nil
}

// Validate enforces the realm limits in ARCHITECTURE section 6.
func Validate(s Summary) bool {
	if !strings.HasPrefix(s.Realm, "gno.land/r/") || len(s.Realm) > MaxRealmPath {
		return false
	}
	if len(s.Funcs) > MaxFunctions {
		return false
	}
	for i := 0; i < len(s.Funcs); i++ {
		f := s.Funcs[i]
		if !validName(f.Name) || f.Gas < 0 || f.Max < 0 || !validStatus(f.Status) {
			return false
		}
	}
	return validHash(s.ReportHash)
}

// Escape makes user-supplied text safe for Render.
func Escape(text string) string {
	var b strings.Builder
	for _, r := range text {
		switch r {
		case '&':
			b.WriteString("&amp;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '"':
			b.WriteString("&#34;")
		case '\'':
			b.WriteString("&#39;")
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

func validName(name string) bool {
	if len(name) == 0 || len(name) > MaxFuncName {
		return false
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_' {
			continue
		}
		return false
	}
	return true
}

func validStatus(status string) bool {
	return status == "pass" || status == "over" || status == "unbudgeted" || status == "failed"
}

func validHash(hash string) bool {
	if !strings.HasPrefix(hash, "sha256:") || len(hash) != len("sha256:")+64 {
		return false
	}
	for i := len("sha256:"); i < len(hash); i++ {
		c := hash[i]
		if c >= '0' && c <= '9' || c >= 'a' && c <= 'f' {
			continue
		}
		return false
	}
	return true
}

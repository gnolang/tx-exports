package xrealm

import (
	"encoding/hex"
	"crypto/sha256"
	"strconv"
)

type RealmPath string

type CapabilityID string

type Hash string

type CompositionID string

type Mode int

const (
	ModeRead Mode = iota
	ModeWrite
)

func (mode Mode) String() string {
	switch mode {
	case ModeRead:
		return "read"
	case ModeWrite:
		return "write"
	default:
		return "invalid"
	}
}

func (mode Mode) Valid() bool {
	return mode == ModeRead || mode == ModeWrite
}

func (mode Mode) Covers(required Mode) bool {
	if !mode.Valid() || !required.Valid() {
		return false
	}
	if required == ModeRead {
		return true
	}
	return mode == ModeWrite
}

type Version struct {
	Major int
	Minor int
	Patch int
}

func (version Version) String() string {
	return strconv.Itoa(version.Major) + "." + strconv.Itoa(version.Minor) + "." + strconv.Itoa(version.Patch)
}

func (version Version) IsZero() bool {
	return version.Major == 0 && version.Minor == 0 && version.Patch == 0
}

func (version Version) Valid() bool {
	return version.Major >= 0 && version.Minor >= 0 && version.Patch >= 0
}

func (version Version) Compare(other Version) int {
	if version.Major != other.Major {
		return sign(version.Major - other.Major)
	}
	if version.Minor != other.Minor {
		return sign(version.Minor - other.Minor)
	}
	return sign(version.Patch - other.Patch)
}

func (version Version) Satisfies(minimum Version) bool {
	if minimum.Major == 0 {
		if version.Major != 0 || version.Minor != minimum.Minor {
			return false
		}
		return version.Patch >= minimum.Patch
	}
	if version.Major != minimum.Major {
		return false
	}
	if version.Minor != minimum.Minor {
		return version.Minor > minimum.Minor
	}
	return version.Patch >= minimum.Patch
}

type Capability struct {
	Name CapabilityID
	Mode Mode
}

type Requirement struct {
	Name       CapabilityID
	Mode       Mode
	MinVersion Version
}

type Manifest struct {
	Realm    RealmPath
	Version  Version
	Provides []Capability
	Requires []Requirement
	Hash     Hash
}

type Metric struct {
	Key   string
	Value int64
}

type Snapshot struct {
	Version Version
	Metrics []Metric
}

type Delta struct {
	Key   string
	Value int64
}

type Step struct {
	Provider   RealmPath
	Capability CapabilityID
	Version    Version
	Status     Status
	Failure    FailureCode
	Before     Hash
	After      Hash
	Expected   []Delta
	Verified   bool
}

type Receipt struct {
	ID       CompositionID
	Composer RealmPath
	Origin   string
	Steps    []Step
	Result   Outcome
}

type Deprecation struct {
	Realm   RealmPath
	Version Version
	Reason  string
}

func sign(value int) int {
	if value < 0 {
		return -1
	}
	if value > 0 {
		return 1
	}
	return 0
}

func hashText(text string) Hash {
	sum := sha256.Sum256([]byte(text))
	return Hash(hex.EncodeToString(sum[:]))
}

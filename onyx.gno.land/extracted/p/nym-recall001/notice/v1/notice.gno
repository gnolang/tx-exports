// Package notice holds the vocabulary of a recall: how bad a notice is, what
// it says, and whether a caller's policy lets it proceed.
//
// It is a pure package with no state. The registry that stores notices is
// gno.land/r/nym-recall001/recall/v1.
package notice

import "errors"

// Level says what a publisher tells the users of a package.
type Level int

const (
	Active     Level = iota // no warning in force
	Deprecated              // still works; new code should use the successor
	Recalled                // must not be relied on
)

// String returns the lower-case name of the level.
func (l Level) String() string {
	switch l {
	case Active:
		return "active"
	case Deprecated:
		return "deprecated"
	case Recalled:
		return "recalled"
	}
	return "unknown"
}

// Status is the standing of one package path. The zero Revision means its
// publisher has never issued a notice.
type Status struct {
	Path      string
	Level     Level
	Reason    string
	Successor string // replacement path, or empty
	Revision  int    // 1 for the first notice on a path
	IssuedBy  address
	Height    int64
	Time      int64 // unix seconds
}

// Policy is the strictest level a caller is willing to run with.
type Policy int

const (
	StopOnRecalled   Policy = iota // proceed with active and deprecated code
	StopOnDeprecated               // proceed with active code only
)

// Check returns an error that explains the notice if the policy forbids
// proceeding. A level this version does not know is always refused.
func (p Policy) Check(s Status) error {
	switch s.Level {
	case Active:
		return nil
	case Deprecated:
		if p == StopOnRecalled {
			return nil
		}
	}
	msg := s.Path + " is " + s.Level.String()
	if s.Reason != "" {
		msg += ": " + s.Reason
	}
	if s.Successor != "" {
		msg += " (use " + s.Successor + ")"
	}
	return errors.New(msg)
}

package gage

import (
	"errors"
	"strings"
)

// CheckFn checks a property for one input. It returns nil when the property
// holds, or an error that describes the violation.
//
// Convention: an input the claim cannot decode is NOT a counterexample.
// Return nil for it, otherwise anyone can break the claim with garbage.
type CheckFn func(input string) error

// Meta describes a claim in words. The registry copies it at registration and
// it never changes afterwards.
type Meta struct {
	Title       string // short and human
	Property    string // the property in plain English
	WhatBreaks  string // the author's description of a counterexample
	Target      string // import path of the code under test
	InputFormat string // how inputs are encoded, e.g. "comma-separated ints"
}

// Limits for Meta fields, in bytes.
const (
	MaxTitle       = 80
	MaxProperty    = 600
	MaxWhatBreaks  = 600
	MaxTarget      = 200
	MaxInputFormat = 200
	// MaxInput is the largest input the registry will pass to a check.
	MaxInput = 4096
)

// Validate reports the first problem with m, or nil.
func (m Meta) Validate() error {
	switch {
	case strings.TrimSpace(m.Title) == "":
		return errors.New("meta: Title is required")
	case len(m.Title) > MaxTitle:
		return errors.New("meta: Title is too long")
	case strings.TrimSpace(m.Property) == "":
		return errors.New("meta: Property is required")
	case len(m.Property) > MaxProperty:
		return errors.New("meta: Property is too long")
	case strings.TrimSpace(m.WhatBreaks) == "":
		return errors.New("meta: WhatBreaks is required: say what a counterexample looks like")
	case len(m.WhatBreaks) > MaxWhatBreaks:
		return errors.New("meta: WhatBreaks is too long")
	case strings.TrimSpace(m.Target) == "":
		return errors.New("meta: Target is required")
	case len(m.Target) > MaxTarget:
		return errors.New("meta: Target is too long")
	case len(m.InputFormat) > MaxInputFormat:
		return errors.New("meta: InputFormat is too long")
	}
	return nil
}

// Option changes how a claim treats panics.
type Option int

const (
	// PanicsBreak is the default: a panic during the check is a break,
	// as in Go fuzzing where a panic is a failure.
	PanicsBreak Option = iota
	// PanicsPass opts out: a panic during the check counts as "holds".
	// Use it only when the code under test is documented to panic on some
	// inputs. The registry and every UI show this flag next to the claim.
	PanicsPass
)

// Result is the outcome of running a claim on one input.
type Result struct {
	Broken   bool   // true when the input is a counterexample
	Panicked bool   // true when the check panicked
	Reason   string // the violation, or the panic message
}

// Claim is a guarded check plus its description.
//
// The only way to build a usable Claim is NewClaim, which wraps the check in
// a closure created in the claim realm. The Gno VM runs a closure with the
// authority of the realm that created it, so the guard and the check run
// together inside the claim realm and the guard can recover a panic from the
// check. The registry keeps its own copy of the Claim value, so nothing the
// claim realm does later can swap the function.
//
// Two kinds of failure are NOT turned into breaks, because the VM aborts the
// whole transaction instead: running out of gas, and a panic raised inside
// another realm that the check calls into.
type Claim struct {
	run        func(input string) Result
	meta       Meta
	panicsPass bool
}

// NewClaim guards fn and attaches meta. It panics on a nil fn or invalid
// meta, which fails the claim realm's deployment early.
func NewClaim(fn CheckFn, meta Meta, opts ...Option) Claim {
	if fn == nil {
		panic("gage: nil check function")
	}
	if err := meta.Validate(); err != nil {
		panic("gage: " + err.Error())
	}
	panicsPass := false
	for _, o := range opts {
		if o == PanicsPass {
			panicsPass = true
		}
	}
	return Claim{
		run:        guard(fn, panicsPass),
		meta:       meta,
		panicsPass: panicsPass,
	}
}

// guard returns the closure that runs fn and converts a panic to a Result.
func guard(fn CheckFn, panicsPass bool) func(string) Result {
	return func(input string) (res Result) {
		defer func() {
			r := recover()
			if r == nil {
				return
			}
			res = Result{
				Broken:   !panicsPass,
				Panicked: true,
				Reason:   "panic: " + panicString(r),
			}
		}()
		if err := fn(input); err != nil {
			return Result{Broken: true, Reason: clip(err.Error(), 300)}
		}
		return Result{}
	}
}

func panicString(r any) string {
	switch v := r.(type) {
	case string:
		return clip(v, 300)
	case error:
		return clip(v.Error(), 300)
	}
	return "(non-string panic value)"
}

func clip(s string, n int) string {
	if len(s) > n {
		return s[:n] + "…"
	}
	return s
}

// Valid reports whether c was built with NewClaim.
func (c Claim) Valid() bool { return c.run != nil }

// Meta returns the claim's description.
func (c Claim) Meta() Meta { return c.meta }

// PanicsPass reports whether the claim opted out of panics-count-as-breaks.
func (c Claim) PanicsPass() bool { return c.panicsPass }

// Check runs the claim on input.
func (c Claim) Check(input string) Result {
	if c.run == nil {
		return Result{Broken: false, Reason: "invalid claim"}
	}
	if len(input) > MaxInput {
		return Result{Broken: false, Reason: "input too large"}
	}
	return c.run(input)
}

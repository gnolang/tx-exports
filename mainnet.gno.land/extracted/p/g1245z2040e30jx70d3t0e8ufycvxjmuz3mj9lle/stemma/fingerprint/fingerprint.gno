// Package fingerprint computes a canonical identity for a Gno package's
// source, so that two packages can be compared by anyone, on any machine.
//
// Package source on gno.land is public and immutable, so a fingerprint never
// changes once a package is deployed. Two packages with the same fingerprint
// are the same program under different paths (a copy or a rename). Two with
// different fingerprints differ in at least one counted line.
//
// This file is valid Go as well as Gno: the Stemma CLI compiles the same
// source, so the on-chain and off-chain algorithms cannot drift apart.
package fingerprint

import (
	"crypto/sha256"
	"encoding/hex"
	"sort"
	"strings"
)

// Prefix marks the algorithm version inside every fingerprint string.
const Prefix = "sf1:"

// SelfToken replaces every occurrence of the package's own path.
const SelfToken = "$SELF"

// PkgToken replaces the package clause name.
const PkgToken = "$PKG"

// File is one source file of a package.
type File struct {
	Name string
	Body string
}

// Counts reports whether a file is part of the program: .gno sources other
// than tests and filetests. gnomod.toml is left out because it only names
// the module path, which always differs between a parent and its fork.
func Counts(name string) bool {
	if !strings.HasSuffix(name, ".gno") {
		return false
	}
	if strings.HasSuffix(name, "_test.gno") || strings.HasSuffix(name, "_filetest.gno") {
		return false
	}
	return true
}

// Normalize returns the canonical text of one file: LF line endings,
// trailing spaces and tabs removed from each line, trailing blank lines
// dropped, the package's own path replaced by $SELF and the first package
// clause replaced by "package $PKG".
func Normalize(body, selfPath string) string {
	body = strings.ReplaceAll(body, "\r\n", "\n")
	body = strings.ReplaceAll(body, "\r", "\n")
	if selfPath != "" {
		body = strings.ReplaceAll(body, selfPath, SelfToken)
	}
	lines := strings.Split(body, "\n")
	renamed := false
	for i, line := range lines {
		line = strings.TrimRight(line, " \t")
		if !renamed && strings.HasPrefix(line, "package ") {
			line = "package " + PkgToken
			renamed = true
		}
		lines[i] = line
	}
	for len(lines) > 0 && lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	return strings.Join(lines, "\n")
}

// Fingerprint hashes the counted files of a package in name order.
// Each file contributes its name, a NUL, its normalized text and a NUL.
// File names are kept as written because a rename of a file is a change.
func Fingerprint(files []File, selfPath string) string {
	names := []string{}
	bodies := map[string]string{}
	for _, f := range files {
		if !Counts(f.Name) {
			continue
		}
		names = append(names, f.Name)
		bodies[f.Name] = Normalize(f.Body, selfPath)
	}
	sort.Strings(names)
	var b strings.Builder
	for _, n := range names {
		b.WriteString(n)
		b.WriteString("\x00")
		b.WriteString(bodies[n])
		b.WriteString("\x00")
	}
	sum := sha256.Sum256([]byte(b.String()))
	return Prefix + hex.EncodeToString(sum[:])
}

// Valid reports whether s has the shape of a fingerprint.
func Valid(s string) bool {
	if !strings.HasPrefix(s, Prefix) {
		return false
	}
	h := s[len(Prefix):]
	if len(h) != 64 {
		return false
	}
	for _, c := range h {
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

// Short returns the first 12 hex characters, for display.
func Short(fp string) string {
	if !Valid(fp) {
		return fp
	}
	return fp[len(Prefix) : len(Prefix)+12]
}

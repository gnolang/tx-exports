// Package preflight stores self-reported pre-deploy check results.
package preflight

import (
	"strconv"
	"strings"
)

type Report struct {
	Author   string
	PkgPath  string
	Hash     string
	Errors   int
	Warnings int
}

var reports []Report

// Publish records a report and returns its id.
func Publish(cur realm, pkgPath, hash string, errors, warnings int) int {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	if !strings.HasPrefix(pkgPath, "gno.land/") || len(pkgPath) > 200 || !only(pkgPath, "abcdefghijklmnopqrstuvwxyz0123456789_./") {
		panic("invalid package path")
	}
	if len(hash) != 64 || !only(hash, "0123456789abcdef") {
		panic("invalid hash")
	}
	if errors < 0 || warnings < 0 {
		panic("invalid counts")
	}
	reports = append(reports, Report{cur.Previous().Address().String(), pkgPath, hash, errors, warnings})
	return len(reports) - 1
}

func only(s, allowed string) bool {
	for _, c := range s {
		if !strings.ContainsRune(allowed, c) {
			return false
		}
	}
	return true
}

// Render shows the latest reports, or one report by id.
func Render(path string) string {
	out := "# Preflight reports\n\nSelf-reported by each publisher. Not a security audit.\n\n"
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || id < 0 || id >= len(reports) {
			return out + "Report not found."
		}
		r := reports[id]
		return out + "- Package: `" + r.PkgPath + "`\n- Source hash: `" + r.Hash + "`\n- Publisher: `" + r.Author +
			"`\n- Errors: " + strconv.Itoa(r.Errors) + "\n- Warnings: " + strconv.Itoa(r.Warnings) + "\n"
	}
	for i := len(reports) - 1; i >= 0 && i >= len(reports)-20; i-- {
		r := reports[i]
		out += "- Report " + strconv.Itoa(i) + ": `" + r.PkgPath + "` (" + strconv.Itoa(r.Errors) + " errors)\n"
	}
	return out
}

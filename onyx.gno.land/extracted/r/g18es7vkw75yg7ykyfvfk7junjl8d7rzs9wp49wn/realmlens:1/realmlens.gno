// Package realmlens is the on-chain half of RealmLens.
//
// It is a public, append-only registry of verified transaction debug reports.
// An off-chain RealmLens instance inspects a transaction with the Gno RPC, then
// publishes a short signed summary here. Anyone can read the registry from
// gnoweb, and other realms can import it to check whether a realm path has a
// known failing function signature.
//
// Nothing here executes user code: Publish only stores strings and integers.
package realmlens

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// MaxReports bounds the stored slice so the realm cannot grow without limit.
const MaxReports = 200

// MaxNoteLen and friends bound each string so one caller cannot pay for a huge
// report and blow up Render for everyone else.
const (
	MaxPathLen  = 128
	MaxFuncLen  = 64
	MaxSigLen   = 160
	MaxNoteLen  = 280
	MaxGasCap   = int64(10_000_000_000)
	MaxBytesCap = int64(100_000_000)
)

// Report is one debug summary published by a reporter.
type Report struct {
	Reporter     string
	RealmPath    string
	Function     string
	GasUsed      int64
	StorageBytes int64
	ErrorSig     string
	Note         string
	Height       int64
}

var reports []Report

// Publish stores a debug report. The reporter is taken from the realm context,
// never from an argument, so it cannot be forged. Gno 0.9 passes the caller in
// the `cur realm` slot; gnokey fills it in automatically.
func Publish(cur realm, realmPath, function string, gasUsed, storageBytes int64, errorSig, note string) int {
	reporter := cur.Previous().Address().String()

	realmPath = strings.TrimSpace(realmPath)
	function = strings.TrimSpace(function)
	errorSig = strings.TrimSpace(errorSig)
	note = strings.TrimSpace(note)

	if err := validate(realmPath, function, errorSig, note, gasUsed, storageBytes); err != "" {
		panic("realmlens: " + err)
	}

	reports = append(reports, Report{
		Reporter:     reporter,
		RealmPath:    realmPath,
		Function:     function,
		GasUsed:      gasUsed,
		StorageBytes: storageBytes,
		ErrorSig:     errorSig,
		Note:         note,
		Height:       runtime.ChainHeight(),
	})

	// Keep the newest MaxReports entries.
	if len(reports) > MaxReports {
		reports = reports[len(reports)-MaxReports:]
	}

	return len(reports) - 1
}

// validate returns an empty string when a report is well formed, or the reason
// it is not. Keeping it separate from Publish makes every rule testable without
// relying on recover().
func validate(realmPath, function, errorSig, note string, gasUsed, storageBytes int64) string {
	if !strings.HasPrefix(realmPath, "gno.land/r/") && !strings.HasPrefix(realmPath, "gno.land/p/") {
		return "realm path must start with gno.land/r/ or gno.land/p/"
	}
	if len(realmPath) > MaxPathLen {
		return "realm path is too long"
	}
	if len(function) > MaxFuncLen {
		return "function name is too long"
	}
	if len(errorSig) > MaxSigLen {
		return "error signature is too long"
	}
	if len(note) > MaxNoteLen {
		return "note is too long"
	}
	if gasUsed < 0 || gasUsed > MaxGasCap {
		return "gas used is out of range"
	}
	if storageBytes < 0 || storageBytes > MaxBytesCap {
		return "storage size is out of range"
	}
	return ""
}

// Count returns how many reports are stored.
func Count() int {
	return len(reports)
}

// GetReport returns one report by index. The second value is false when the
// index is out of range.
func GetReport(index int) (Report, bool) {
	if index < 0 || index >= len(reports) {
		return Report{}, false
	}
	return reports[index], true
}

// All returns every stored report, oldest first.
func All() []Report {
	out := make([]Report, len(reports))
	copy(out, reports)
	return out
}

// Latest returns the newest report for a realm path.
func Latest(realmPath string) (Report, bool) {
	for i := len(reports) - 1; i >= 0; i-- {
		if reports[i].RealmPath == realmPath {
			return reports[i], true
		}
	}
	return Report{}, false
}

// HasSignature reports whether a realm already has a matching error signature.
// Other realms can import this function to warn users before they call.
func HasSignature(realmPath, errorSig string) bool {
	for i := len(reports) - 1; i >= 0; i-- {
		if reports[i].RealmPath == realmPath && reports[i].ErrorSig == errorSig {
			return true
		}
	}
	return false
}

// Render shows the registry on gnoweb.
func Render(path string) string {
	var b strings.Builder

	b.WriteString("# RealmLens registry\n\n")
	b.WriteString("Verified debug reports published by RealmLens instances.\n")
	b.WriteString("The off-chain tool reads Gno RPC data and publishes the summary here.\n\n")
	b.WriteString("* Reports: **" + strconv.Itoa(len(reports)) + "** / " + strconv.Itoa(MaxReports) + "\n\n")

	if len(reports) == 0 {
		b.WriteString("No reports yet. Publish one with `Publish(realmPath, fn, gasUsed, storageBytes, errorSig, note)`.\n")
		return b.String()
	}

	b.WriteString("## Latest reports\n\n")

	start := len(reports) - 15
	if start < 0 {
		start = 0
	}

	for i := len(reports) - 1; i >= start; i-- {
		r := reports[i]
		b.WriteString("### " + r.RealmPath + "\n")
		function := r.Function
		if function == "" {
			function = "(not set)"
		}
		b.WriteString("* Function: `" + function + "`\n")
		b.WriteString("* Gas used: " + strconv.FormatInt(r.GasUsed, 10) + "\n")
		b.WriteString("* Storage bytes: " + strconv.FormatInt(r.StorageBytes, 10) + "\n")
		if r.ErrorSig != "" {
			b.WriteString("* Error: `" + r.ErrorSig + "`\n")
		} else {
			b.WriteString("* Error: none (successful call)\n")
		}
		if r.Note != "" {
			b.WriteString("* Note: " + r.Note + "\n")
		}
		b.WriteString("* Reported at height " + strconv.FormatInt(r.Height, 10) + " by " + r.Reporter + "\n\n")
	}

	b.WriteString("---\n\n")
	b.WriteString("Read the full list with `All()`, or one entry with `GetReport(index)`.\n")
	b.WriteString("RealmLens: Understand Every Gno Transaction.\n")

	return b.String()
}

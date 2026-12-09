// Package gatepkg is a TEST ONLY package for the day-1 gate (T-04, T-05):
// it proves a realm can import a package deployed under the same address
// namespace, and that a JSON string survives vm/qeval intact.
package gatepkg

import "strconv"

// JSONEnvelope wraps a raw JSON value as {"height":h,"data":<data>}, the
// envelope every Antibody JSON getter uses (SRS 11.4).
func JSONEnvelope(height int64, data string) string {
	return `{"height":` + strconv.FormatInt(height, 10) + `,"data":` + data + `}`
}

// Quote returns s as a JSON string literal.
func Quote(s string) string { return strconv.Quote(s) }

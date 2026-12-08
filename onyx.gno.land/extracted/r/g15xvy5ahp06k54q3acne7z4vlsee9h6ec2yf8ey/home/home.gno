// Package home was deployed from a web page through the Adena wallet,
// as a Noren feasibility test. It holds no state and ignores its input.
package home

// Render shows a fixed page; the path is not used.
func Render(_ string) string {
	return "## Noren\n\nDeployed from a web page through Adena."
}

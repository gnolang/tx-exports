// Package privspike checks that a private realm can be redeployed at the same
// path by its creator. Version 1.
package privspike

// Render reports which version of the code is live.
func Render(_ string) string {
	return "version 1"
}

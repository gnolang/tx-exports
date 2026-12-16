// PKGPATH: gno.land/r/test/gascard
package gascard

import shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"

// Gas of one Render("agent-card") on an empty registry.
func main() {
	_ = shingle.Render("agent-card")
}

// Gas:
// 330720

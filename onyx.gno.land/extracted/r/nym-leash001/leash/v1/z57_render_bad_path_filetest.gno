// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	leash "gno.land/r/nym-leash001/leash/v1"
)

func main() {
	for _, path := range []string{"owner/xyz", "agent/", "foo/bar", "owner/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh/x", "agent/`[x](https://evil)`"} {
		println(leash.Render(path))
	}
}

// Output:
// # Not found
//
// Pages: [home](/r/nym-leash001/leash/v1), `:owner/<address>`, `:agent/<address>`.
//
// # Not found
//
// Pages: [home](/r/nym-leash001/leash/v1), `:owner/<address>`, `:agent/<address>`.
//
// # Not found
//
// Pages: [home](/r/nym-leash001/leash/v1), `:owner/<address>`, `:agent/<address>`.
//
// # Not found
//
// Pages: [home](/r/nym-leash001/leash/v1), `:owner/<address>`, `:agent/<address>`.
//
// # Not found
//
// Pages: [home](/r/nym-leash001/leash/v1), `:owner/<address>`, `:agent/<address>`.
//

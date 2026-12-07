package attest

// Same import set as the real realm, trivial body: this exists to tell whether
// an import is what the approver oracle refuses, or something else is.
import (
	"chain/runtime"
	"crypto/sha256"
	"strconv"
	"strings"
)

func Sum(s string) string {
	b := sha256.Sum256([]byte(strings.TrimSpace(s)))
	return strconv.Itoa(len(b))
}

func Height() int64 { return runtime.ChainHeight() }

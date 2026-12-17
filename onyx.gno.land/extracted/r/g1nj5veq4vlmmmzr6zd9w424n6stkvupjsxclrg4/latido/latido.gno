package latido

import "chain/runtime/unsafe"

// AddPackage supplies the creator as origin during initialization only.
// Never use transaction origin to authorize later calls.
var admin = unsafe.OriginCaller()
var oracleKey []byte
var challenges = make(map[string]Challenge)
var challengeIndex = make(map[int]string)

type Challenge struct {
	ID        string
	Name      string
	Active    bool
	Expires   int64
	CreatedAt int64
}

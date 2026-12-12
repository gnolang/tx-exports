package marginact_hosted_172839

import (
	"chain"
	"strconv"

	"gno.land/r/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/colophon"
)

// Set the package path and the two canonical IDs before deploying.
const (
	targetPath   = "gno.land/r/g1r6cjvh7dz4cj7csym3a3h9anxlendr2qg95ag3/marginact_hosted_172839"
	governorPath = "gno.land/r/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/colophon"
	charterID    = int64(5)
	specID       = int64(7)
	parameter    = "MaxBatchSize"
)

var (
	maxBatchSize = int64(10)
	registered   bool
	target       = &batchLimitAdapter{}
)

type batchLimitAdapter struct{}

func (a *batchLimitAdapter) TargetPkgPath() string { return targetPath }

func (a *batchLimitAdapter) GetGovernedParam(key string) (string, bool) {
	return GetGovernedParam(key)
}

// MaxBatchSize is the value the integrating realm reads when enforcing its batch limit.
func MaxBatchSize() int64 { return maxBatchSize }

func GetGovernedParam(key string) (string, bool) {
	if key != parameter {
		return "", false
	}
	return strconv.FormatInt(maxBatchSize, 10), true
}

// RegisterWithMarginact installs the adapter and binds its single directive in
// the same transaction. The pair is fixed by the realm's deployed source.
func RegisterWithMarginact(cur realm) {
	if charterID <= 0 || specID <= 0 {
		panic("marginact parameter: configure the charter and specification IDs")
	}
	if registered {
		return
	}
	colophon.RegisterTarget(cross(cur), target)
	colophon.BindTargetParameter(cross(cur), parameter, charterID, specID)
	registered = true
}

func (a *batchLimitAdapter) ApplyGovernedParam(cur realm, requestedCharterID, requestedSpecID, prID, specVersion int64, key, expected, proposed string) {
	caller := cur.Previous()
	if !caller.IsCode() || caller.PkgPath() != governorPath {
		panic("marginact parameter: unauthorized governor")
	}
	if !registered || requestedCharterID != charterID || requestedSpecID != specID || key != parameter {
		panic("marginact parameter: wrong charter, specification, or parameter")
	}
	current := strconv.FormatInt(maxBatchSize, 10)
	if current != expected || proposed == current {
		panic("marginact parameter: expected a different value based on the current limit")
	}
	next, err := strconv.ParseInt(proposed, 10, 64)
	if err != nil || next < 1 || next > 100 || strconv.FormatInt(next, 10) != proposed {
		panic("marginact parameter: use a decimal integer from 1 to 100")
	}
	maxBatchSize = next
	chain.Emit("GovernedParamUpdated",
		"param", key,
		"oldVal", current,
		"newVal", proposed,
		"charterID", strconv.FormatInt(charterID, 10),
		"specID", strconv.FormatInt(specID, 10),
		"prID", strconv.FormatInt(prID, 10),
		"specVersion", strconv.FormatInt(specVersion, 10),
		"governor", caller.PkgPath(),
	)
}

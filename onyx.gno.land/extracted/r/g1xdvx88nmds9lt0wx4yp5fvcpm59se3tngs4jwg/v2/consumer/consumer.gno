package consumer

import (
	"strconv"

	"gno.land/r/g1xdvx88nmds9lt0wx4yp5fvcpm59se3tngs4jwg/v2/oracle"
)

// ReadPrice reads the latest token price in GNOT from the oracle realm.
func ReadPrice(token string) (uint64, int64, bool) {
	return oracle.PriceGNOT(token)
}

// Render queries a token price when a path like "BTC" is provided.
func Render(path string) string {
	if path == "" {
		return "# Oracle Consumer\n\nQuery a token via `Render(\"<TOKEN>\")` or call `ReadPrice(\"<TOKEN>\")`.\n"
	}
	price, updatedAt, ok := oracle.PriceGNOT(path)
	if !ok {
		return path + ": unavailable (ok=false)\n"
	}
	return path + ": price=" + strconv.FormatUint(price, 10) + " updatedAt=" + strconv.FormatInt(updatedAt, 10) + "\n"
}

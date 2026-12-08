package pricecheck

import (
	"chain"
	"strconv"

	"gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/oracle/v3"
)

func Read() (int64, int, bool) { return oracle.GetPrice("GNOT/USD") }

func Probe(cur realm) {
	price, attesters, ok := Read()
	chain.Emit("price_read", "caller", string(cur.Previous().Address()), "symbol", "GNOT/USD",
		"price", strconv.FormatInt(price, 10), "attesters", strconv.Itoa(attesters), "ok", strconv.FormatBool(ok))
}

func Render(path string) string {
	price, attesters, ok := Read()
	if !ok {
		return "# Imara oracle spike\n\nFrozen: price unavailable\n\nClarion GNOT/USD: " + strconv.Itoa(attesters) + " counted attesters; ok=false. Price: —."
	}
	return "# Imara oracle spike\n\nClarion GNOT/USD (8 decimals): " + strconv.FormatInt(price, 10) + "; attesters: " + strconv.Itoa(attesters)
}

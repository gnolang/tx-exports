package equipment

import "gno.land/p/onbloc/json/v0"

func assertAddress(addr address) {
	if !addr.IsValid() {
		panic("invalid address")
	}
}

func mustPageOffset(page, count int) int {
	if page < 1 {
		panic("page must be at least 1")
	}
	if count < 1 || count > 100 {
		panic("count must be between 1 and 100")
	}
	if page-1 > int(9223372036854775807)/count {
		panic("page exceeds range")
	}
	return (page - 1) * count
}

func assertData(data string) {
	if len(data) > 16384 {
		panic("equipment data exceeds size limit")
	}
	if _, err := json.Unmarshal([]byte(data)); err != nil {
		panic("invalid equipment JSON data")
	}
}

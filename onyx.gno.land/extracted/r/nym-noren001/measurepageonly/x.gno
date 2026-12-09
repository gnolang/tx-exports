package measurepageonly

import "gno.land/p/nym-noren001/page/v0"

var pg page.Page

func init() {
	pg = page.New(address("g176nfw8ucuyrv7kpdzjqugx4zvuj8g2f8dwud5d"), "gno.land/r/nym-noren001/measurepageonly", "Noren", "", "", "sakura", "")
}

func Render(_ string) string { return pg.Render("") }

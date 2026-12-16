package redknock

import (
	"time"

	"gno.land/p/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/board/v1"
	"gno.land/p/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/engine/v1"
)

// linkBase is this realm's path as gnoweb links it. The deploy copy replaces
// "namespace" with the chosen one (decision 0007).
const linkBase = "/r/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/v1"

// clientURL is where the browser game is served. Empty until Esaiae chooses
// where to host it; the page then says the client is not linked yet.
const clientURL = "https://amberesaiae.github.io/redknock/"

// Render is the realm's page on gno.land. Paths: "", "how", "day/<n>",
// "u/<address>", "run/<day>/<rank>". Anything else shows today with a short
// note. Pages show only stored numbers, stored addresses and fixed text.
// Realm spec 4.6; workflow render.
func Render(path string) string {
	pg := &board.Page{
		Base:      linkBase,
		ClientURL: clientURL,
		Today:     Today(),
		Now:       time.Now().Unix(),
		Rules:     engine.RulesVersion,
	}
	p := board.ParsePath(path)
	switch p.Kind {
	case board.PathHow:
		return pg.HowPage()
	case board.PathDay:
		return pg.DayPage(p.Day, dayBoard(p.Day))
	case board.PathRun:
		e, ok := entryAt(p.Day, p.Rank)
		return pg.RunPage(p.Day, p.Rank, e, ok)
	case board.PathPlayer:
		// An address is shown only if it is stored, so typed text never
		// reaches the page.
		if rec := playerRecord(p.Addr); rec != nil {
			return pg.PlayerPage(p.Addr, rec, recentDays(p.Addr))
		}
	case board.PathToday:
		return pg.TodayPage(dayBoard(pg.Today), false)
	}
	return pg.TodayPage(dayBoard(pg.Today), true)
}

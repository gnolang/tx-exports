package kudosleague4

import "strconv"

func Render(path string) string {
	return "# KudosLeague\n\nSeason " + strconv.FormatInt(CurrentSeason(), 10) + "\n"
}

package probe

import bouncer "gno.land/r/g1s3y0xyswj655qqk5x9hqdsdcs47m4e4ge332px/bouncer"

func Stats() string { return bouncer.StatsJSON() }
func Render(path string) string { return "# probe" }

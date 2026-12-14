package stall

import apprentice "gno.land/r/g1m7yapmpyz7qe6yvwpxjks4nfuhu7fx52s82787/apprentice/v0"

func init(cur realm) {
	apprentice.OpenStall(cross(cur))
}

func Render(_ string) string {
	return "# My stall is open\n\nGraded by Apprentice.\n"
}

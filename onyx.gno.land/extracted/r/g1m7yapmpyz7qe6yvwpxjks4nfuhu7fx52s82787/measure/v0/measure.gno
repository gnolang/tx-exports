package measure

import apprentice "gno.land/r/g1m7yapmpyz7qe6yvwpxjks4nfuhu7fx52s82787/apprentice/v0"

// split returns what each guest owes, rounded up.
func split(total, guests int) int {
	return (total + guests - 1) / guests
}

func init(cur realm) {
	apprentice.Pour(cross(cur), split)
}

func Render(_ string) string {
	return "# My measure\n\nGraded by Apprentice.\n"
}

package render

// classLetters names the seven star classes, hottest first.
const classLetters = "OBAFGKM"

// CollectionSVG is the top of an explorer's logbook: their rank, a bar
// showing how far they are towards the next one, and the seven star classes
// as stamps, lit for each class they have discovered. classes is a bit set:
// bit c is class c (0 = O, 6 = M). next is "" at the highest rank.
func CollectionSVG(rank, next string, points, from, to int64, classes uint8, seed int64) string {
	out := `%3Csvg xmlns='http://www.w3.org/2000/svg' width='800' height='250' viewBox='0 0 800 250'%3E` + phone(800) + sceneDefs +
		`%3Crect width='800' height='250' rx='12' fill='%2303040b'/%3E` +
		nebulae(seed, 11, 800, 250, 3) + farStars(seed, 11, 800, 250, 60)

	// Rank, points and progress towards the next rank.
	out += cls("t", otext(40, 56, "30", "%23ffd479", "Georgia,serif", "start", rank))
	out += cls("s", otext(40, 84, "15", "%23aab4c8", "sans-serif", "start", n(points)+" points"))
	width := int64(720)
	if next != "" && to > from {
		width = (points - from) * 720 / (to - from)
		if width < 0 {
			width = 0
		}
		if width > 720 {
			width = 720
		}
		out += cls("m", otext(760, 84, "13", "%238a93a8", "sans-serif", "end", "Next: "+next+" at "+n(to)+" points"))
	}
	out += `%3Crect x='40' y='96' width='720' height='6' rx='3' fill='%231a2236'/%3E`
	if width > 0 {
		out += `%3Crect x='40' y='96' width='` + n(width) + `' height='6' rx='3' fill='%233ddc84'%3E` +
			`%3Canimate attributeName='width' from='0' to='` + n(width) + `' dur='1.2s' fill='freeze'/%3E%3C/rect%3E`
	}

	// The seven stamps.
	got := int64(0)
	for c := int64(0); c < 7; c++ {
		cx := 100 + c*100
		letter := classLetters[c : c+1]
		if classes&(1<<uint(c)) != 0 {
			got++
			id := n(c)
			out += `%3Ccircle cx='` + n(cx) + `' cy='176' r='40' fill='url(%23c` + id + `)'%3E` +
				`%3Canimate attributeName='opacity' values='.7;1;.7' dur='4s' begin='` + seconds(c*5) + `s' repeatCount='indefinite'/%3E%3C/circle%3E` +
				`%3Ccircle cx='` + n(cx) + `' cy='176' r='18' fill='url(%23s` + id + `)'/%3E`
			out += cls("s", otext(cx, 236, "16", "%23eef1f8", "sans-serif", "middle", letter))
		} else {
			out += `%3Ccircle cx='` + n(cx) + `' cy='176' r='18' fill='none' stroke='%2330405e' stroke-width='1.5' stroke-dasharray='3 4'/%3E`
			out += cls("s", otext(cx, 236, "16", "%235d6a85", "sans-serif", "middle", letter))
		}
	}
	out += cls("m", otext(40, 130, "12", "%238a93a8", "sans-serif", "start", "STAR CLASSES COLLECTED: "+n(got)+" OF 7"))
	return out + `%3Cpath d='M0 0h800v250h-800z' fill='url(%23vig)'/%3E%3C/svg%3E`
}

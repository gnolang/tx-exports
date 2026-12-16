package gnomeart

import (
	"strconv"
	"strings"
)

func w(b *strings.Builder, parts ...string) {
	for _, p := range parts {
		b.WriteString(p)
	}
}

// ---- background -----------------------------------------------------------

func drawBackground(b *strings.Builder, bg int) {
	w(b, "<defs><radialGradient id='s' cx='.5' cy='.38' r='.75'><stop offset='0' stop-color='#", bgInner[bg],
		"'/><stop offset='1' stop-color='#", bgOuter[bg], "'/></radialGradient>",
		"<radialGradient id='g' r='.5'><stop offset='0' stop-color='#ffd27a' stop-opacity='.85'/><stop offset='1' stop-color='#ffd27a' stop-opacity='0'/></radialGradient></defs>",
		"<rect width='120' height='120' rx='22' fill='url(#s)'/>")
	switch bg {
	case 0: // night forest
		w(b, "<g fill='#fff' opacity='.6'><circle cx='18' cy='22' r='.9'/><circle cx='101' cy='16' r='1.2'/><circle cx='88' cy='34' r='.7'/><circle cx='27' cy='44' r='.7'/><circle cx='40' cy='14' r='.6'/></g>",
			"<g fill='#16302a'><path d='M6 96L14 66L22 96Z'/><path d='M98 96L107 62L116 96Z'/></g>")
	case 1: // dusk
		w(b, "<circle cx='60' cy='94' r='26' fill='#ffcf7a' opacity='.55'/><g fill='#fff' opacity='.35'><circle cx='20' cy='20' r='.8'/><circle cx='96' cy='24' r='.8'/></g>")
	case 2: // meadow
		w(b, "<circle cx='96' cy='22' r='9' fill='#fff3b0'/><g fill='#fff' opacity='.85'><ellipse cx='26' cy='24' rx='10' ry='4'/><ellipse cx='34' cy='21' rx='6' ry='4'/></g>")
	case 3: // tavern
		w(b, "<rect x='84' y='14' width='22' height='26' rx='3' fill='#ffcf7a' opacity='.35'/><path d='M95 14V40M84 27H106' stroke='#2e1d14' stroke-width='2'/><g stroke='#2e1d14' stroke-width='.8' opacity='.6'><path d='M0 104H120M0 112H120'/></g>")
	case 4: // rain
		w(b, "<g stroke='#cfe3f5' stroke-width='.8' opacity='.5'><path d='M14 10l-4 10M34 30l-4 10M90 8l-4 10M106 36l-4 10M24 56l-4 10M100 60l-4 10'/></g>")
	case 5: // snowfall
		w(b, "<g fill='#fff' opacity='.85'><circle cx='14' cy='16' r='1.3'/><circle cx='36' cy='34' r='1'/><circle cx='98' cy='20' r='1.4'/><circle cx='108' cy='50' r='1'/><circle cx='20' cy='62' r='1.2'/><circle cx='84' cy='42' r='.9'/></g>")
	case 6: // mushroom grove
		w(b, "<g><path d='M10 96V86h4v10Z' fill='#e8dcc8'/><path d='M5 87Q12 76 19 87Z' fill='#ff7ac6'/><path d='M104 96V84h4v12Z' fill='#e8dcc8'/><path d='M98 85Q106 72 114 85Z' fill='#7af0ff'/></g><circle cx='12' cy='82' r='9' fill='#ff7ac6' opacity='.15'/><circle cx='106' cy='80' r='10' fill='#7af0ff' opacity='.15'/>")
	case 7: // aurora
		w(b, "<path d='M0 30Q30 16 60 28T120 22V40Q90 46 60 38T0 46Z' fill='#4dffb0' opacity='.3'/><path d='M0 44Q40 32 70 44T120 38V50Q80 58 50 50T0 58Z' fill='#ff6fd8' opacity='.2'/><g fill='#fff' opacity='.6'><circle cx='16' cy='12' r='.8'/><circle cx='104' cy='10' r='.8'/></g>")
	}
	w(b, "<path d='M0 98Q30 90 60 95T120 93V120H0Z' fill='#", bgGround[bg], "'/>")
}

// ---- companions -----------------------------------------------------------

func drawCompanion(b *strings.Builder, c int) {
	switch c {
	case 1: // frog
		w(b, "<g><ellipse cx='20' cy='101' rx='8' ry='5.5' fill='#5bbf6a'/><circle cx='16.5' cy='96' r='2.6' fill='#5bbf6a'/><circle cx='23.5' cy='96' r='2.6' fill='#5bbf6a'/><circle cx='16.5' cy='95.6' r='1.1' fill='#1b1b1b'/><circle cx='23.5' cy='95.6' r='1.1' fill='#1b1b1b'/><path d='M17 102Q20 104 23 102' stroke='#2d6b42' stroke-width='.8' fill='none'/></g>")
	case 2: // owl
		w(b, "<g><ellipse cx='20' cy='96' rx='7' ry='9' fill='#8b6b4a'/><ellipse cx='20' cy='99' rx='4.5' ry='5.5' fill='#d9c2a0'/><circle cx='17.3' cy='92' r='2.6' fill='#fff'/><circle cx='22.7' cy='92' r='2.6' fill='#fff'/><circle cx='17.3' cy='92' r='1.2' fill='#1b1b1b'/><circle cx='22.7' cy='92' r='1.2' fill='#1b1b1b'/><path d='M19 94.5L20 96.5L21 94.5Z' fill='#e9b949'/></g>")
	case 3: // mushroom sprite
		w(b, "<g><circle cx='20' cy='93' r='10' fill='#ff7ac6' opacity='.18'/><path d='M16 104V96h8v8Z' fill='#f4efe6'/><path d='M11 97Q20 82 29 97Z' fill='#ff7ac6'/><circle cx='17' cy='91' r='1.4' fill='#fff'/><circle cx='23' cy='93' r='1.2' fill='#fff'/><circle cx='18.2' cy='100' r='.8' fill='#1b1b1b'/><circle cx='21.8' cy='100' r='.8' fill='#1b1b1b'/></g>")
	case 4: // fox
		w(b, "<g><path d='M8 102Q6 92 14 96' stroke='#e07b33' stroke-width='4' stroke-linecap='round' fill='none'/><ellipse cx='20' cy='100' rx='8' ry='5' fill='#e07b33'/><path d='M22 99L24 86L28 92L32 88L31 99Z' fill='#e07b33'/><path d='M24 86L26 91L28 92Z' fill='#2a1d17'/><path d='M27 97L31 99L27 100Z' fill='#f4efe6'/><circle cx='27.5' cy='94.5' r='.8' fill='#1b1b1b'/></g>")
	}
}

// ---- body -----------------------------------------------------------------

func drawBody(b *strings.Builder, t Traits) {
	coat := coatCol[t.Pick[TraitCoat]]
	w(b, "<ellipse cx='60' cy='104' rx='27' ry='4' fill='#000' opacity='.28'/>",
		"<g fill='#3a2a22'><ellipse cx='50' cy='101' rx='9' ry='5'/><ellipse cx='70' cy='101' rx='9' ry='5'/></g>",
		"<g fill='#", coat, "' stroke='#", coat, "'><path stroke='none' d='M38 100Q36 72 50 64H70Q84 72 82 100Z'/>",
		"<path d='M45 69Q35 77 36 88' stroke-width='9' stroke-linecap='round' fill='none'/>",
		"<path d='M75 69Q86 70 89 62' stroke-width='9' stroke-linecap='round' fill='none'/></g>")
	switch t.Pick[TraitCoat] {
	case 8: // patchwork
		w(b, "<g><rect x='44' y='74' width='8' height='8' fill='#c99a2e'/><rect x='66' y='90' width='9' height='7' fill='#3f6fb5'/><rect x='58' y='93' width='6' height='6' fill='#b5473a'/></g><g stroke='#2b1d14' stroke-width='.5' stroke-dasharray='1 1' fill='none'><rect x='44' y='74' width='8' height='8'/><rect x='66' y='90' width='9' height='7'/></g>")
	case 9: // starry night
		w(b, "<g fill='#ffe58a'><circle cx='46' cy='76' r='.9'/><circle cx='70' cy='78' r='1.1'/><circle cx='52' cy='95' r='.8'/><circle cx='74' cy='94' r='.9'/><circle cx='62' cy='72' r='.7'/></g><path d='M44 84l1 2 2 .3-1.5 1.4.4 2-1.9-1-1.9 1 .4-2-1.5-1.4 2-.3z' fill='#ffe58a'/>")
	}
	w(b, "<path d='M60 64H70Q84 72 82 100H60Z' fill='#000' opacity='.16'/>",
		"<rect x='37' y='86' width='46' height='5' fill='#2b1d14'/>",
		"<rect x='56' y='84.5' width='8' height='8' rx='1.5' fill='none' stroke='#e9b949' stroke-width='1.6'/>")
}

func drawHead(b *strings.Builder, t Traits) {
	skin := skinCol[t.Pick[TraitSkin]]
	w(b, "<g fill='#", skin, "'><circle cx='36' cy='89' r='4.5'/><circle cx='89' cy='61' r='4.5'/><ellipse cx='60' cy='52' rx='15' ry='13'/></g>")
}

// ---- beard ----------------------------------------------------------------

const moustache = "<path d='M51 61Q56 56 60 60Q64 56 69 61Q64 65 60 62Q56 65 51 61Z'/>"

func drawBeard(b *strings.Builder, t Traits) {
	c := beardCol[t.Pick[TraitBeardColor]]
	w(b, "<g fill='#", c, "'>")
	switch t.Pick[TraitBeard] {
	case 0: // full
		w(b, "<path d='M45 53Q44 74 54 82Q57 86 60 81Q63 86 66 82Q76 74 75 53Q70 63 60 64Q50 63 45 53Z'/>", moustache)
	case 1: // short
		w(b, "<path d='M46 54Q46 68 60 72Q74 68 74 54Q70 62 60 63Q50 62 46 54Z'/>", moustache)
	case 2: // forked
		w(b, "<path d='M45 53Q44 72 52 82Q56 86 59 79L60 71L61 79Q64 86 68 82Q76 72 75 53Q70 63 60 64Q50 63 45 53Z'/>", moustache)
	case 3: // braided
		w(b, "<path d='M45 53Q44 70 52 76L55 86L58 76L62 76L65 86L68 76Q76 70 75 53Q70 63 60 64Q50 63 45 53Z'/>", moustache,
			"</g><g fill='#e9b949'><rect x='53' y='79' width='4' height='2.4' rx='1'/><rect x='63' y='79' width='4' height='2.4' rx='1'/></g><g>")
	case 4: // curly
		w(b, "<path d='M46 54Q46 66 60 70Q74 66 74 54Q70 62 60 63Q50 62 46 54Z'/><circle cx='48' cy='64' r='3.6'/><circle cx='52' cy='69' r='3.8'/><circle cx='57' cy='72' r='3.8'/><circle cx='63' cy='72' r='3.8'/><circle cx='68' cy='69' r='3.8'/><circle cx='72' cy='64' r='3.6'/>", moustache)
	case 5: // moustache only
		w(b, moustache)
	case 6: // wizard length
		w(b, "<path d='M45 53Q41 80 54 98Q60 105 66 98Q79 80 75 53Q70 63 60 64Q50 63 45 53Z'/>", moustache)
	case 7: // clean shaven
		w(b, "</g><path d='M55 62Q60 66 65 62' stroke='#6b3b2a' stroke-width='1.2' fill='none' stroke-linecap='round'/><g>")
	}
	w(b, "</g>")
	if p := t.Pick[TraitBeard]; p == 0 || p == 2 || p == 6 {
		w(b, "<path d='M60 64Q70 63 75 53Q76 74 66 82Q63 86 60 81Z' fill='#000' opacity='.1'/>")
	}
}

// ---- face -----------------------------------------------------------------

func drawFace(b *strings.Builder, t Traits) {
	w(b, "<circle cx='48' cy='56' r='3' fill='#e8806f' opacity='.45'/><circle cx='72' cy='56' r='3' fill='#e8806f' opacity='.45'/>")
	nose := noseCol[t.Pick[TraitSkin]]
	switch t.Pick[TraitNose] {
	case 0:
		w(b, "<circle cx='60' cy='56' r='5' fill='#", nose, "'/><circle cx='58.4' cy='54.4' r='1.4' fill='#fff' opacity='.55'/>")
	case 1:
		w(b, "<circle cx='60' cy='57' r='6.6' fill='#", nose, "'/><circle cx='58' cy='55' r='1.8' fill='#fff' opacity='.5'/>")
	case 2:
		w(b, "<path d='M60 50Q68 58 61.5 60.5Q56 60.5 60 50Z' fill='#", nose, "'/>")
	case 3:
		w(b, "<circle cx='60' cy='56' r='4' fill='#e8806f'/><circle cx='58.8' cy='54.8' r='1.1' fill='#fff' opacity='.6'/>")
	}
	const ink = "#2a1d17"
	switch t.Pick[TraitEyes] {
	case 0: // bright
		w(b, "<g fill='", ink, "'><circle cx='53' cy='49.5' r='1.7'/><circle cx='67' cy='49.5' r='1.7'/></g>")
	case 1: // happy
		w(b, "<path d='M51 50.5Q53 47.5 55 50.5M65 50.5Q67 47.5 69 50.5' stroke='", ink, "' stroke-width='1.3' fill='none' stroke-linecap='round'/>")
	case 2: // wide
		w(b, "<g fill='#fff'><circle cx='53' cy='49.5' r='2.7'/><circle cx='67' cy='49.5' r='2.7'/></g><g fill='", ink, "'><circle cx='53.4' cy='49.8' r='1.4'/><circle cx='67.4' cy='49.8' r='1.4'/></g>")
	case 3: // sleepy
		w(b, "<path d='M51 50H55M65 50H69' stroke='", ink, "' stroke-width='1.4' stroke-linecap='round'/><path d='M51 49Q53 48 55 49M65 49Q67 48 69 49' stroke='", ink, "' stroke-width='.6' fill='none' opacity='.6'/>")
	case 4: // wink
		w(b, "<circle cx='53' cy='49.5' r='1.7' fill='", ink, "'/><path d='M65 50.5Q67 47.5 69 50.5' stroke='", ink, "' stroke-width='1.3' fill='none' stroke-linecap='round'/>")
	case 5: // spectacles
		w(b, "<g fill='", ink, "'><circle cx='53' cy='49.5' r='1.4'/><circle cx='67' cy='49.5' r='1.4'/></g><g fill='#cfe8ff' fill-opacity='.3' stroke='#3a2a22' stroke-width='1.1'><circle cx='53' cy='49.5' r='3.7'/><circle cx='67' cy='49.5' r='3.7'/></g><path d='M56.7 49.2H63.3' stroke='#3a2a22' stroke-width='1.1'/>")
	case 6: // monocle
		w(b, "<g fill='", ink, "'><circle cx='53' cy='49.5' r='1.7'/><circle cx='67' cy='49.5' r='1.5'/></g><circle cx='67' cy='49.5' r='3.8' fill='none' stroke='#e9b949' stroke-width='1.2'/><path d='M70.6 51Q74 58 71 65' stroke='#e9b949' stroke-width='.6' fill='none'/>")
	case 7: // glowing
		w(b, "<g fill='#7ff6ff'><circle cx='53' cy='49.5' r='4.2' opacity='.3'/><circle cx='67' cy='49.5' r='4.2' opacity='.3'/><circle cx='53' cy='49.5' r='1.9'/><circle cx='67' cy='49.5' r='1.9'/></g>")
	}
}

// ---- hats -----------------------------------------------------------------

const brimPath = "M39 47Q60 39 81 47Q82 52 78 52Q60 45 42 52Q38 52 39 47Z"
const shadeOpen = "<path fill='#000' opacity='.15' d='"

func drawHat(b *strings.Builder, t Traits) {
	h := hatMain[t.Pick[TraitHatColor]]
	d := hatDark[t.Pick[TraitHatColor]]
	brim := func() { w(b, "<path d='", brimPath, "' fill='#", d, "'/>") }
	switch t.Pick[TraitHat] {
	case 0: // classic cone
		w(b, "<path d='M43 47Q50 22 60 5Q70 22 77 47Z' fill='#", h, "'/>", shadeOpen, "M60 5Q70 22 77 47H62Q61 26 60 5Z'/>")
		brim()
	case 1: // bent tip
		w(b, "<path d='M43 46Q46 22 64 9Q71 4 75 8Q67 20 77 46Z' fill='#", h, "'/>", shadeOpen, "M62 10Q71 4 75 8Q67 20 77 46H64Q58 26 62 10Z'/>")
		brim()
	case 2: // floppy
		w(b, "<path d='M43 47Q44 27 57 17Q72 7 85 19Q90 27 84 32Q79 21 69 25Q74 36 77 47Z' fill='#", h, "'/>", shadeOpen, "M69 25Q74 36 77 47H64Q62 32 69 25Z'/><circle cx='84' cy='32' r='3.6' fill='#f4efe6'/>")
		brim()
	case 3: // stubby
		w(b, "<path d='M44 47Q49 30 60 25Q71 30 76 47Z' fill='#", h, "'/>", shadeOpen, "M60 25Q71 30 76 47H62Q61 33 60 25Z'/><circle cx='60' cy='25' r='3' fill='#f4efe6'/>")
		brim()
	case 4: // tall wizard
		w(b, "<path d='M44 47Q55 24 57 1Q63 2 64 6Q68 26 76 47Z' fill='#", h, "'/>", shadeOpen, "M62 4Q66 26 76 47H63Q62 22 62 4Z'/><g fill='#ffe58a'><circle cx='56' cy='24' r='1'/><circle cx='62' cy='34' r='1.2'/><circle cx='52' cy='38' r='.8'/><circle cx='60' cy='14' r='.7'/></g>")
		brim()
	case 5: // wide brim
		w(b, "<path d='M46 46Q52 24 60 10Q68 24 74 46Z' fill='#", h, "'/>", shadeOpen, "M60 10Q68 24 74 46H62Q61 26 60 10Z'/>",
			"<path d='M28 48Q60 38 92 48Q94 54 88 54Q60 45 32 54Q26 54 28 48Z' fill='#", d, "'/>")
	case 6: // mushroom cap
		w(b, "<path d='M33 50Q32 24 60 21Q88 24 87 50Q60 44 33 50Z' fill='#", h, "'/><path d='M36 50Q60 45 84 50Q60 48.5 36 50Z' fill='#f4e6c8'/>",
			"<g fill='#fff' opacity='.9'><circle cx='46' cy='34' r='3.6'/><circle cx='62' cy='28' r='3'/><circle cx='75' cy='37' r='3.5'/><circle cx='55' cy='42' r='2.4'/></g>")
	case 7: // acorn
		w(b, "<path d='M41 50Q40 30 60 28Q80 30 79 50Q60 44 41 50Z' fill='#", h, "'/>",
			"<path d='M45 36L53 46M52 31L64 45M62 30L72 42M70 32L77 40M44 43L48 47' stroke='#000' stroke-opacity='.2' stroke-width='1.2'/>",
			"<path d='M60 28Q60 21 65 18' stroke='#5a3d22' stroke-width='2.6' fill='none' stroke-linecap='round'/>")
	case 8: // crown hat
		w(b, "<path d='M44 47Q49 28 60 22Q71 28 76 47Z' fill='#", h, "'/>")
		brim()
		w(b, "<path d='M42 46L44 34L50 40L55 31L60 39L65 31L70 40L76 34L78 46Z' fill='#e9b949'/><g fill='#c8423a'><circle cx='55' cy='42' r='1.5'/><circle cx='65' cy='42' r='1.5'/></g><circle cx='60' cy='42.5' r='1.7' fill='#3f6fb5'/>")
	case 9: // crystal hat
		w(b, "<path d='M43 47Q50 22 60 4Q70 22 77 47Z' fill='#9be7ff' opacity='.9'/>",
			"<path d='M60 4L54 47M60 4L67 47M48 31L72 31M46 40L74 40' stroke='#fff' stroke-width='.7' opacity='.7'/>",
			"<path d='M60 4Q70 22 77 47H67Z' fill='#2a9db8' opacity='.25'/><path d='", brimPath, "' fill='#5fc9e8'/>",
			"<path d='M70 12l1 2.5 2.5 1-2.5 1-1 2.5-1-2.5-2.5-1 2.5-1z' fill='#fff'/>")
	}
}

// ---- frame and level ------------------------------------------------------

func drawFrame(b *strings.Builder, tier, level int, founder bool) {
	c := tierCol[tier]
	if founder {
		w(b, "<defs><linearGradient id='f' x1='0' y1='0' x2='1' y2='1'><stop offset='0' stop-color='#ff6fd8'/><stop offset='.5' stop-color='#ffe58a'/><stop offset='1' stop-color='#4dffb0'/></linearGradient></defs>",
			"<circle cx='60' cy='60' r='56.5' fill='none' stroke='url(#f)' stroke-width='2.4'/>")
	} else if tier == TierCommon {
		w(b, "<circle cx='60' cy='60' r='56.5' fill='none' stroke='#fff' stroke-width='1' opacity='.15'/>")
	} else {
		w(b, "<circle cx='60' cy='60' r='56.5' fill='none' stroke='#", c, "' stroke-width='1.6' opacity='.95'/>")
	}
	if tier >= TierEpic || founder {
		w(b, "<circle cx='60' cy='60' r='53.6' fill='none' stroke='#", c, "' stroke-width='.6' stroke-dasharray='2 3' opacity='.75'/>")
	}
	if tier == TierLegendary {
		w(b, "<g fill='#ffe58a'><path d='M14 26l1 2.5 2.5 1-2.5 1-1 2.5-1-2.5-2.5-1 2.5-1z'/><path d='M104 82l1 2.5 2.5 1-2.5 1-1 2.5-1-2.5-2.5-1 2.5-1z'/></g>")
	}
	// Level stars along the bottom.
	n := level + 1
	x0 := 60 - (n-1)*4
	w(b, "<g fill='#ffe58a' stroke='#3a2a22' stroke-width='.4'>")
	for i := 0; i < n; i++ {
		w(b, "<path transform='translate(", strconv.Itoa(x0+i*8), " 113)' d='M0-3l.9 1.8 2 .3-1.45 1.4.35 2-1.8-.95-1.8.95.35-2L-2.9-.9l2-.3z'/>")
	}
	w(b, "</g>")
}

// ---- public drawing API ---------------------------------------------------

// Gnome draws a hatched gnome with the items it has collected. items are
// item keys in the order they were earned; for each slot the newest wins.
// level is 0..3 (see LevelFor). founder adds the 1-of-1 Founder frame.
func Gnome(t Traits, items []string, level int, founder bool) string {
	var slots [numSlots]string
	for _, k := range items {
		if it, ok := itemByKey(k); ok {
			slots[it.Slot] = it.Art
		}
	}
	if founder {
		slots[SlotPlume] = founderPlume
	}
	var b strings.Builder
	w(&b, "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 120 120' width='240' height='240'>", cardClip)
	drawBackground(&b, t.Pick[TraitBackground])
	w(&b, slots[SlotBack])
	drawCompanion(&b, t.Pick[TraitCompanion])
	drawBody(&b, t)
	w(&b, slots[SlotBody], slots[SlotBelt])
	drawHead(&b, t)
	drawBeard(&b, t)
	drawFace(&b, t)
	w(&b, slots[SlotNeck])
	drawHat(&b, t)
	w(&b, slots[SlotPlume], slots[SlotHat], slots[SlotShoulder], slots[SlotRightHand], slots[SlotLeftHand])
	w(&b, "</g>")
	drawFrame(&b, t.Tier, clampLevel(level), founder)
	w(&b, "</svg>")
	return b.String()
}

// cardClip clips everything to the rounded card; the caller closes the <g>.
const cardClip = "<clipPath id='c'><rect width='120' height='120' rx='22'/></clipPath><g clip-path='url(#c)'>"

// Mystery draws an unhatched gnome: a hooded silhouette waiting for its
// first verified stop.
func Mystery() string {
	return "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 120 120' width='240' height='240'>" +
		"<defs><radialGradient id='s' cx='.5' cy='.38' r='.75'><stop offset='0' stop-color='#3a3f4b'/><stop offset='1' stop-color='#15171c'/></radialGradient></defs>" +
		cardClip + "<rect width='120' height='120' rx='22' fill='url(#s)'/><path d='M0 98Q30 90 60 95T120 93V120H0Z' fill='#22262e'/>" +
		"<ellipse cx='60' cy='104' rx='27' ry='4' fill='#000' opacity='.3'/>" +
		"<path d='M38 100Q36 70 48 56Q46 30 60 8Q74 30 72 56Q84 70 82 100Z' fill='#4a505c'/>" +
		"<ellipse cx='60' cy='54' rx='12' ry='10' fill='#2a2e36'/>" +
		"<text x='60' y='60' text-anchor='middle' font-family='Georgia,serif' font-size='16' font-weight='bold' fill='#ffd27a'>?</text></g>" +
		"<circle cx='60' cy='60' r='56.5' fill='none' stroke='#fff' stroke-width='1' opacity='.15'/></svg>"
}

// Mini draws a hatched gnome without background or frame, for the Garden.
// It returns an SVG <g> scaled to fit a cell at (x, y) of size px.
func Mini(t Traits, x, y, px int, founder bool) string {
	var b strings.Builder
	// The gnome occupies roughly x 28..92, y 0..106 of its 120 box.
	w(&b, "<g transform='translate(", strconv.Itoa(x), " ", strconv.Itoa(y), ") scale(", scale(px), ")'>")
	if founder || t.Tier > TierCommon {
		c := tierCol[t.Tier]
		if founder {
			c = "ff6fd8"
		}
		w(&b, "<circle cx='60' cy='62' r='50' fill='#", c, "' opacity='.16'/>")
	}
	drawCompanion(&b, t.Pick[TraitCompanion])
	drawBody(&b, t)
	drawHead(&b, t)
	drawBeard(&b, t)
	drawFace(&b, t)
	drawHat(&b, t)
	if founder {
		w(&b, founderPlume)
	}
	w(&b, "</g>")
	return b.String()
}

// Cell is one plot in the Garden.
type Cell struct {
	Traits  Traits
	Hatched bool
	Founder bool
}

const miniEgg = "<path d='M42 100Q40 74 50 60Q48 36 60 18Q72 36 70 60Q80 74 78 100Z' fill='#4a505c'/><text x='60' y='66' text-anchor='middle' font-family='Georgia,serif' font-size='20' font-weight='bold' fill='#ffd27a'>?</text>"

// Garden draws many gnomes on one shared hillside, cols per row.
// Each cell is 60x60 user units.
func Garden(cells []Cell, cols int) string {
	if cols < 1 {
		cols = 1
	}
	rows := (len(cells) + cols - 1) / cols
	if rows < 1 {
		rows = 1
	}
	wd := cols * 60
	ht := rows*60 + 10
	var b strings.Builder
	w(&b, "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 ", strconv.Itoa(wd), " ", strconv.Itoa(ht),
		"' width='", strconv.Itoa(wd*2), "' height='", strconv.Itoa(ht*2), "'>",
		"<defs><linearGradient id='sky' x1='0' y1='0' x2='0' y2='1'><stop offset='0' stop-color='#14262b'/><stop offset='1' stop-color='#2f5d62'/></linearGradient>",
		"<radialGradient id='g' r='.5'><stop offset='0' stop-color='#ffd27a' stop-opacity='.85'/><stop offset='1' stop-color='#ffd27a' stop-opacity='0'/></radialGradient></defs>",
		"<clipPath id='c'><rect width='", strconv.Itoa(wd), "' height='", strconv.Itoa(ht), "' rx='14'/></clipPath><g clip-path='url(#c)'>",
		"<rect width='", strconv.Itoa(wd), "' height='", strconv.Itoa(ht), "' fill='url(#sky)'/>")
	for r := 0; r < rows; r++ {
		y := r*60 + 52
		w(&b, "<path d='M0 ", strconv.Itoa(y), "Q", strconv.Itoa(wd/4), " ", strconv.Itoa(y-6), " ", strconv.Itoa(wd/2), " ", strconv.Itoa(y),
			"T", strconv.Itoa(wd), " ", strconv.Itoa(y), "V", strconv.Itoa(y+10), "H0Z' fill='#1d3b2f' opacity='.9'/>")
	}
	for i, c := range cells {
		x := (i % cols) * 60
		y := (i / cols) * 60
		if !c.Hatched {
			w(&b, "<g transform='translate(", strconv.Itoa(x), " ", strconv.Itoa(y), ") scale(0.5)'>", miniEgg, "</g>")
			continue
		}
		w(&b, Mini(c.Traits, x, y, 60, c.Founder))
	}
	w(&b, "</g></svg>")
	return b.String()
}

// scale returns px/120 as a short decimal string ("0.5", "0.4167").
func scale(px int) string {
	v := px * 10000 / 120
	s := strconv.Itoa(v)
	for len(s) < 5 {
		s = "0" + s
	}
	s = s[:len(s)-4] + "." + s[len(s)-4:]
	return strings.TrimRight(strings.TrimRight(s, "0"), ".")
}

func clampLevel(l int) int {
	if l < 0 {
		return 0
	}
	if l > 3 {
		return 3
	}
	return l
}

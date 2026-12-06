package tactics

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Canvas and layout.
const (
	svgW = 720
	svgH = 340
)

// Timeline in milliseconds.
const (
	introMs  = 1200
	roundMs  = 450
	actionMs = 560
	outroMs  = 4200
)

func slotPos(side, slot int) (int, int) {
	y := 262 + (slot%2)*26
	if side == 0 {
		return 300 - slot*55, y
	}
	return 420 + slot*55, y
}

// facing is +1 for the left squad (facing right) and -1 for the right squad.
func facing(side int) int {
	if side == 0 {
		return 1
	}
	return -1
}

// keyframes collects (time, value) points for one animated attribute.
type keyframes struct {
	t []int
	v []string
}

func (k *keyframes) add(t int, v string) {
	k.t = append(k.t, t)
	k.v = append(k.v, v)
}

// render writes a looping animation covering the whole timeline. Movement tracks are
// eased; pass ease=false for tracks where linear steps look the same (opacity, bars).
func (k *keyframes) render(b *strings.Builder, total int, tag, attr, extra string) {
	k.write(b, total, tag, attr, extra, true)
}

func (k *keyframes) renderLinear(b *strings.Builder, total int, tag, attr, extra string) {
	k.write(b, total, tag, attr, extra, false)
}

func (k *keyframes) write(b *strings.Builder, total int, tag, attr, extra string, ease bool) {
	if len(k.t) <= 1 {
		return // nothing ever changes
	}
	ts := []int{0}
	vs := []string{k.v[0]}
	for i := range k.t {
		t := k.t[i]
		if t < ts[len(ts)-1] {
			t = ts[len(ts)-1] // keep keyTimes non-decreasing
		}
		if t > total {
			t = total
		}
		ts = append(ts, t)
		vs = append(vs, k.v[i])
	}
	ts = append(ts, total)
	vs = append(vs, vs[len(vs)-1])
	b.WriteString("<" + tag + " attributeName=\"" + attr + "\" " + extra + " dur=\"" + ms(total) + "s\" repeatCount=\"indefinite\"")
	if ease {
		b.WriteString(" calcMode=\"spline\"")
	}
	b.WriteString(" values=\"" + strings.Join(vs, ";") + "\" keyTimes=\"")
	for i, t := range ts {
		if i > 0 {
			b.WriteString(";")
		}
		b.WriteString(frac(t, total))
	}
	if ease {
		b.WriteString("\" keySplines=\"")
		for i := 1; i < len(ts); i++ {
			if i > 1 {
				b.WriteString(";")
			}
			b.WriteString(".4 0 .6 1")
		}
	}
	b.WriteString("\"/>")
}

// ms formats milliseconds as seconds with 3 decimals.
func ms(v int) string {
	return strconv.Itoa(v/1000) + "." + pad3(v%1000)
}

// frac formats t/total as a 0..1 decimal with 3 digits.
func frac(t, total int) string {
	if t >= total {
		return "1"
	}
	if t <= 0 {
		return "0"
	}
	s := strconv.Itoa(t * 1000 / total)
	for len(s) < 3 {
		s = "0" + s
	}
	return "0." + s
}

func pad3(v int) string {
	s := strconv.Itoa(v)
	for len(s) < 3 {
		s = "0" + s
	}
	return s
}

func itoa(v int) string { return strconv.Itoa(v) }

// tracks holds every animated property of one gnome.
type tracks struct {
	move, rot, squash, fade, hp, turn keyframes
}

// battleSVG builds the looping animated replay of a battle.
func battleSVG(a, b []int, res Result, title, left, right string) string {
	times := make([]int, len(res.Events))
	t := introMs
	for i, e := range res.Events {
		times[i] = t
		if e.Kind == evRound {
			t += roundMs
		} else if e.Kind != evDeath {
			t += actionMs
		}
	}
	endT := t
	total := endT + outroMs

	var tr [2][squadSize]tracks
	for side := 0; side < 2; side++ {
		for slot := 0; slot < squadSize; slot++ {
			g := &tr[side][slot]
			g.move.add(0, "0 0")
			g.rot.add(0, "0")
			g.squash.add(0, "1 1")
			g.fade.add(0, "1")
			g.hp.add(0, "40")
			g.turn.add(0, "0")
		}
	}
	alive := [2][squadSize]bool{}
	for side := 0; side < 2; side++ {
		for slot := 0; slot < squadSize; slot++ {
			alive[side][slot] = true
		}
	}

	var fx strings.Builder    // impacts, darts, numbers, notes, banners
	var shake strings.Builder // camera shakes on critical hits

	for i, e := range res.Events {
		at := times[i]
		switch e.Kind {
		case evRound:
			roundBanner(&fx, e.Amount, at, total)
		case evAttack:
			me := &tr[e.Side][e.Slot]
			turnOn(me, at)
			f := facing(e.Side)
			cls := classOf(a, b, e.Side, e.Slot)
			hitAt := at + 250
			if cls == clsDartsman {
				// wind up, throw
				me.squash.add(at, "1 1")
				me.squash.add(at+120, "0.92 1.08")
				me.squash.add(at+220, "1.06 0.95")
				me.squash.add(at+360, "1 1")
				dart(&fx, e, at+80, total)
				hitAt = at + 80 + 260
			} else {
				reach := 34
				if cls == clsPickpocket {
					reach = 44
				}
				me.move.add(at, "0 0")
				me.move.add(at+100, itoa(-8*f)+" 0")
				me.move.add(at+230, itoa(reach*f)+" -6")
				me.move.add(at+420, "0 0")
				me.squash.add(at+100, "0.94 1.06")
				me.squash.add(at+230, "1.1 0.92")
				me.squash.add(at+420, "1 1")
			}
			// target reaction
			tg := &tr[e.TSide][e.TSlot]
			kb := 10 * facing(e.TSide) * -1
			if e.Crit {
				kb *= 2
			}
			tg.move.add(hitAt, "0 0")
			tg.move.add(hitAt+80, itoa(kb)+" 0")
			tg.move.add(hitAt+210, "0 0")
			tg.squash.add(hitAt, "1 1")
			tg.squash.add(hitAt+70, "0.9 1.08")
			tg.squash.add(hitAt+200, "1 1")
			w := e.HP * 40 / res.MaxHP[e.TSide][e.TSlot]
			tg.hp.add(hitAt+60, itoa(w))
			impact(&fx, e.TSide, e.TSlot, hitAt, total, e.Crit)
			label := "-" + itoa(e.Amount)
			color := "#ff5a4a"
			if e.Crit {
				label += "!"
				color = "#ffb020"
				shake.WriteString(`<animateTransform attributeName="transform" type="translate" additive="sum" begin="` + clk(hitAt) + `" dur="0.22s" values="0 0;6 -3;-5 3;4 -2;-2 1;0 0"/>`)
			}
			floater(&fx, e.TSide, e.TSlot, label, color, hitAt+40, total, e.Crit)
		case evHeal:
			me := &tr[e.Side][e.Slot]
			turnOn(me, at)
			me.move.add(at, "0 0")
			me.move.add(at+150, "0 -12")
			me.move.add(at+320, "0 0")
			tg := &tr[e.TSide][e.TSlot]
			w := e.HP * 40 / res.MaxHP[e.TSide][e.TSlot]
			tg.hp.add(at+240, itoa(w))
			sparkles(&fx, e.TSide, e.TSlot, at+180, total)
			floater(&fx, e.TSide, e.TSlot, "+"+itoa(e.Amount), "#5be37d", at+200, total, false)
		case evBuff:
			me := &tr[e.Side][e.Slot]
			turnOn(me, at)
			me.move.add(at, "0 0")
			me.move.add(at+140, "0 -10")
			me.move.add(at+280, "0 0")
			me.move.add(at+400, "0 -6")
			me.move.add(at+520, "0 0")
			notes(&fx, e.Side, e.Slot, at, total)
			glow(&fx, e.Side, at+150, total)
			floater(&fx, e.Side, e.Slot, "+3 ATK", "#f7d154", at+120, total, false)
		case evDeath:
			alive[e.Side][e.Slot] = false
			g := &tr[e.Side][e.Slot]
			dieAt := at + 300
			g.rot.add(dieAt, "0")
			g.rot.add(dieAt+450, itoa(-78*facing(e.Side)))
			g.move.add(dieAt, "0 0")
			g.move.add(dieAt+450, itoa(22*facing(e.Side))+" 4") // slide inward so the fallen gnome stays on screen
			g.fade.add(dieAt+300, "1")
			g.fade.add(dieAt+700, "0.4")
			snooze(&fx, e.Side, e.Slot, dieAt+500, total)
		}
	}

	// Winners celebrate.
	for slot := 0; slot < squadSize; slot++ {
		if !alive[res.Winner][slot] {
			continue
		}
		g := &tr[res.Winner][slot]
		start := endT + 300 + slot*90
		for hop := 0; hop < 3; hop++ {
			h := start + hop*520
			g.move.add(h, "0 0")
			g.move.add(h+200, "0 -22")
			g.move.add(h+420, "0 0")
			g.squash.add(h, "1.08 0.92")
			g.squash.add(h+200, "0.94 1.06")
			g.squash.add(h+420, "1 1")
		}
	}

	var s strings.Builder
	s.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="720" height="340" viewBox="0 0 720 340">`)
	// Master clock: every one-shot effect begins relative to it, and it restarts each loop.
	s.WriteString(`<rect width="0" height="0"><animate id="k" attributeName="x" values="0;0" dur="` + ms(total) + `s" begin="0;k.end"/></rect>`)
	s.WriteString(`<defs><path id="st" d="M0 -16 L4 -5 L15 -6 L7 2 L11 13 L0 6 L-11 13 L-7 2 L-15 -6 L-4 -5Z"/>` +
		`<path id="sp" d="M0 -6 L1.5 -1.5 L6 0 L1.5 1.5 L0 6 L-1.5 1.5 L-6 0 L-1.5 -1.5Z" fill="#8ff0a4"/>` +
		`<g id="dt"><path d="M-9 0 L6 0" stroke="#6b4f2a" stroke-width="2.4" stroke-linecap="round"/><path d="M6 -3 L12 0 L6 3Z" fill="#c0392b"/><path d="M-9 0 l-4 -3 M-9 0 l-4 3" stroke="#e8e0d0" stroke-width="1.6"/></g></defs>`)
	s.WriteString(`<g>`)
	s.WriteString(shake.String())
	backdrop(&s, title, left, right)

	for side := 0; side < 2; side++ {
		sq := a
		if side == 1 {
			sq = b
		}
		for slot, cls := range sq {
			x, y := slotPos(side, slot)
			g := &tr[side][slot]
			s.WriteString(`<g transform="translate(` + itoa(x) + ` ` + itoa(y) + `)"><g>`)
			g.fade.renderLinear(&s, total, "animate", "opacity", "")
			// turn marker
			s.WriteString(`<path d="M-7 -128 L7 -128 L0 -118Z" fill="#ffd27a" stroke="#2b1d12" stroke-opacity="0.4" opacity="0">`)
			g.turn.renderLinear(&s, total, "animate", "opacity", "")
			s.WriteString(`</path>`)
			// HP bar (does not tumble)
			s.WriteString(`<g><rect x="-20" y="-110" width="40" height="6" rx="3" fill="#2b1d12" fill-opacity="0.7"/>`)
			s.WriteString(`<rect x="-20" y="-110" width="40" height="6" rx="3" fill="#6fd46f">`)
			g.hp.renderLinear(&s, total, "animate", "width", "")
			s.WriteString(`</rect></g>`)
			// body: move > tumble > squash > idle bob > sprite
			s.WriteString(`<g>`)
			g.move.render(&s, total, "animateTransform", "transform", `type="translate"`)
			s.WriteString(`<g>`)
			g.rot.render(&s, total, "animateTransform", "transform", `type="rotate"`)
			s.WriteString(`<g>`)
			g.squash.render(&s, total, "animateTransform", "transform", `type="scale"`)
			bob := 1300 + (side*5+slot)*70
			s.WriteString(`<g><animateTransform attributeName="transform" type="translate" values="0 0;0 -2.5;0 0" dur="` + ms(bob) + `s" begin="-` + ms((side*5+slot)*260) + `s" repeatCount="indefinite" calcMode="spline" keySplines="0.45 0 0.55 1;0.45 0 0.55 1"/>`)
			if side == 1 {
				s.WriteString(`<g transform="scale(-1 1)">`)
				gnome(&s, cls)
				s.WriteString(`</g>`)
			} else {
				gnome(&s, cls)
			}
			s.WriteString(`</g></g></g></g>`)
			s.WriteString(`</g></g>`)
		}
	}
	s.WriteString(`<g font-family="Verdana, sans-serif" font-weight="bold" text-anchor="middle">` + fx.String() + `</g>`)
	winnerBanner(&s, res.Winner, left, right, endT, total)
	confetti(&s, endT+200, total)
	s.WriteString(`</g></svg>`)
	return s.String()
}

func turnOn(g *tracks, at int) {
	g.turn.add(at-40, "0")
	g.turn.add(at, "1")
	g.turn.add(at+420, "1")
	g.turn.add(at+500, "0")
}

func classOf(a, b []int, side, slot int) int {
	if side == 0 {
		return a[slot]
	}
	return b[slot]
}

// clk returns a begin time on the master clock, so one-shot effects replay every loop.
func clk(t int) string { return "k.begin+" + ms(t) + "s" }

// Effect animations: fixed shapes, triggered at a clock offset. Opacity is 0 outside them.
const (
	popOpacity = `values="0;1;1;0" keyTimes="0;0.08;0.75;1"`
	easeOut    = `calcMode="spline" keySplines="0.2 0.7 0.3 1"`
)

// floater shows a number popping up and rising above a gnome.
func floater(s *strings.Builder, side, slot int, text, color string, t, total int, big bool) {
	x, y := slotPos(side, slot)
	size := "17"
	if big {
		size = "23"
	}
	b := clk(t)
	s.WriteString(`<g transform="translate(` + itoa(x) + ` ` + itoa(y-118) + `)"><text font-size="` + size + `" fill="` + color + `" stroke="#2b1d12" stroke-width="0.9" opacity="0">` + esc(text) +
		`<animate attributeName="opacity" begin="` + b + `" dur="0.85s" ` + popOpacity + `/>` +
		`<animateTransform attributeName="transform" type="translate" begin="` + b + `" dur="0.85s" values="0 6;0 -24" ` + easeOut + `/>` +
		`<animateTransform attributeName="transform" type="scale" additive="sum" begin="` + b + `" dur="0.26s" values="0.4;1.25;1" keyTimes="0;0.45;1"/></text></g>`)
}

// impact draws a starburst where a hit lands.
func impact(s *strings.Builder, side, slot, t, total int, crit bool) {
	x, y := slotPos(side, slot)
	color, size := "#fff3c4", "0.3;0.9;1.2"
	if crit {
		color, size = "#ffb020", "0.3;1.5;1.8"
	}
	b := clk(t)
	s.WriteString(`<g transform="translate(` + itoa(x) + ` ` + itoa(y-40) + `)"><use href="#st" fill="` + color + `" stroke="#ff7a3c" stroke-width="1.5" opacity="0">` +
		`<animate attributeName="opacity" begin="` + b + `" dur="0.33s" values="0;1;0.9;0" keyTimes="0;0.1;0.6;1"/>` +
		`<animateTransform attributeName="transform" type="scale" begin="` + b + `" dur="0.33s" values="` + size + `" keyTimes="0;0.45;1"/></use></g>`)
}

// dart flies in an arc from the thrower to the target.
func dart(s *strings.Builder, e Event, t, total int) {
	x1, y1 := slotPos(e.Side, e.Slot)
	x2, y2 := slotPos(e.TSide, e.TSlot)
	f := facing(e.Side)
	y1 -= 40
	y2 -= 40
	mx, my := (x1+x2)/2, (y1+y2)/2-45
	b := clk(t)
	s.WriteString(`<g opacity="0"><use href="#dt" transform="scale(` + itoa(f) + ` 1)"/>` +
		`<animate attributeName="opacity" begin="` + b + `" dur="0.27s" values="0;1;1;0" keyTimes="0;0.1;0.9;1"/>` +
		`<animateTransform attributeName="transform" type="translate" begin="` + b + `" dur="0.26s" values="` + itoa(x1+14*f) + ` ` + itoa(y1) + `;` + itoa(mx) + ` ` + itoa(my) + `;` + itoa(x2) + ` ` + itoa(y2) + `" keyTimes="0;0.5;1" calcMode="spline" keySplines="0.3 0 0.7 1;0.3 0 0.7 1"/></g>`)
}

// sparkles rise from a healed gnome.
func sparkles(s *strings.Builder, side, slot, t, total int) {
	x, y := slotPos(side, slot)
	for i, dx := range []int{-12, 12} {
		b := clk(t + i*110)
		s.WriteString(`<g transform="translate(` + itoa(x+dx) + ` ` + itoa(y-30) + `)"><use href="#sp" opacity="0">` +
			`<animate attributeName="opacity" begin="` + b + `" dur="0.45s" values="0;1;0" keyTimes="0;0.2;1"/>` +
			`<animateTransform attributeName="transform" type="translate" begin="` + b + `" dur="0.45s" values="0 0;0 -40"/></use></g>`)
	}
}

// notes float up from the bard.
func notes(s *strings.Builder, side, slot, t, total int) {
	x, y := slotPos(side, slot)
	for i, glyph := range []string{"♪", "♫"} {
		b := clk(t + i*140)
		s.WriteString(`<g transform="translate(` + itoa(x-8+i*16) + ` ` + itoa(y-70) + `)"><text font-size="18" fill="#f7d154" stroke="#2b1d12" stroke-width="0.6" opacity="0">` + glyph +
			`<animate attributeName="opacity" begin="` + b + `" dur="0.52s" values="0;1;0" keyTimes="0;0.15;1"/>` +
			`<animateTransform attributeName="transform" type="translate" begin="` + b + `" dur="0.52s" values="0 0;6 -18;-4 -36" calcMode="spline" keyTimes="0;0.5;1" keySplines="0.4 0 0.6 1;0.4 0 0.6 1"/></text></g>`)
	}
}

// glow rings the whole squad's feet in gold.
func glow(s *strings.Builder, side, t, total int) {
	x, _ := slotPos(side, 2)
	b := clk(t)
	s.WriteString(`<g transform="translate(` + itoa(x) + ` 284)"><ellipse rx="150" ry="20" fill="#f7d154" fill-opacity="0.18" stroke="#f7d154" stroke-width="3" opacity="0">` +
		`<animate attributeName="opacity" begin="` + b + `" dur="0.6s" values="0;0.9;0" keyTimes="0;0.25;1"/>` +
		`<animateTransform attributeName="transform" type="scale" begin="` + b + `" dur="0.6s" values="0.8;1.08"/></ellipse></g>`)
}

// snooze floats "Z z" over a knocked-out gnome.
func snooze(s *strings.Builder, side, slot, t, total int) {
	x, y := slotPos(side, slot)
	f := facing(side)
	for i, z := range []string{"Z", "z"} {
		b := clk(t + i*250)
		s.WriteString(`<g transform="translate(` + itoa(x-10*f) + ` ` + itoa(y-30) + `)"><text font-family="Georgia, serif" font-weight="bold" font-size="` + itoa(16-i*4) + `" fill="#d8e6ff" opacity="0">` + z +
			`<animate attributeName="opacity" begin="` + b + `" dur="0.7s" values="0;1;0" keyTimes="0;0.17;1"/>` +
			`<animateTransform attributeName="transform" type="translate" begin="` + b + `" dur="0.7s" values="0 0;` + itoa(8*f) + ` -26"/></text></g>`)
	}
}

func roundBanner(s *strings.Builder, round, t, total int) {
	b := clk(t)
	s.WriteString(`<g transform="translate(360 62)"><text text-anchor="middle" font-family="Georgia, serif" font-size="17" font-weight="bold" fill="#ffe8b0" opacity="0">Round ` + itoa(round) +
		`<animate attributeName="opacity" begin="` + b + `" dur="1.25s" values="0;1;1;0" keyTimes="0;0.12;0.8;1"/>` +
		`<animateTransform attributeName="transform" type="translate" begin="` + b + `" dur="0.2s" values="0 -8;0 0"/></text></g>`)
}

func winnerBanner(s *strings.Builder, winner int, left, right string, t, total int) {
	name := left
	if winner == 1 {
		name = right
	}
	b := clk(t)
	d := ms(total - t)
	s.WriteString(`<g transform="translate(360 115)"><g opacity="0"><rect x="-200" y="-35" width="400" height="70" rx="14" fill="#2b1d12" fill-opacity="0.88" stroke="#ffd27a" stroke-width="2"/>` +
		`<text y="-3" text-anchor="middle" font-family="Georgia, serif" font-size="24" font-weight="bold" fill="#ffd27a">🏆 ` + esc(short(name)) + ` wins!</text>` +
		`<text y="21" text-anchor="middle" font-family="Georgia, serif" font-size="13" fill="#ffe8b0">The tavern roars. Another round on the house.</text>` +
		`<animate attributeName="opacity" begin="` + b + `" dur="` + d + `s" values="0;1;1" keyTimes="0;0.08;1"/>` +
		`<animateTransform attributeName="transform" type="scale" begin="` + b + `" dur="0.42s" values="0.6;1.08;1" keyTimes="0;0.6;1"/></g></g>`)
}

// confetti falls over the scene at the end.
func confetti(s *strings.Builder, t, total int) {
	colors := []string{"#ffd27a", "#e74c3c", "#2ecc71", "#3498db", "#9b59b6", "#f39c12"}
	for i := 0; i < 24; i++ {
		x := 20 + (i*97)%690
		sway := 18
		if i%2 == 1 {
			sway = -18
		}
		b := clk(t + (i*137)%900)
		fall := ms(1800 + (i*53)%900)
		s.WriteString(`<g opacity="0"><rect x="-3" y="-5" width="6" height="10" rx="1.5" fill="` + colors[i%len(colors)] + `"><animateTransform attributeName="transform" type="rotate" values="0;360" dur="0.9s" repeatCount="indefinite"/></rect>` +
			`<animate attributeName="opacity" begin="` + b + `" dur="` + fall + `s" values="0;1;1;0" keyTimes="0;0.03;0.9;1"/>` +
			`<animateTransform attributeName="transform" type="translate" begin="` + b + `" dur="` + fall + `s" values="` + itoa(x) + ` -10;` + itoa(x+sway) + ` 160;` + itoa(x-sway/2) + ` 345"/></g>`)
	}
}

// gnome draws one gnome with its feet at (0,0), facing right.
func gnome(b *strings.Builder, cls int) {
	c := classes[cls]
	line := ` stroke="#2b1d12" stroke-opacity="0.35" stroke-width="1.2"`
	scale := ""
	if cls == clsBouncer {
		scale = ` transform="scale(1.15)"`
	}
	b.WriteString(`<g` + scale + `>`)
	b.WriteString(`<ellipse cx="0" cy="0" rx="19" ry="5" fill="#000" fill-opacity="0.25"/>`)
	b.WriteString(`<rect x="-10" y="-9" width="8" height="9" rx="2" fill="#3b2516"/><rect x="2" y="-9" width="8" height="9" rx="2" fill="#3b2516"/>`)
	b.WriteString(`<ellipse cx="0" cy="-24" rx="16" ry="17" fill="` + c.Coat + `"` + line + `/>`)
	b.WriteString(`<rect x="-15" y="-20" width="30" height="4" fill="#3b2516" fill-opacity="0.8"/>`)
	b.WriteString(`<circle cx="0" cy="-47" r="12" fill="#f4c9a1"` + line + `/>`)
	b.WriteString(`<path d="M-11 -45 Q0 -22 11 -45 Q0 -38 -11 -45Z" fill="#f6f2ea"` + line + `/>`)
	b.WriteString(`<circle cx="-7" cy="-44" r="2.6" fill="#f28c8c" fill-opacity="0.6"/><circle cx="7" cy="-44" r="2.6" fill="#f28c8c" fill-opacity="0.6"/>`)
	b.WriteString(`<path d="M-7 -50 q2.5 -3 5 0 M2 -50 q2.5 -3 5 0" stroke="#3a2a20" stroke-width="1.7" fill="none" stroke-linecap="round"/>`)
	b.WriteString(`<circle cx="4" cy="-45" r="3.4" fill="#eaa07c"/>`)
	if cls == clsPickpocket {
		b.WriteString(`<rect x="-12" y="-55" width="24" height="5" rx="2" fill="#1e272e"/>`)
	}
	b.WriteString(`<path d="M-13 -55 L2 -88 Q6 -90 7 -84 L13 -55Z" fill="` + c.Hat + `"` + line + `/>`)
	b.WriteString(`<ellipse cx="0" cy="-55" rx="15" ry="3.5" fill="` + c.Hat + `"` + line + `/>`)
	switch cls {
	case clsBouncer:
		b.WriteString(`<circle cx="15" cy="-24" r="11" fill="#8d6e4c"` + line + `/><circle cx="15" cy="-24" r="4" fill="#c9a45c"/>`)
	case clsBrawler:
		b.WriteString(`<circle cx="17" cy="-28" r="5.5" fill="#f4c9a1"` + line + `/><circle cx="-15" cy="-22" r="5" fill="#f4c9a1"` + line + `/>`)
	case clsDartsman:
		b.WriteString(`<path d="M12 -30 L28 -38" stroke="#6b4f2a" stroke-width="2.2" stroke-linecap="round"/><path d="M28 -38 l-5 -1 l2 4z" fill="#c0392b"/>`)
	case clsBrewer:
		b.WriteString(`<rect x="12" y="-36" width="12" height="15" rx="2" fill="#d9a441"` + line + `/><path d="M24 -32 q5 1 0 8" stroke="#a9772c" stroke-width="2" fill="none"/><ellipse cx="18" cy="-36" rx="7" ry="3" fill="#fffaf0"/>`)
	case clsBard:
		b.WriteString(`<ellipse cx="14" cy="-22" rx="8" ry="10" fill="#b07a3c"` + line + `/><circle cx="14" cy="-22" r="2.5" fill="#4a2f17"/><path d="M18 -30 L30 -46" stroke="#7a4f22" stroke-width="3" stroke-linecap="round"/>`)
	case clsPickpocket:
		b.WriteString(`<path d="M14 -26 L30 -30" stroke="#bfc6cc" stroke-width="3" stroke-linecap="round"/><rect x="11" y="-29" width="4" height="6" fill="#4a2f17"/>`)
	}
	b.WriteString(`</g>`)
}

func backdrop(b *strings.Builder, title, left, right string) {
	b.WriteString(`<defs><radialGradient id="lamp"><stop offset="0" stop-color="#ffd27a" stop-opacity="0.85"/><stop offset="1" stop-color="#ffd27a" stop-opacity="0"/></radialGradient></defs>`)
	b.WriteString(`<rect width="720" height="340" fill="#3a271b"/>`)
	b.WriteString(`<rect y="0" width="720" height="215" fill="#4f3627"/>`)
	for x := 0; x < 720; x += 60 {
		b.WriteString(`<rect x="` + itoa(x) + `" y="0" width="58" height="215" fill="#563b2a"/>`)
	}
	b.WriteString(`<circle cx="120" cy="70" r="70" fill="url(#lamp)"/><circle cx="600" cy="70" r="70" fill="url(#lamp)"/>`)
	b.WriteString(`<circle cx="120" cy="70" r="7" fill="#ffe3a3"/><circle cx="600" cy="70" r="7" fill="#ffe3a3"/>`)
	b.WriteString(`<rect y="215" width="720" height="125" fill="#6b4a31"/>`)
	for y := 230; y < 340; y += 22 {
		b.WriteString(`<rect x="0" y="` + itoa(y) + `" width="720" height="2" fill="#5a3d28"/>`)
	}
	b.WriteString(`<text x="360" y="30" text-anchor="middle" font-family="Georgia, serif" font-size="20" font-weight="bold" fill="#ffe8b0">` + esc(title) + `</text>`)
	b.WriteString(`<text x="20" y="62" font-family="Georgia, serif" font-size="15" font-weight="bold" fill="#ffe8b0">` + esc(short(left)) + `</text>`)
	b.WriteString(`<text x="700" y="62" text-anchor="end" font-family="Georgia, serif" font-size="15" font-weight="bold" fill="#ffe8b0">` + esc(short(right)) + `</text>`)
}

// squadSVG draws a squad lineup (static) for profile and guide pages.
func squadSVG(sq []int, label string) string {
	var s strings.Builder
	w := 90*len(sq) + 40
	s.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(w) + `" height="150" viewBox="0 0 ` + itoa(w) + ` 150">`)
	s.WriteString(`<rect width="` + itoa(w) + `" height="150" rx="12" fill="#4f3627"/><rect y="110" width="` + itoa(w) + `" height="40" fill="#6b4a31"/>`)
	for i, c := range sq {
		x := w - 65 - i*90 // front gnome on the right
		s.WriteString(`<g transform="translate(` + itoa(x) + ` 125)">`)
		gnome(&s, c)
		s.WriteString(`</g><text x="` + itoa(x) + `" y="146" text-anchor="middle" font-family="Verdana, sans-serif" font-size="11" fill="#ffe8b0">` + classes[c].Name + `</text>`)
	}
	if label != "" {
		s.WriteString(`<text x="12" y="20" font-family="Georgia, serif" font-size="13" fill="#ffe8b0">` + esc(label) + `</text>`)
	}
	s.WriteString(`</svg>`)
	return s.String()
}

// gnomeCard draws one class portrait (with its stats) for the draft page.
func gnomeCard(cls int, dim bool) string {
	c := classes[cls]
	var s strings.Builder
	s.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="112" height="156" viewBox="0 0 112 156">`)
	s.WriteString(`<rect width="112" height="156" rx="12" fill="#4f3627"/><rect y="98" width="112" height="58" fill="#6b4a31"/>`)
	s.WriteString(`<g transform="translate(56 110)">`)
	gnome(&s, cls)
	s.WriteString(`</g><text x="56" y="128" text-anchor="middle" font-family="Verdana, sans-serif" font-size="12" font-weight="bold" fill="#ffe8b0">` + c.Name + `</text>`)
	s.WriteString(`<text x="56" y="146" text-anchor="middle" font-family="Verdana, sans-serif" font-size="9" fill="#ffe8b0">` + itoa(c.HP) + ` HP · ` + itoa(c.ATK) + ` ATK · ` + itoa(c.SPD) + ` SPD</text>`)
	s.WriteString(`<text x="8" y="16" font-family="Verdana, sans-serif" font-size="10" fill="#ffd27a">` + c.Role + `</text>`)
	if dim {
		s.WriteString(`<rect width="112" height="156" rx="12" fill="#1a120c" fill-opacity="0.65"/><text x="56" y="74" text-anchor="middle" font-family="Verdana, sans-serif" font-size="11" fill="#ffe8b0">max 2</text>`)
	}
	s.WriteString(`</svg>`)
	return s.String()
}

// short trims a squad name so it fits beside the title.
func short(s string) string {
	r := []rune(s)
	if len(r) > 20 {
		return string(r[:19]) + "…"
	}
	return s
}

func dataURI(svg string) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg))
}

func esc(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "\"", "&quot;")
	return s
}

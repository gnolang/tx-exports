package blindhat

import (
	"encoding/base64"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/design/v1"
)

// Render serves:
//
//	""                           recent rounds
//	round/<id>                   a round
//	api/round/<id>               a round as JSON, hat included, for the app and checkers
//	api/designs                  occasions, designs and awards
//	api/wallet/<address>         a wallet's profile, facts and awards
//	keepsake/<tid>               a keepsake
//	award/<tid>                  an award
//	keepsake|award/<tid>.svg     its picture, for the designs this realm draws
//	keepsake|award/<tid>.json    its metadata, where TokenURI and AwardURI point
//	design/<id>                  a built-in design, with themes.json and preview/<theme>.svg
//	profile/<address>            a wallet's profile and badges
func Render(path string) string {
	if kind, tid, _, ok := design.TokenPath(path); ok {
		return design.Serve(path, self, mustArt(tokenDesign(kind, tid)), KeepsakeInput, AwardInput)
	}
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 2 && parts[0] == "round":
		return renderRound(mustRound(parseID(parts[1])))
	case len(parts) == 3 && parts[0] == "api" && parts[1] == "round":
		return roundJSON(mustRound(parseID(parts[2])))
	case path == "api/designs":
		return designsJSON()
	case len(parts) == 3 && parts[0] == "api" && parts[1] == "wallet":
		return walletJSON(address(parts[2]))
	case len(parts) == 2 && parts[0] == "keepsake":
		r, m := mustKeepsake(parts[1])
		return renderKeepsake(r, m)
	case len(parts) == 2 && parts[0] == "award":
		return renderAward(parts[1])
	case len(parts) >= 2 && parts[0] == "design":
		rest := strings.Join(parts[2:], "/")
		if rest == "" || rest == "themes.json" || strings.HasPrefix(rest, "preview/") {
			return design.Serve(rest, self, mustArt(parts[1]), nil, nil)
		}
	case len(parts) == 2 && parts[0] == "profile":
		return renderProfile(address(parts[1]))
	}
	return "# Not found\n"
}

// tokenDesign is the design a keepsake or award is drawn in.
func tokenDesign(kind, tid string) string {
	if kind == "award" {
		_, h := mustAward(tid)
		return mustAwardKind(h.Key).Design
	}
	r, _ := mustKeepsake(tid)
	return r.Design
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Blind Hat\n\nGift draws nobody can peek at.\n\n## Recent rounds\n\n")
	count := 0
	rounds.ReverseIterate("", "", func(_ string, v any) bool {
		r := wrap(v.(*state))
		b.WriteString("- [" + md(r.Title) + "](:round/" + idStr(r.ID) + "): " + phase(r) + "\n")
		count++
		return count >= 20
	})
	if count == 0 {
		b.WriteString("No rounds yet.\n")
	}
	return b.String()
}

func renderRound(r *round) string {
	var b strings.Builder
	b.WriteString("# " + md(r.Title) + "\n\n")
	b.WriteString("**" + phase(r) + "** · hosted by " + r.Host.String() + "\n\n")
	if r.Rules != "" {
		b.WriteString(md(r.Rules) + "\n\n")
	}
	b.WriteString("| Date | When |\n|---|---|\n")
	b.WriteString("| Register by | " + when(r.RegisterBy) + " |\n")
	b.WriteString("| Draw by | " + when(r.DrawBy) + " |\n")
	b.WriteString("| Exchange day | " + when(r.ExchangeAt) + " |\n")
	if r.RevealAt != 0 {
		b.WriteString("| Reveal night | " + when(r.RevealAt) + " |\n")
	}
	b.WriteString("\nGas pot: " + gnot(r.GasPot) + " · Detective pot: " + gnot(r.DetectivePot) + "\n\n## Members\n\n")
	for _, m := range r.all() {
		line := "- " + md(m.Name)
		switch {
		case m.Out != "":
			line += " (" + m.Out + ")"
		case r.StartedAt != 0 && m.Opened:
			line += " (opened)"
		case !r.done(m):
			line += " (to register)"
		}
		if m.Keepsake != "" {
			line += " · [keepsake](:keepsake/" + m.Keepsake + ")"
		}
		b.WriteString(line + "\n")
	}
	if len(r.flags) > 0 {
		b.WriteString("\n## Flags upheld\n\n")
		for i := range r.flags {
			f := r.flagAt(i)
			b.WriteString("- " + f.Offender.String() + ": " + f.Part + ", flagged by " + f.By.String() + "\n")
		}
	}
	return b.String()
}

func renderKeepsake(r *round, m *member) string {
	path := designPath(r.Design)
	var b strings.Builder
	b.WriteString("# " + md(m.KeptName) + "'s keepsake\n\n")
	b.WriteString("From [" + md(r.Title) + "](:round/" + idStr(r.ID) + "), in the " + md(r.Design) + " design.\n\n")
	b.WriteString("Held by " + m.Addr.String() + ". Keepsakes cannot be traded.\n\n")
	if charms := r.charms(m); len(charms) > 0 {
		b.WriteString("Charms: " + strings.Join(charms, ", ") + "\n\n")
	}
	b.WriteString("[Picture](" + linkTo(path, "keepsake/"+m.Keepsake+".svg") + ")\n")
	return b.String()
}

func renderAward(tid string) string {
	who, h := mustAward(tid)
	a := mustAwardKind(h.Key)
	var b strings.Builder
	b.WriteString("# " + md(a.Label) + "\n\n")
	b.WriteString("A Blind Hat award held by [" + who.String() + "](:profile/" + who.String() + "), issued " + when(h.At) + ". Awards cannot be traded.\n\n")
	b.WriteString("[Picture](" + linkTo(designPath(a.Design), "award/"+tid+".svg") + ")\n")
	return b.String()
}

// linkTo is a gnoweb link to path in realm pkg: relative when it is this realm.
func linkTo(pkg, path string) string {
	if pkg == self {
		return ":" + path
	}
	return "/" + strings.TrimPrefix(pkg, "gno.land/") + ":" + path
}

func renderProfile(who address) string {
	if !who.IsValid() {
		return "# Not a wallet address\n"
	}
	p := profileOf(who)
	s := readStats(who)
	var b strings.Builder
	name := p.Nickname
	if name == "" {
		name = who.String()
	}
	b.WriteString("# " + md(name) + "\n\n")
	if p.Wishlist != "" {
		b.WriteString(md(p.Wishlist) + "\n\n")
	}
	b.WriteString("- Rounds hosted: " + strconv.Itoa(s.Hosted) + "\n")
	b.WriteString("- Rounds finished as host: " + strconv.Itoa(s.Finished) + "\n")
	b.WriteString("- Flags upheld: " + strconv.Itoa(s.Watchdog) + "\n")
	b.WriteString("- Rounds sparked: " + strconv.Itoa(s.Spark) + "\n")
	b.WriteString("- Keepsakes: " + strconv.Itoa(s.Kept) + "\n")
	b.WriteString("- Santas named: " + strconv.Itoa(s.Detective) + "\n")
	if l := perkLevel(s); l != "" {
		b.WriteString("\nHost level: **" + l + "**\n")
	}
	if held := heldBy(who); len(held) > 0 {
		b.WriteString("\n## Awards\n\n")
		for _, h := range held {
			a, _ := awardKindOf(h.Key)
			b.WriteString("- [" + md(a.Label) + "](:award/" + awardID(who, h.Key) + ")\n")
		}
	}
	return b.String()
}

// phase names where a round stands.
func phase(r *round) string {
	now := time.Now().Unix()
	switch {
	case r.Cancelled:
		return "Cancelled"
	case r.waiting:
		return "Winding back"
	case r.StartedAt == 0 && now <= r.RegisterBy:
		return "Registering"
	case r.StartedAt == 0:
		return "Waiting to start"
	case r.RoundSeed == "":
		return "Opening"
	case now < r.ExchangeAt:
		return "Drawn"
	case r.RevealAt != 0 && now < r.RevealAt:
		return "Guessing"
	case now < r.end():
		return "Revealing"
	}
	return "Finished"
}

func roundJSON(r *round) string {
	j := design.NewJSON()
	j.Open('{')
	j.U("id", r.ID)
	j.Plain("host", r.Host.String())
	j.S("occasion", r.Occasion)
	j.S("design", r.Design)
	j.S("theme", r.Theme)
	j.S("designPath", designPath(r.Design))
	j.S("title", r.Title)
	j.S("rules", r.Rules)
	j.I("registerBy", r.RegisterBy)
	j.I("drawBy", r.DrawBy)
	j.I("exchangeAt", r.ExchangeAt)
	j.I("revealAt", r.RevealAt)
	j.I("starter", r.Starter)
	j.Plain("referrer", r.Referrer.String())
	j.I("createdAt", r.CreatedAt)
	j.B("cancelled", r.Cancelled)
	j.I("gasPot", r.GasPot)
	j.I("relayFee", relayFee)
	j.I("detectivePot", r.DetectivePot)
	j.I("startedAt", r.StartedAt)
	j.Plain("roundSeed", hex.EncodeToString([]byte(r.RoundSeed)))
	j.B("refunded", r.Refunded)
	j.S("phase", phase(r))
	j.U("step", uint64(r.step))
	j.U("redraws", uint64(r.redraws))
	j.I("mixFrom", int64(r.mixFrom))
	j.B("waiting", r.waiting)
	j.Plain("want", hex.EncodeToString([]byte(r.want)))
	j.I("lastChange", r.lastChange)
	j.Plain("hatHash", hex.EncodeToString([]byte(r.hatHash)))
	j.Plain("hat", base64.StdEncoding.EncodeToString(r.hat))

	j.Key("invited")
	j.Open('[')
	for k, v := range r.invited {
		j.Open('{')
		j.S("addr", k)
		j.S("via", v)
		j.Close('}')
	}
	j.Close(']')

	j.Key("links")
	j.Open('[')
	for k, v := range r.links {
		j.Open('{')
		j.Plain("key", hex.EncodeToString([]byte(k)))
		j.S("state", v)
		j.Close('}')
	}
	j.Close(']')

	j.Key("requests")
	j.Open('[')
	for k := range r.requests {
		q := r.request(address(k))
		j.Open('{')
		j.Plain("addr", q.Addr.String())
		j.S("name", q.Name)
		j.Plain("link", hex.EncodeToString([]byte(q.Link)))
		j.S("status", q.Status)
		j.Plain("relayer", q.Relayer.String())
		j.I("at", q.At)
		j.Close('}')
	}
	j.Close(']')

	j.Key("members")
	j.Open('[')
	for _, m := range r.all() {
		j.Open('{')
		j.Plain("addr", m.Addr.String())
		j.S("name", m.Name)
		j.S("wish", m.Wish)
		j.Plain("x", hex.EncodeToString([]byte(m.X)))
		j.Plain("y", hex.EncodeToString([]byte(m.Y)))
		j.Plain("saltHash", hex.EncodeToString([]byte(m.SaltHash)))
		j.Plain("salt", hex.EncodeToString([]byte(m.Salt)))
		j.I("joinPos", int64(m.joinPos))
		j.I("mixPos", int64(m.mixPos))
		j.B("done", m.Out == "" && r.done(m))
		j.B("owesMix", m.Out == "" && r.owesMix(m))
		j.S("out", m.Out)
		j.B("asked", m.Asked)
		j.B("opened", m.Opened)
		j.Plain("pieces", hex.EncodeToString([]byte(m.Pieces)))
		j.I("openHeight", m.OpenedAt)
		j.Plain("guess", m.Guess.String())
		j.I("card", int64(m.Card))
		j.S("keepsake", m.Keepsake)
		j.S("keptName", m.KeptName)
		j.I("keptAt", m.KeptAt)
		j.B("claimed", m.Claimed)
		j.Close('}')
	}
	j.Close(']')

	j.Key("live")
	changesJSON(j, r.liveChanges())
	j.Key("history")
	changesJSON(j, r.historyChanges())

	j.Key("flags")
	j.Open('[')
	for i := range r.flags {
		f := r.flagAt(i)
		j.Open('{')
		j.Plain("by", f.By.String())
		j.Plain("offender", f.Offender.String())
		j.S("part", f.Part)
		j.I("time", f.Time)
		j.Close('}')
	}
	j.Close(']')

	j.Key("winners")
	j.Open('[')
	for _, w := range r.winners {
		j.Item(w.String())
	}
	j.Close(']')
	j.B("prizeFixed", r.prizeFixed)
	j.I("share", r.share)
	j.Close('}')
	return j.String()
}

// walletJSON is a wallet's profile, facts and awards, with the launch awards
// its record lets it claim.
func walletJSON(who address) string {
	if !who.IsValid() {
		panic("Not a wallet address.")
	}
	p := profileOf(who)
	j := design.NewJSON()
	j.Open('{')
	j.Plain("addr", who.String())
	j.S("nickname", p.Nickname)
	j.S("wishlist", p.Wishlist)
	j.Key("facts")
	j.Open('{')
	for _, f := range Facts(who) {
		j.I(f.Key, int64(f.Value))
	}
	j.Close('}')
	j.Key("awards")
	j.Open('[')
	for _, h := range heldBy(who) {
		a, _ := awardKindOf(h.Key)
		j.Open('{')
		j.S("key", h.Key)
		j.S("label", a.Label)
		j.S("token", awardID(who, h.Key))
		j.S("designPath", designPath(a.Design))
		j.S("name", h.Name)
		j.I("at", h.At)
		j.Close('}')
	}
	j.Close(']')
	j.Key("claimable")
	j.Open('[')
	for _, k := range claimable(who) {
		j.Item(k)
	}
	j.Close(']')
	j.Close('}')
	return j.String()
}

func changesJSON(j *design.JSON, cs []*change) {
	j.Open('[')
	for _, c := range cs {
		j.Open('{')
		j.U("step", uint64(c.Step))
		j.U("redraws", uint64(c.Redraws))
		j.S("kind", c.Kind)
		j.Plain("who", c.Who.String())
		j.Plain("before", hex.EncodeToString([]byte(c.Before)))
		j.Plain("after", hex.EncodeToString([]byte(c.After)))
		j.Plain("proof", hex.EncodeToString([]byte(c.Proof)))
		j.I("height", c.Height)
		j.I("time", c.Time)
		j.Close('}')
	}
	j.Close(']')
}

// md escapes text people typed so it cannot add links, images or markup.
func md(s string) string {
	var b strings.Builder
	for _, c := range s {
		if strings.ContainsRune("\\`*_{}[]()<>#+-.!|~", c) {
			b.WriteByte('\\')
		}
		if c == '\n' || c == '\r' {
			b.WriteByte(' ')
			continue
		}
		b.WriteRune(c)
	}
	return b.String()
}

func when(t int64) string { return time.Unix(t, 0).UTC().Format("2006-01-02 15:04 UTC") }

func gnot(ugnot int64) string {
	whole := strconv.FormatInt(ugnot/1_000_000, 10)
	frac := strconv.FormatInt(ugnot%1_000_000+1_000_000, 10)[1:]
	return whole + "." + frac + " GNOT"
}

func parseID(s string) uint64 {
	id, err := strconv.ParseUint(s, 10, 64)
	if err != nil {
		panic("Not a round id.")
	}
	return id
}

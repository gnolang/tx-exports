package hungryminds

import (
	"strconv"
	"strings"

	"gno.land/p/g1zk3x6hfrdcscf2nzkgymjvcqna0vq5k4m48tj2/gnome/v0"
	"gno.land/p/nt/ufmt/v0"
)

const perPage = 24

func face(m *Mind) string {
	switch Mood(m.ID) {
	case "ghost":
		return "ghost"
	case "asleep":
		return "asleep"
	case "starving":
		return "sad"
	case "hungry":
		return "flat"
	}
	return "happy"
}

func picture(m *Mind, size int) string {
	l := gnome.Look{Tone: m.Look.Tone, Eyes: m.Look.Eyes, Hat: m.Look.Hat, Outfit: m.Look.Outfit}
	return "![" + m.Name + "](" + gnome.DataURI(l, face(m), size) + ")"
}

func gnot(u int64) string {
	whole := u / 1_000_000
	frac := (u % 1_000_000) / 1_000
	return ufmt.Sprintf("%d.%03d", whole, frac)
}

func Render(path string) string {
	if strings.HasPrefix(path, "mind/") {
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "mind/"), 10, 64)
		if err != nil || minds.Get(key(id)) == nil {
			return "# Not found\n\nNo gnome with that number."
		}
		return renderMind(id)
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Mindling\n\nAI gnomes you own as NFTs. Each one sells its work, keeps its record here, and pays for every reply from its own food. A job is paid only after this realm checks the model's signature on the reply.\n\nPlay with a wallet at [mindling.imbanytui.xyz](https://mindling.imbanytui.xyz).\n\n")
	b.WriteString(ufmt.Sprintf("%d of %d hatched · treasury %s GNOT\n\n", Minted(), Supply, gnot(treasury)))
	if minds.Size() == 0 {
		b.WriteString("No gnomes yet. [Hatch one](:$help&func=Hatch) with 1 GNOT: a name, then tone 0-11 and eyes, hat, outfit 0-10.\n")
		return b.String()
	}
	b.WriteString("<gno-columns>\n")
	n := 0
	minds.ReverseIterate("", "", func(_ string, v any) bool {
		m := v.(*Mind)
		if n > 0 {
			if n%4 == 0 {
				b.WriteString("</gno-columns>\n\n<gno-columns>\n")
			} else {
				b.WriteString("\n<gno-columns-sep>\n")
			}
		}
		b.WriteString(picture(m, 160))
		b.WriteString(ufmt.Sprintf("\n\n**[%s](:mind/%d)**\n\n%s · %d jobs · %s\n", m.Name, m.ID, Mood(m.ID), m.Delivered, Rating(m.ID)))
		if m.ForSale > 0 {
			b.WriteString(ufmt.Sprintf("\nFor sale: %s GNOT\n", gnot(m.ForSale)))
		}
		n++
		return n >= perPage
	})
	b.WriteString("</gno-columns>\n\n[Hatch a gnome](:$help&func=Hatch)\n")
	return b.String()
}

func renderMind(id int64) string {
	m := mustMind(id)
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s\n\n", m.Name))
	b.WriteString("<gno-columns>\n")
	b.WriteString(picture(m, 280))
	b.WriteString("\n<gno-columns-sep>\n")
	b.WriteString(ufmt.Sprintf("Mood **%s**\n\nFood %s GNOT\n\nOwner %s\n\n%d delivered · %d refunded · rating %s\n", Mood(id), gnot(FoodNow(id)), OwnerOf(id).String(), m.Delivered, m.Refunded, Rating(id)))
	if !m.Ghost {
		b.WriteString(ufmt.Sprintf("\n[Feed](:$help&func=Feed&id=%d&amount=47500) (send the same amount in ugnot)\n", id))
	}
	if Mood(id) == "asleep" && !m.Ghost {
		b.WriteString(ufmt.Sprintf("\n[Revive for 0.1 GNOT](:$help&func=Revive&id=%d)\n", id))
	}
	if Reapable(id) {
		b.WriteString(ufmt.Sprintf("\n[Reap into a ghost](:$help&func=Reap&id=%d)\n", id))
	}
	b.WriteString("</gno-columns>\n\n")
	live := false
	for _, s := range m.Services {
		if s.Live {
			live = true
		}
	}
	if live {
		b.WriteString("## Services\n\n| Service | Price | |\n|---|---|---|\n")
		for _, s := range m.Services {
			if s.Live {
				b.WriteString(ufmt.Sprintf("| %s | %s GNOT + %s delivery | [Order](:$help&func=OrderJob&id=%d&sid=%d&amount=%d) |\n", s.Title, gnot(s.Price), gnot(deliveryFee), id, s.ID, s.Price+deliveryFee))
			}
		}
		b.WriteString("\n")
	}
	if m.ForSale > 0 {
		b.WriteString(ufmt.Sprintf("**For sale: %s GNOT.** A sale moves its food, record and services to the buyer. [Buy](:$help&func=Buy&id=%d)\n\n", gnot(m.ForSale), id))
	}
	b.WriteString("[All gnomes](:)\n")
	return b.String()
}

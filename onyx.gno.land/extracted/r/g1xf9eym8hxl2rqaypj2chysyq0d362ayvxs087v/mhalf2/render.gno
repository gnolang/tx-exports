package mhalf2

import (
	"strings"
	"time"

)

// Render is the gnoweb version of the app:
//
//	""          all hackathons
//	"h/0"       one hackathon
//	"h/0/p/3"   one project and its feedback
//	"cat/7"     one cat
func Render(path string) string { panic("stub") }

func findHack(s string) *hack { panic("stub") }

func renderHome() string { panic("stub") }

func utc(at int64) string { return time.Unix(at, 0).UTC().Format("2 Jan 2006 15:04") }

func (h *hack) stage() string { panic("stub") }

func (h *hack) render() string { panic("stub") }

func (h *hack) projectLink(p *project) string { panic("stub") }

func (h *hack) renderProject(p *project) string { panic("stub") }

func (c *cat) render() string { panic("stub") }

func gnot(amount int64) string { panic("stub") }

// planets, by the sky their cats are born under. See skyOf.
var planets = []string{"Litterbox Prime, the daily one", "Yarnia, the weekly one", "Kibble Major, the monthly one", "none: born on the ship, at a special event"}

var selfPath string // set on deploy; links follow the realm wherever it lives

func home() string { return strings.TrimPrefix(selfPath, "gno.land") }

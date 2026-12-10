package noren

import (
	"strings"
)

// Link is one entry in a page's link list.
type Link struct {
	Label string
	URL   string
	// Group is the heading the link sits under ("" for the top of the list).
	// Links with the same group are drawn together, in list order.
	Group string
	// Archived links stay stored, for the owner to bring back, but are not
	// shown on the page.
	Archived bool
}

// Profile is what a home realm stores about its owner. A home realm keeps
// each field as a string slot (see SlotKeys) and rebuilds the Profile with
// FromSlots when it renders.
type Profile struct {
	Name   string
	Bio    string
	Avatar string
	Theme  string
	Links  []Link
	Social []Social
	Layout string
}

// Slot keys used by home realms. A slot holds one encoded field.
const (
	SlotName   = "name"
	SlotBio    = "bio"
	SlotAvatar = "avatar"
	SlotTheme  = "theme"
	SlotLinks  = "links"
	SlotSocial = "social"
	SlotLayout = "layout"
)

// SlotKeys lists every slot a home realm accepts, in a stable order.
func SlotKeys() []string {
	return []string{SlotName, SlotBio, SlotAvatar, SlotTheme, SlotLinks, SlotSocial, SlotLayout}
}

// Validate checks every field against the shared limits.
func (p Profile) Validate() error {
	if err := CheckLine(p.Name, MaxNameLen); err != nil {
		return err
	}
	if err := CheckOptionalLine(p.Bio, MaxBioLen); err != nil {
		return err
	}
	if err := CheckAvatar(p.Avatar); err != nil {
		return err
	}
	if p.Theme != "" {
		if _, err := ThemeByKey(p.Theme); err != nil {
			return err
		}
	}
	if err := CheckLayout(p.Layout); err != nil {
		return err
	}
	if err := checkSocials(p.Social); err != nil {
		return err
	}
	return checkLinks(p.Links)
}

func checkLink(l Link) error {
	if err := CheckLine(l.Label, MaxLabelLen); err != nil {
		return err
	}
	if err := CheckOptionalLine(l.Group, MaxGroupLen); err != nil {
		return err
	}
	return CheckURL(l.URL)
}

func checkLinks(links []Link) error {
	if len(links) > MaxLinks {
		return ErrTooMany
	}
	for _, l := range links {
		if err := checkLink(l); err != nil {
			return err
		}
	}
	return nil
}

// archivedFlag marks an archived link in the stored form.
const archivedFlag = "archived"

// EncodeLinks stores a link list in one slot, one link per line. A plain link
// is "label<TAB>url", the noren/v0 form. A link with a group or archived is
// "label<TAB>url<TAB>group<TAB>flags", where flags is "" or "archived".
// Validation guarantees no field contains a tab or a line break.
func EncodeLinks(links []Link) string {
	parts := make([]string, 0, len(links))
	for _, l := range links {
		line := l.Label + "\t" + l.URL
		if l.Group != "" || l.Archived {
			flags := ""
			if l.Archived {
				flags = archivedFlag
			}
			line += "\t" + l.Group + "\t" + flags
		}
		parts = append(parts, line)
	}
	return strings.Join(parts, "\n")
}

// DecodeLinks reverses EncodeLinks and validates the result. It also reads
// the noren/v0 form, so a page carries its links across.
func DecodeLinks(s string) ([]Link, error) {
	if s == "" {
		return nil, nil
	}
	lines := strings.Split(s, "\n")
	if len(lines) > MaxLinks {
		return nil, ErrTooMany
	}
	links := make([]Link, 0, len(lines))
	for _, line := range lines {
		f := strings.Split(line, "\t")
		switch len(f) {
		case 2:
			links = append(links, Link{Label: f[0], URL: f[1]})
		case 4:
			if f[3] != "" && f[3] != archivedFlag {
				return nil, ErrBadURL
			}
			links = append(links, Link{Label: f[0], URL: f[1], Group: f[2], Archived: f[3] == archivedFlag})
		default:
			return nil, ErrBadURL
		}
	}
	if err := checkLinks(links); err != nil {
		return nil, err
	}
	return links, nil
}

// CheckSlot validates the value a home realm is asked to store under key.
func CheckSlot(key, value string) error {
	switch key {
	case SlotName:
		return CheckLine(value, MaxNameLen)
	case SlotBio:
		return CheckOptionalLine(value, MaxBioLen)
	case SlotAvatar:
		return CheckAvatar(value)
	case SlotTheme:
		if value == "" {
			return nil
		}
		_, err := ThemeByKey(value)
		return err
	case SlotLinks:
		_, err := DecodeLinks(value)
		return err
	case SlotSocial:
		_, err := DecodeSocials(value)
		return err
	case SlotLayout:
		return CheckLayout(value)
	}
	return ErrUnknownSlot
}

// FromSlots rebuilds a Profile from the slot values, skipping any value that
// no longer validates, so a page always renders.
func FromSlots(name, bio, avatar, theme, links, social, layout string) Profile {
	p := Profile{Name: name, Bio: bio, Avatar: avatar, Theme: theme, Layout: layout}
	if CheckLine(p.Name, MaxNameLen) != nil {
		p.Name = ""
	}
	if CheckOptionalLine(p.Bio, MaxBioLen) != nil {
		p.Bio = ""
	}
	if CheckAvatar(p.Avatar) != nil {
		p.Avatar = ""
	}
	if CheckLayout(p.Layout) != nil {
		p.Layout = ""
	}
	if decoded, err := DecodeLinks(links); err == nil {
		p.Links = decoded
	}
	if decoded, err := DecodeSocials(social); err == nil {
		p.Social = decoded
	}
	return p
}

// VisibleLinks returns the links shown on the page: every link not archived,
// in list order.
func VisibleLinks(links []Link) []Link {
	out := make([]Link, 0, len(links))
	for _, l := range links {
		if !l.Archived {
			out = append(out, l)
		}
	}
	return out
}

// LinkGroup is a heading and the visible links under it.
type LinkGroup struct {
	Name  string // "" for links without a group
	Links []Link
}

// GroupLinks gathers visible links into groups: links without a group come
// first, then each group in the order its first link appears.
func GroupLinks(links []Link) []LinkGroup {
	var groups []LinkGroup
	index := map[string]int{}
	for _, l := range VisibleLinks(links) {
		i, ok := index[l.Group]
		if !ok {
			i = len(groups)
			index[l.Group] = i
			groups = append(groups, LinkGroup{Name: l.Group})
		}
		groups[i].Links = append(groups[i].Links, l)
	}
	// Move the ungrouped links to the front, keeping the other order.
	if i, ok := index[""]; ok && i != 0 {
		top := groups[i]
		copy(groups[1:i+1], groups[0:i])
		groups[0] = top
	}
	return groups
}

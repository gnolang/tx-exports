package noren

import (
	"strings"
)

// Link is one entry in a page's link list.
type Link struct {
	Label string
	URL   string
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
}

// Slot keys used by home realms. A slot holds one encoded field.
const (
	SlotName   = "name"
	SlotBio    = "bio"
	SlotAvatar = "avatar"
	SlotTheme  = "theme"
	SlotLinks  = "links"
)

// SlotKeys lists every slot a home realm accepts, in a stable order.
func SlotKeys() []string {
	return []string{SlotName, SlotBio, SlotAvatar, SlotTheme, SlotLinks}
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
	return checkLinks(p.Links)
}

func checkLinks(links []Link) error {
	if len(links) > MaxLinks {
		return ErrTooMany
	}
	for _, l := range links {
		if err := CheckLine(l.Label, MaxLabelLen); err != nil {
			return err
		}
		if err := CheckURL(l.URL); err != nil {
			return err
		}
	}
	return nil
}

// EncodeLinks stores a link list in one slot: one link per line, the label and
// URL separated by a tab. Validation guarantees neither contains either byte.
func EncodeLinks(links []Link) string {
	parts := make([]string, 0, len(links))
	for _, l := range links {
		parts = append(parts, l.Label+"\t"+l.URL)
	}
	return strings.Join(parts, "\n")
}

// DecodeLinks reverses EncodeLinks and validates the result.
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
		label, url, ok := strings.Cut(line, "\t")
		if !ok {
			return nil, ErrBadURL
		}
		links = append(links, Link{Label: label, URL: url})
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
	}
	return ErrUnknownSlot
}

// FromSlots rebuilds a Profile from the five slot values, skipping any value
// that no longer validates, so a page always renders.
func FromSlots(name, bio, avatar, theme, links string) Profile {
	p := Profile{Name: name, Bio: bio, Avatar: avatar, Theme: theme}
	if CheckLine(p.Name, MaxNameLen) != nil {
		p.Name = ""
	}
	if CheckOptionalLine(p.Bio, MaxBioLen) != nil {
		p.Bio = ""
	}
	if CheckAvatar(p.Avatar) != nil {
		p.Avatar = ""
	}
	if decoded, err := DecodeLinks(links); err == nil {
		p.Links = decoded
	}
	return p
}

package fieldproof

import (
	"strconv"
	"strings"

)

type Observer struct {
	Name                string
	Affiliation         string
	Observations        int
	AttestationsReceived int
}

type Observation struct {
	Observer    address
	Category    string
	Title       string
	Region      string
	Value       string
	Unit        string
	DataHash    string
	Attestations int
}

var (
	observers         map[address]*Observer
	observerList      []address
	observations      map[int]*Observation
	attested          map[string]bool
	nextID            int = 1
	totalObservers    int
	totalObservations int
	totalAttestations int
)

func init() {
	observers = make(map[address]*Observer)
	observations = make(map[int]*Observation)
	attested = make(map[string]bool)
}

func RegisterObserver(cur realm, name, affiliation string) {
	registerObserver(cur.Previous().Address(), name, affiliation)
}

func registerObserver(caller address, name, affiliation string) {
	if _, exists := observers[caller]; exists {
		panic("already registered")
	}
	if len(name) < 1 || len(name) > 48 {
		panic("name length must be 1-48")
	}
	if len(affiliation) > 80 {
		panic("affiliation too long")
	}
	observers[caller] = &Observer{Name: name, Affiliation: affiliation}
	observerList = append(observerList, caller)
	totalObservers++
}

func RecordObservation(cur realm, category, title, region, value, unit, dataHash string) int {
	return recordObservation(cur.Previous().Address(), category, title, region, value, unit, dataHash)
}

func recordObservation(caller address, category, title, region, value, unit, dataHash string) int {
	obs, exists := observers[caller]
	if !exists {
		panic("caller not registered")
	}
	if !isCategoryValid(category) {
		panic("invalid category")
	}
	if len(title) < 1 || len(title) > 80 {
		panic("title length must be 1-80")
	}
	if len(dataHash) < 8 || len(dataHash) > 128 {
		panic("dataHash length must be 8-128")
	}
	id := nextID
	observations[id] = &Observation{
		Observer:    caller,
		Category:    category,
		Title:       title,
		Region:      region,
		Value:       value,
		Unit:        unit,
		DataHash:    dataHash,
	}
	nextID++
	totalObservations++
	obs.Observations++
	return id
}

func AttestObservation(cur realm, id int, note string) {
	attestObservation(cur.Previous().Address(), id, note)
}

func attestObservation(caller address, id int, note string) {
	if _, exists := observers[caller]; !exists {
		panic("caller not registered")
	}
	obs, exists := observations[id]
	if !exists {
		panic("observation not found")
	}
	if obs.Observer == caller {
		panic("cannot attest own observation")
	}
	key := strconv.Itoa(id) + ":" + caller.String()
	if attested[key] {
		panic("already attested")
	}
	if len(note) > 120 {
		panic("note too long")
	}
	attested[key] = true
	obs.Attestations++
	observers[obs.Observer].AttestationsReceived++
	totalAttestations++
}

func isCategoryValid(cat string) bool {
	switch cat {
	case "nodule_count", "soil_nitrogen", "soil_ph", "soil_moisture", "biomass", "other":
		return true
	}
	return false
}

func ObserverInfo(addr address) string {
	o, exists := observers[addr]
	if !exists {
		return "not registered"
	}
	return strings.Join([]string{
		"Name: " + sanitizeInline(o.Name),
		"Affiliation: " + sanitizeInline(o.Affiliation),
		"Observations: " + strconv.Itoa(o.Observations),
		"Attestations received: " + strconv.Itoa(o.AttestationsReceived),
	}, "\n")
}

func ObservationInfo(id int) string {
	o, exists := observations[id]
	if !exists {
		return "not found"
	}
	return strings.Join([]string{
		"ID: " + strconv.Itoa(id),
		"Observer: " + o.Observer.String(),
		"Category: " + o.Category, // category is allowlist-validated at write time, safe to render raw
		"Title: " + sanitizeInline(o.Title),
		"Region: " + sanitizeInline(o.Region),
		"Value: " + sanitizeInline(o.Value),
		"Unit: " + sanitizeInline(o.Unit),
		"DataHash: " + sanitizeInline(o.DataHash),
		"Attestations: " + strconv.Itoa(o.Attestations),
	}, "\n")
}

func Stats() string {
	return "Observers: " + strconv.Itoa(totalObservers) +
		"\nObservations: " + strconv.Itoa(totalObservations) +
		"\nAttestations: " + strconv.Itoa(totalAttestations)
}

type observerEntry struct {
	addr    address
	name    string
	obs     int
	attRcv  int
}

func TopObservers() string {
	entries := make([]observerEntry, len(observerList))
	for i, a := range observerList {
		o := observers[a]
		entries[i] = observerEntry{a, o.Name, o.Observations, o.AttestationsReceived}
	}
	for i := 0; i < len(entries)-1; i++ {
		for j := i + 1; j < len(entries); j++ {
			if entries[i].attRcv < entries[j].attRcv ||
				(entries[i].attRcv == entries[j].attRcv && entries[i].obs < entries[j].obs) ||
				(entries[i].attRcv == entries[j].attRcv && entries[i].obs == entries[j].obs &&
					entries[i].addr.String() > entries[j].addr.String()) {
				entries[i], entries[j] = entries[j], entries[i]
			}
		}
	}
	max := len(entries)
	if max > 10 {
		max = 10
	}
	lines := make([]string, max)
	for i := 0; i < max; i++ {
		e := entries[i]
		lines[i] = strconv.Itoa(i+1) + ". " + sanitizeInline(e.name) + " (" + e.addr.String() + ") - " +
			strconv.Itoa(e.attRcv) + " attestations, " + strconv.Itoa(e.obs) + " observations"
	}
	return strings.Join(lines, "\n")
}

func RecentObservations() string {
	if nextID <= 1 {
		return ""
	}
	lines := []string{}
	count := 0
	for id := nextID - 1; id >= 1 && count < 10; id-- {
		o, exists := observations[id]
		if !exists {
			continue
		}
		lines = append(lines, "#"+strconv.Itoa(id)+" ["+o.Category+"] "+
			sanitizeInline(o.Title)+" by "+o.Observer.String()+" - "+
			sanitizeInline(o.Value)+" "+sanitizeInline(o.Unit)+
			" ("+strconv.Itoa(o.Attestations)+" attestations)")
		count++
	}
	return strings.Join(lines, "\n")
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# FieldProof — Field Observation Registry\n\n")
	b.WriteString("A decentralized registry for field observations in nitrogen-fixation and soil research.\n")
	b.WriteString("Record, share, and attest real-world measurements with confidence.\n\n")
	b.WriteString("## Stats\n")
	b.WriteString(Stats())
	b.WriteString("\n\n## Top Observers\n")
	b.WriteString(TopObservers())
	b.WriteString("\n\n## Recent Observations\n")
	b.WriteString(RecentObservations())
	b.WriteString("\n\n## How to use\n")
	b.WriteString("- `RegisterObserver(cur realm, name, affiliation string)`\n")
	b.WriteString("- `RecordObservation(cur realm, category, title, region, value, unit, dataHash string) int`\n")
	b.WriteString("- `AttestObservation(cur realm, id int, note string)`\n")
	return b.String()
}

// sanitizeInline strips markdown control characters from user-supplied
// strings before they are rendered, so stored text cannot break the
// gnoweb board layout or inject headings/links.
func sanitizeInline(s string) string {
	return strings.Map(func(r rune) rune {
		switch r {
		case '#', '*', '_', '`', '[', ']', '<', '>', '|', '\n', '\r':
			return -1
		}
		return r
	}, s)
}

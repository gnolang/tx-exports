// Package directory lists worlds, guest rooms, and campaigns.
// The operator registers worlds and campaigns. A guest room registers itself,
// and the directory stores that caller's package path.
// kind is world, guest, or campaign. Campaigns are listed here so a later
// campaign realm can be named without changing this package.
package directory

import (
	"strings"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/page/v1"
)

const (
	KindWorld    = "world"
	KindGuest    = "guest"
	KindCampaign = "campaign"

	// packagePath is this realm. scripts/prepare-realms rewrites the publisher.
	packagePath = "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/directory/v1"
)

type worldEntry struct {
	name   string
	status string
	lobby  string
	record string
	hub    string
}

type guestEntry struct {
	world  string
	title  string
	hidden bool
}

type campaignEntry struct {
	name   string
	status string
	path   string
}

var (
	worlds      avl.Tree
	guests      avl.Tree
	guestWorlds avl.Tree // world -> visible paths
	campaigns   avl.Tree
)

// RegisterWorld adds a world. The operator calls it directly.
func RegisterWorld(cur realm, id, name, status, lobby, record, hub string) {
	requireOperator(cur)
	validID(id)
	if campaigns.Has(id) {
		panic("That id is already used.")
	}
	if worlds.Has(id) {
		panic("That world is already registered.")
	}
	worlds.Set(id, worldFields(name, status, lobby, record, hub))
}

// UpdateWorld replaces a world's name, status, and realm paths.
func UpdateWorld(cur realm, id, name, status, lobby, record, hub string) {
	requireOperator(cur)
	existing, ok := worlds.Get(id).(worldEntry)
	if !ok {
		panic("That world is not registered.")
	}
	if existing.lobby != lobby || existing.record != record || existing.hub != hub {
		panic("Register a new world id for a different deployment.")
	}
	worlds.Set(id, worldFields(name, status, lobby, record, hub))
}

// RegisterGuestRoom lists the calling realm under a world.
// A wallet cannot call this. The stored path is the caller's package path.
func RegisterGuestRoom(cur realm, world, title string) {
	if !cur.IsCurrent() {
		panic("A guest room registers itself.")
	}
	prev := cur.Previous()
	if !prev.IsCode() || prev.IsEphemeral() || prev.PkgPath() == "" {
		panic("A guest room registers itself.")
	}
	if !worlds.Has(world) {
		panic("Register for a world that exists.")
	}
	validText(title, "Use a plain title.")
	path := prev.PkgPath()
	if existing, ok := guests.Get(path).(guestEntry); ok {
		if existing.hidden {
			panic("That room is hidden.")
		}
		if existing.world != world {
			panic("That room is already listed.")
		}
		existing.title = title
		guests.Set(path, existing)
		return
	}
	guests.Set(path, guestEntry{world: world, title: title})
	tree, _ := guestWorlds.Get(world).(*avl.Tree)
	if tree == nil {
		tree = avl.NewTree()
		guestWorlds.Set(world, tree)
	}
	tree.Set(path, true)
}

// HideGuestRoom drops a guest room from the public list. The room itself is unchanged.
func HideGuestRoom(cur realm, path string) {
	requireOperator(cur)
	entry, ok := guests.Get(path).(guestEntry)
	if !ok {
		panic("That guest room is not registered.")
	}
	entry.hidden = true
	guests.Set(path, entry)
	if tree, ok := guestWorlds.Get(entry.world).(*avl.Tree); ok {
		tree.Remove(path)
	}
}

// RegisterCampaign lists a campaign realm. The operator calls it directly.
func RegisterCampaign(cur realm, id, name, status, path string) {
	requireOperator(cur)
	validID(id)
	if worlds.Has(id) || campaigns.Has(id) {
		panic("That id is already used.")
	}
	campaigns.Set(id, campaignFields(name, status, path))
}

// UpdateCampaign replaces a campaign's name, status, and realm path.
func UpdateCampaign(cur realm, id, name, status, path string) {
	requireOperator(cur)
	if !campaigns.Has(id) {
		panic("That campaign is not registered.")
	}
	campaigns.Set(id, campaignFields(name, status, path))
}

// Worlds returns every world as a JSON array, in id order.
func Worlds() string {
	return joinJSON(func(add func(string)) {
		worlds.Iterate("", "", func(key string, value any) bool {
			entry := value.(worldEntry)
			add(`{"kind":"` + KindWorld + `","id":"` + key + `","name":"` + entry.name +
				`","status":"` + entry.status + `","lobby":"` + entry.lobby +
				`","record":"` + entry.record + `","hub":"` + entry.hub + `"}`)
			return false
		})
	})
}

// GuestRooms returns the first page for older readers.
func GuestRooms(world string) string { return GuestRoomsPage(world, 0, 50) }

// GuestRoomsPage returns up to 50 visible guest rooms for a world, in path order.
func GuestRoomsPage(world string, offset, limit int) string {
	if offset < 0 || limit < 1 || limit > 50 {
		panic("Use a non-negative offset and a limit between 1 and 50.")
	}
	return joinJSON(func(add func(string)) {
		eachGuest(world, offset, limit, func(path string, entry guestEntry) {
			add(`{"kind":"` + KindGuest + `","world":"` + entry.world + `","path":"` + path +
				`","title":"` + entry.title + `"}`)
		})
	})
}

func eachGuest(world string, offset, limit int, visit func(string, guestEntry)) {
	tree, _ := guestWorlds.Get(world).(*avl.Tree)
	if tree == nil || offset >= tree.Size() {
		return
	}
	tree.IterateByOffset(offset, limit, func(path string, _ any) bool {
		entry, _ := guests.Get(path).(guestEntry)
		visit(path, entry)
		return false
	})
}

// Campaigns returns every campaign as a JSON array, in id order.
func Campaigns() string {
	return joinJSON(func(add func(string)) {
		campaigns.Iterate("", "", func(key string, value any) bool {
			entry := value.(campaignEntry)
			add(`{"kind":"` + KindCampaign + `","id":"` + key + `","name":"` + entry.name +
				`","status":"` + entry.status + `","path":"` + entry.path + `"}`)
			return false
		})
	})
}

// Guest reports one guest room, including a hidden one.
func Guest(path string) (world, title string, hidden, exists bool) {
	entry, ok := guests.Get(path).(guestEntry)
	if !ok {
		return "", "", false, false
	}
	return entry.world, entry.title, entry.hidden, true
}

// Render shows the directory, or one world when path is its id.
func Render(path string) string {
	if path != "" {
		return worldPage(path)
	}
	out := "# Relay Worlds\n\n" +
		"A two-player escape room on gno.land. Each world is its own set of realms: a Lobby where " +
		"Player A invites Player B, the rooms where they play, a door that writes the result, and a public record. " +
		"Guest rooms by other publishers read that record and open for the pairs who won.\n\n"
	out += "## Worlds\n\n"
	var rows [][]string
	worlds.Iterate("", "", func(key string, value any) bool {
		entry := value.(worldEntry)
		rows = append(rows, []string{
			"**" + page.Link(entry.name, page.At(packagePath, key)) + "**",
			statusText(entry.status),
			page.Link("Lobby", page.Web(entry.lobby)),
			page.Link("Runs and boards", page.Web(entry.hub)),
			page.Link("Record", page.Web(entry.record)),
		})
		return false
	})
	if len(rows) == 0 {
		out += "No worlds are listed.\n\n"
	} else {
		out += page.Table([]string{"World", "Status", "Start", "Follow", "Results"}, rows)
	}
	if campaigns.Size() > 0 {
		out += "## Campaigns\n\n"
		rows = nil
		campaigns.Iterate("", "", func(key string, value any) bool {
			entry := value.(campaignEntry)
			rows = append(rows, []string{"**" + page.Link(entry.name, page.Web(entry.path)) + "**", statusText(entry.status)})
			return false
		})
		out += page.Table([]string{"Campaign", "Status"}, rows)
	}
	out += "## Guest rooms\n\n" +
		"Anyone can publish a guest room for a world. The room registers itself here and lists under its world. " +
		"Its own publisher wrote it, so read its source before you sign anything in it.\n"
	return out
}

func worldPage(id string) string {
	entry, ok := worlds.Get(id).(worldEntry)
	if !ok {
		return page.Trail("Relay Worlds", page.Web(packagePath), "Not found") +
			"# Not found\n\n" + page.Alert(page.Caution, "That world is not registered.", page.Link("See every world", page.Web(packagePath)))
	}
	out := page.Trail("Relay Worlds", page.Web(packagePath), entry.name) + "# " + page.Text(entry.name) + "\n\n"
	switch entry.status {
	case "soon":
		out += page.Alert(page.Note, "Coming soon", "This world is listed but not open for new runs yet.")
	case "retired":
		out += page.Alert(page.Warning, "Retired", "This world takes no new runs. Its runs and its record stay readable.")
	default:
		out += page.Buttons(
			page.Button(page.Help(entry.lobby, "CreateRun"), "Invite a second player", ""),
			page.Button(page.Web(entry.lobby), "Lobby", "outline"),
			page.Button(page.At(entry.hub, "board"), "Boards", "outline"),
		)
	}
	out += page.Facts(
		"Lobby", page.Link(entry.lobby, page.Web(entry.lobby)),
		"Run Hub", page.Link(entry.hub, page.Web(entry.hub)),
		"Record", page.Link(entry.record, page.Web(entry.record)),
		"Status", statusText(entry.status),
	)
	out += "## Guest rooms\n\n"
	var rows [][]string
	eachGuest(id, 0, 50, func(path string, guest guestEntry) {
		rows = append(rows, []string{"**" + page.Link(guest.title, page.Web(path)) + "**", page.Addr(publisherOf(path))})
	})
	if len(rows) == 0 {
		return out + "No guest rooms are listed for this world yet.\n"
	}
	return out + "Each guest room is published by its own author. It opens for a run that the record marks as won.\n\n" +
		page.Table([]string{"Room", "Published by"}, rows)
}

func statusText(status string) string {
	switch status {
	case "live":
		return "Live"
	case "soon":
		return "Coming soon"
	case "retired":
		return "Retired"
	default:
		return page.Text(status)
	}
}

// publisherOf is the namespace a realm path was published under.
func publisherOf(path string) address {
	rest := strings.TrimPrefix(path, "gno.land/r/")
	if i := strings.Index(rest, "/"); i > 0 {
		return address(rest[:i])
	}
	return address("")
}

func requireOperator(cur realm) {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("Connect a wallet and call the directory directly.")
	}
	if cur.Previous().Address() != operatorAddr() {
		panic("Only the operator can change the directory.")
	}
}

func operatorAddr() address {
	rest := strings.TrimPrefix(packagePath, "gno.land/r/")
	i := strings.Index(rest, "/")
	if i < 1 {
		panic("The directory path is not in a publisher namespace.")
	}
	return address(rest[:i])
}

func worldFields(name, status, lobby, record, hub string) worldEntry {
	validText(name, "Use a plain name.")
	validStatus(status)
	validPath(lobby)
	validPath(record)
	validPath(hub)
	return worldEntry{name: name, status: status, lobby: lobby, record: record, hub: hub}
}

func campaignFields(name, status, path string) campaignEntry {
	validText(name, "Use a plain name.")
	validStatus(status)
	validPath(path)
	return campaignEntry{name: name, status: status, path: path}
}

func validStatus(status string) {
	switch status {
	case "live", "soon", "retired":
		return
	default:
		panic("Status must be live, soon, or retired.")
	}
}

func validID(id string) {
	if len(id) < 1 || len(id) > 32 {
		panic("Use a world id of letters, numbers, and hyphens.")
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		letter := c >= 'a' && c <= 'z'
		digit := c >= '0' && c <= '9'
		hyphen := c == '-'
		if (!letter && !digit && !hyphen) || (hyphen && (i == 0 || i == len(id)-1)) {
			panic("Use a world id of letters, numbers, and hyphens.")
		}
	}
}

func validText(text, msg string) {
	if len(text) < 1 || len(text) > 80 {
		panic(msg)
	}
	for i := 0; i < len(text); i++ {
		c := text[i]
		if c < ' ' || c == '"' || c == '\\' || c == '`' {
			panic(msg)
		}
	}
}

func validPath(path string) {
	if len(path) < len("gno.land/r/x") || len(path) > 200 || !strings.HasPrefix(path, "gno.land/r/") {
		panic("Use a realm path.")
	}
	for i := 0; i < len(path); i++ {
		c := path[i]
		if c <= ' ' || c == '"' || c == '\\' {
			panic("Use a realm path.")
		}
	}
}

func joinJSON(fill func(add func(string))) string {
	var parts []string
	fill(func(item string) { parts = append(parts, item) })
	return "[" + strings.Join(parts, ",") + "]"
}

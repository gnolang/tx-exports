package menu

// Builder assembles a Menu fluently:
//
//	menu.New(realm, "1").Dish("Pour").Spends(asset, 1).Calls(path).Done().Build()
type Builder struct {
	m Menu
}

// DishBuilder adds limits, calls and a note to one dish.
type DishBuilder struct {
	b *Builder
	d Dish
}

// New starts a menu for realm at version.
func New(realm, version string) *Builder {
	return &Builder{m: Menu{Realm: realm, Version: version}}
}

// Dish starts declaring the function fn.
func (b *Builder) Dish(fn string) *DishBuilder {
	return &DishBuilder{b: b, d: Dish{Func: fn}}
}

// Spends declares the most of asset this dish may take from the caller.
func (db *DishBuilder) Spends(asset string, max int64) *DishBuilder {
	db.d.MaxSpend = append(db.d.MaxSpend, Limit{Asset: asset, Max: max})
	return db
}

// Calls declares a realm this dish may cross into.
func (db *DishBuilder) Calls(path string) *DishBuilder {
	db.d.Calls = append(db.d.Calls, path)
	return db
}

// Note sets the one-sentence description of the dish.
func (db *DishBuilder) Note(note string) *DishBuilder {
	db.d.Note = note
	return db
}

// Done finishes the dish and returns to the menu.
func (db *DishBuilder) Done() *Builder {
	db.b.m.Dishes = append(db.b.m.Dishes, db.d)
	return db.b
}

// Build validates the menu and returns it. It panics on an invalid menu, so a
// realm with a broken menu fails at deploy time, not when someone reads it.
// The result always survives a Parse(String()) round trip.
func (b *Builder) Build() *Menu {
	m := b.m
	if _, err := Parse(m.String()); err != nil {
		panic("menu: " + err.Error())
	}
	return &m
}

// deployed by gno/scripts/deploy.sh at 2026-12-09T13:41:45Z

# atlas

Draws a map from rooms and the exits between them.

    rooms := []atlas.Room{
        {ID: 1, Name: "West of House", Exits: []atlas.Exit{{Dir: atlas.North, To: 2}}},
        {ID: 2, Name: "North of House"},
    }
    svg := atlas.SVG(rooms, 1, 0) // the whole map with room 1 lit
    svg = atlas.SVG(rooms, 1, 2)  // only what is within two cells of it

`Layout` returns the grid cells alone if you draw your own. `Direction` reads
a typed command ("go north", "ne") as a direction. Everything is
deterministic, and no two rooms ever share a cell.

package gnomeart

// Colours are written without '#'; the drawing code adds it. SVG attributes
// use single quotes so the data URI needs less escaping.

var hatMain = []string{"c8423a", "3f6fb5", "3f8f5a", "7d4bb0", "e07b33", "2a9d8f", "2b2d42", "e9b949"}
var hatDark = []string{"9c2f29", "2d528a", "2d6b42", "5c3585", "b35d22", "1e7368", "1a1b2b", "b8901f"}

var beardCol = []string{"f4efe6", "c9ccd3", "8a5a3c", "d0703a", "2f2b2b", "f2c14e"}

var coatCol = []string{"3f6fb5", "4a8c5c", "8b5e3c", "b5473a", "6f4a9e", "c99a2e", "2f8f85", "7a7f88", "8b5e3c", "1f2a5a"}

var skinCol = []string{"f6d7c3", "f0c4a0", "d9a374", "b77b52", "8a5537", "5c3a26"}
var noseCol = []string{"eab49a", "e59a80", "c98a5e", "a46a44", "7a4a30", "4e3020"}

// Backgrounds: gradient centre, gradient edge, ground.
var bgInner = []string{"2f5d62", "f29e6d", "bfe3f2", "6b4632", "6c7a89", "3d5a80", "4b2c5e", "0f2027"}
var bgOuter = []string{"14262b", "5b3b6e", "7fbfe0", "2e1d14", "33404d", "1b2a41", "1e1230", "05080d"}
var bgGround = []string{"1d3b2f", "3b2a4a", "6aa84f", "4a3020", "2f3b33", "e8eef5", "2b3a2a", "10261f"}

// Frame colour per tier.
var tierCol = []string{"ffffff", "5bbf6a", "4aa3df", "a46be0", "e9b949"}

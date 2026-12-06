package bureau404

// definitions.gno is the Official Gazette's book of Definitions (General
// Provision §5). The lawbook prints a pointer to this file, not its text.
//
// D-1 "Form of Choice" means the form chosen for the appellant by the
// Department, being the entry in Schedule C against the third digit of the
// Case Reference. The appellant's own choice is noted and disregarded.
//
// D-2 "Truthfully" means in accordance with the Schedule of Truths
// (Schedule T), against the fourth digit of the Case Reference. Other truths
// are available from other departments.
//
// D-3 "Digit" means a digit of the Case Reference, counted from the left
// starting at one, as humans count, and not, regrettably, as programmers do.
//
// D-4 "Witness" means a citizen, not a realm, a script, or a strongly worded
// comment.
//
// D-5 "Winter" means December, January and February, the Bureau having never
// been consulted about the southern hemisphere.
//
// D-6 "Lunch" means a period of one hundred blocks during which nothing
// happens, officially.

const (
	definitionD1 = "D-1 \"Form of Choice\" means the form chosen for the appellant by the Department, being the entry in Schedule C against the third digit of the Case Reference. The appellant's own choice is noted and disregarded."
	definitionD2 = "D-2 \"Truthfully\" means in accordance with the Schedule of Truths (Schedule T), against the fourth digit of the Case Reference. Other truths are available from other departments."
	definitionD3 = "D-3 \"Digit\" means a digit of the Case Reference, counted from the left starting at one, as humans count, and not, regrettably, as programmers do."
	definitionD4 = "D-4 \"Witness\" means a citizen, not a realm, a script, or a strongly worded comment."
	definitionD5 = "D-5 \"Winter\" means December, January and February, the Bureau having never been consulted about the southern hemisphere."
	definitionD6 = "D-6 \"Lunch\" means a period of one hundred blocks during which nothing happens, officially."
)

// The digits the Definitions name, counted as D-3 requires (from one).
const (
	formOfChoiceDigit = 3 // D-1, third digit
	truthDigitPrinted = 4 // D-2 as printed, fourth digit; see Erratum O-1
)

// winterMonths are the months of Definition D-5.
var winterMonths = [3]int{12, 1, 2}

// isWinter reports whether month (1 to 12, block time, UTC) is Winter under
// Definition D-5.
func isWinter(month int) bool {
	for _, m := range winterMonths {
		if m == month {
			return true
		}
	}
	return false
}

// lunchBlocks is the length of Lunch under Definition D-6, and of a Shift
// under law B-03.
const lunchBlocks = 100

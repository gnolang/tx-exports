package bureau404

// errata.gno is the Official Gazette's list of Errata (General Provision
// §6). Errata prevail over the text they correct. The original law text is
// never edited: the evaluator reads the corrected values from here.
//
// Erratum O-1. In Definition D-2, for "fourth digit" read "fifth digit". The
// Department regrets the error and has rejected everyone affected.
//
// Erratum P-1. In P-05, for "TOMORROW" read "MONDAY". The Department has been
// meaning to correct this.

const (
	erratumO1 = "Erratum O-1. In Definition D-2, for \"fourth digit\" read \"fifth digit\". The Department regrets the error and has rejected everyone affected."
	erratumP1 = "Erratum P-1. In P-05, for \"TOMORROW\" read \"MONDAY\". The Department has been meaning to correct this."

	// erratumO1Digit replaces the digit of Definition D-2 (counted from one).
	erratumO1Digit = 5

	// erratumP1Declaration replaces the declaration printed in law P-05.
	erratumP1Declaration = "MONDAY"
	// printedP05Declaration is the declaration law P-05 prints.
	printedP05Declaration = "TOMORROW"
)

// opinionTruthDigit is the digit of the Case Reference that Definition D-2
// refers to once Erratum O-1 is applied, counted from one.
const opinionTruthDigit = erratumO1Digit

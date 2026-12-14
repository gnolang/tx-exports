package bureau404

// schedules.gno is the Official Gazette's book of schedules: the word tables
// the laws refer to. Rows are labelled 0 to 9, and a digit of the Case
// Reference is the row label (Definition D-3 counts the digits themselves
// from one, as humans do).
//
// The lawbook renders only Schedules A, B and L (Permit to Touch Grass, the
// tutorial) and Schedule R (the Duty Roster). Every other schedule is
// published here and nowhere else.
//
// The evaluator reads these same constants. Nothing here is a secret.

// scheduleRows is the number of rows in every schedule.
const scheduleRows = 10

// Schedule A: Forms, ordinary season (law G-02).
var scheduleA = [scheduleRows]string{
	"FORM-404",
	"FORM-404-BIS",
	"FORM-418-TEAPOT",
	"FORM-0",
	"FORM-12B",
	"FORM-27-STRIKE-C",
	"FORM-E-404",
	"FORM-1-OF-1",
	"FORM-NULL",
	"FORM-ADMIN-NEVER",
}

// Schedule B: Forms, Winter Filing Season (law G-06).
var scheduleB = [scheduleRows]string{
	"FORM-FROST-1",
	"FORM-SLEET-2",
	"FORM-SNOW-3",
	"FORM-HAIL-4",
	"FORM-THAW-0",
	"FORM-SLUSH-6",
	"FORM-DRIZZLE-7",
	"FORM-FOG-8",
	"FORM-GALE-9",
	"FORM-SOLSTICE-10",
}

// Schedule L: Locations (law G-03).
var scheduleL = [scheduleRows]string{
	"OUTDOORS",
	"OUTSIDE",
	"ALFRESCO",
	"UNDER-SKY",
	"IN-A-FIELD",
	"NEAR-A-TREE",
	"ON-THE-LAWN",
	"OFF-SCREEN",
	"BEYOND-THE-DOOR",
	"NOT-INDOORS",
}

// Schedule C: Forms of Choice (Definition D-1).
var scheduleC = [scheduleRows]string{
	"FORM-1984",
	"FORM-101",
	"FORM-NEWSPEAK",
	"FORM-HOT-TAKE",
	"FORM-ACTUALLY",
	"FORM-UNPOPULAR",
	"FORM-DEVILS-ADVOCATE",
	"FORM-HUMBLE",
	"FORM-IMHO",
	"FORM-RATIO",
}

// Schedule T: Truths (Definition D-2, as corrected by Erratum O-1).
var scheduleT = [scheduleRows]string{
	"SUBJECTIVE",
	"PERSONAL",
	"ARGUABLE",
	"PROVISIONAL",
	"UNSOLICITED",
	"LOUD",
	"LUKEWARM",
	"CONTRARIAN",
	"SECONDHAND",
	"HELD-STRONGLY",
}

// Schedule D: Forms (law B-02).
var scheduleD = [scheduleRows]string{
	"FORM-9TO5",
	"FORM-8TO4",
	"FORM-10TO6",
	"FORM-NOON-TO-NEVER",
	"FORM-NIGHT-SHIFT",
	"FORM-ON-CALL",
	"FORM-OUT-OF-OFFICE",
	"FORM-PER-MY-LAST",
	"FORM-CIRCLE-BACK",
	"FORM-EOD",
}

// Schedule R: the Duty Roster (laws B-03, B-06 and B-07). Shift 3 is
// AT-LUNCH even when the Department is not at lunch.
var scheduleR = [scheduleRows]string{
	"OCCUPIED",
	"IN-A-MEETING",
	"ON-A-CALL",
	"AT-LUNCH",
	"CIRCLING-BACK",
	"DEEP-WORK",
	"SYNCING",
	"OOO",
	"HEADS-DOWN",
	"WRAPPING-UP",
}

// Schedule W: Words (law F-02).
var scheduleW = [scheduleRows]string{
	"STAMP",
	"TRIPLICATE",
	"CARBON-COPY",
	"PAPERCLIP",
	"RUBBER-STAMP",
	"INKPAD",
	"FILING-CABINET",
	"RED-TAPE",
	"MANILA",
	"NOTARY",
}

// Schedule P: Forms (law P-04).
var scheduleP = [scheduleRows]string{
	"FORM-LATER",
	"FORM-SOON",
	"FORM-EVENTUALLY",
	"FORM-TBD",
	"FORM-WIP",
	"FORM-ASAP-ISH",
	"FORM-NEXT-WEEK",
	"FORM-SNOOZE",
	"FORM-DRAFT-7",
	"FORM-PENDING",
}

// Schedule X: Moods (law X-04).
var scheduleX = [scheduleRows]string{
	"RELIEVED",
	"NOSTALGIC",
	"UNMOVED",
	"FREE",
	"SUSPICIOUS",
	"PAPERLESS",
	"STAMPED-OUT",
	"HOMESICK",
	"UNREGISTERED",
	"GONE",
}

// numberWords spells appeal numbers for law F-03. Index 0 is unused.
var numberWords = [MaxAppeals + 1]string{"", "ONE", "TWO", "THREE", "FOUR", "FIVE", "SIX", "SEVEN", "EIGHT"}

// inSchedule reports whether s is an entry of the schedule.
func inSchedule(s string, sched [scheduleRows]string) bool {
	for _, e := range sched {
		if e == s {
			return true
		}
	}
	return false
}

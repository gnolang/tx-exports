package cribb2

var initialAdmin = address("g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm")

var eng *Engine

func init() {
        eng = newEngine(initialAdmin)
}

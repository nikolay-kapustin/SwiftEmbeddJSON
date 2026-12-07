// Minimal verification executable. No Foundation and no String.
// Logic is in Output.swift; API scenarios are in Scenarios.swift.
import EmbeddedJSON

let status = runProbe()
if status != 0 { fatalError("json-probe failed") }

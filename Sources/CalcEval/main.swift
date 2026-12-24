import CalculatorCore
import Foundation

// Evaluates one calculator query per line of standard input, for scripts/calculator-check.py.
// Prints, tab-separated: the display text ("-" for no result), the copy text, and the time
// taken in microseconds. Output is flushed per line so a crash shows which query caused it.
// The app prewarms at launch (see CalculatorPlugin.activate), so timings exclude it.
Calculator.prewarm()
let clock = ContinuousClock()
while let line = readLine(strippingNewline: true) {
    var result: Calculation?
    let elapsed = clock.measure { result = Calculator.evaluate(line) }
    let micros = elapsed.components.seconds * 1_000_000 + elapsed.components.attoseconds / 1_000_000_000_000
    let output = "\(result?.display ?? "-")\t\(result?.copyText ?? "-")\t\(micros)\n"
    FileHandle.standardOutput.write(Data(output.utf8))  // unbuffered
}

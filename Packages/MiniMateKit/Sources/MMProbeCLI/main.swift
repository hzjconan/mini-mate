#if os(macOS)
import Foundation
import MMProbeCore

let runner = ProbeRunner()
let arguments = Array(CommandLine.arguments.dropFirst())
let result: ProbeExecutionResult
if arguments.first == "treasure" {
    result = await runner.runTreasure(arguments: arguments) { key in
        getenv(key).map { String(cString: $0) }
    }
} else {
    result = await runner.run(arguments: arguments, environment: ProcessInfo.processInfo.environment)
}

if !result.stdout.isEmpty {
    FileHandle.standardOutput.write(Data(result.stdout.utf8))
}
if !result.stderr.isEmpty {
    FileHandle.standardError.write(Data(result.stderr.utf8))
}
exit(result.exitCode)
#endif

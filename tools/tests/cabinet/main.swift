import Foundation
// Stand-ins for the app's types; the extractor itself is the real one. Arguments: packed file, target folder.
enum Stage { case extracting }
final class ImportCancel { var isCancelled = CommandLine.arguments.count > 3; func report(_ s: Stage, _ d: String, _ f: Double?) {} }
enum PipelineError: Error { case cancelled, outOfSpace, archiveFailed(String, String), unsafePath(String) }
let file = URL(fileURLWithPath: CommandLine.arguments[1])
do {
    guard try CabinetExtractor.holdsCabinet(file) else { print("no cabinet"); exit(0) }
    try CabinetExtractor.extract(file, to: URL(fileURLWithPath: CommandLine.arguments[2]), cancel: ImportCancel()); print("ok") } catch { print("failed: \(error)") }

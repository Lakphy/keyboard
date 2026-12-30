// Run on the Mac under test. Supported hardware alone is not evidence of
// actual placement. Verify the selected device and the numeric error too.
import CoreML
import Foundation

func label(_ device: MLComputeDevice) -> String {
    switch device {
    case .neuralEngine: "ANE"
    case .cpu: "CPU"
    case .gpu: "GPU"
    @unknown default: "unknown"
    }
}

let file = URL(filePath: CommandLine.arguments[1])
let x = try MLMultiArray(shape: [96], dataType: .float32)
for i in 0..<96 { x[i] = NSNumber(value: sin(Double(i)) * 1.7) }
let batch = try MLDictionaryFeatureProvider(dictionary: ["hidden": MLFeatureValue(multiArray: x)])
var reference = [Float]()
print("allowed\tpreferred\tsupported\tload_ms\tp50_us\tp95_us\tmax_abs_error")
for (name, units) in [("cpu", MLComputeUnits.cpuOnly), ("cpu+ane", .cpuAndNeuralEngine), ("all", .all)] {
    let settings = MLModelConfiguration()
    settings.computeUnits = units
    let started = DispatchTime.now().uptimeNanoseconds
    let ml = try MLModel(contentsOf: file, configuration: settings)
    let load = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
    let plan = try await MLComputePlan.load(contentsOf: file, configuration: settings)
    guard case let .neuralNetwork(network) = plan.modelStructure, let layer = network.layers.first,
          let usage = plan.deviceUsage(for: layer) else { throw CocoaError(.fileReadCorruptFile) }
    var times = [UInt64]()
    var result = [Float]()
    for i in 0..<320 {
        let start = DispatchTime.now().uptimeNanoseconds
        let y = try ml.prediction(from: batch).featureValue(for: "logits")!.multiArrayValue!
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        if i >= 20 { times.append(elapsed) }
        if i == 319 { result = (0..<y.count).map { y[$0].floatValue } }
    }
    if reference.isEmpty { reference = result }
    precondition(result.count == 12288)
    let error = zip(reference,result).map { abs($0 - $1) }.max()!
    times.sort()
    let numbers = [load, Double(times[149])/1000, Double(times[284])/1000, Double(error)]
    print(([name, label(usage.preferred), usage.supported.map(label).sorted().joined(separator: "+")] +
        numbers.map { String(format: "%.6f", $0) }).joined(separator: "\t"))
}

// SPDX-License-Identifier: MPL-2.0
import Foundation
import PizzaCore

func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(1)
}
func printHelp() {
    let korean = PizzaLanguage.current == .korean
    print("""
    pizza-probe [count [seconds]]
    pizza-probe --assess FILE.jsonl [--target N] [--no-switching-confirmed | --switching-observed]
    pizza-probe --check-shortcuts
    pizza-probe -h | --help
    """)
    if korean {
        print("""
        기본값은 1회, 간격은 30초입니다. 횟수는 1~86400, 간격은 1~3600초입니다.
        --assess는 저장된 측정값만 분석합니다. 목표는 40~75%에서 5% 단위이며
        파일과 인자에 목표가 모두 없으면 60%로 분석합니다. 충전 한도는 바꾸지 않습니다.
        --check-shortcuts는 사용 가능한 단축어 이름을 확인합니다.
        """)
    } else {
        print("""
        Read 1–86400 samples (default 1), 1–3600 seconds apart (default 30).
        --assess reads saved samples offline. N is 40–75 in steps of 5.
        If neither the file nor the arguments specify a target, analysis uses 60%.
        --check-shortcuts lists available Pizza shortcuts. No command changes the limit.
        """)
    }
}

let args = CommandLine.arguments
if args.count == 2 && ["--help", "-h"].contains(args[1]) {
    printHelp()
    exit(0)
}
if args.dropFirst().first == "--assess" {
    let usage = tr("사용법: pizza-probe --assess 파일.jsonl [--target 40~75] [--no-switching-confirmed | --switching-observed]")
    var switching: Bool?
    var target: Int?
    var path: String?
    var options = args.dropFirst(2).makeIterator()
    while let arg = options.next() {
        switch arg {
        case "--no-switching-confirmed", "--switching-observed":
            guard switching == nil else { fail(usage) }
            switching = arg == "--switching-observed"
        case "--target":
            guard target == nil, let raw = options.next(), let value = Int(raw), Care.trialTargets.contains(value)
            else { fail(tr("목표는 40~75%에서 5% 단위로 한 번만 지정하세요.")) }
            target = value
        default:
            guard path == nil, !arg.hasPrefix("--") else { fail(usage) }
            path = arg
        }
    }
    guard let path else { fail(usage) }
    let capture: (rows:[Sample], target:Int?)
    do {
        capture = try TrialFile.capture(Data(contentsOf:URL(fileURLWithPath:path)))
    } catch { fail(tr("관측 파일을 읽을 수 없거나 측정값과 목표 형식이 올바르지 않습니다.")) }
    if let stored = capture.target, let target, stored != target {
        fail(tr("지정한 목표가 관측 파일에 기록된 목표와 다릅니다."))
    }
    let result = HoldAssessment.evaluate(capture.rows, adapterSwitching:switching, target:target ?? capture.target ?? 60)
    let output = JSONEncoder()
    output.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try output.encode(result), as: UTF8.self))
    exit(0)
}
if args.dropFirst().first == "--check-shortcuts" {
    do {
        let list = try ShortcutDriver().discover()
        print("\(list.shortcutPrefix)Get +", list.available)
    } catch { fail(error.localizedDescription) }
    exit(0)
}
guard args.count <= 3, let count = Int(args.count > 1 ? args[1] : "1"),
      (1...86400).contains(count), let seconds = Int(args.count > 2 ? args[2] : "30"),
      (1...3600).contains(seconds) else { fail(tr("사용법: pizza-probe [횟수 1~86400] [간격 초 1~3600]")) }
let encoder = JSONEncoder()
encoder.dateEncodingStrategy = .iso8601
encoder.outputFormatting = [.sortedKeys]
for i in 0..<count {
    if i > 0 { Thread.sleep(forTimeInterval: Double(seconds)) }
    guard let sample = Reader.read() else { fail(tr("내장 배터리 측정 불가. 마지막 값을 재사용하지 않습니다.")) }
    FileHandle.standardOutput.write(try encoder.encode(sample) + Data([10]))
}

import Foundation

/// A fictional month. No repository, HealthKit, model calls or analytics payloads.
struct JourneySample {
    static let modules = [String(localized: "任务"), String(localized: "习惯"), String(localized: "健康"),
                          String(localized: "财务"), String(localized: "想法")]
    static let walks: Set<Int> = [2,4,6,9,10,13,15,17,20,22,23,25,27,30]
    static let plans: Set<Int> = [2,3,4,6,9,10,12,13,15,17,19,20,22,23,25,26,27,30]
    static let rides = [1:28,3:32,5:26,8:31,11:28,12:36,16:29,18:31,19:35,24:26,26:30,29:34]
    static let steps = [0,8610,3910,9560,5060,8920,5630,4570,10500,9260,5350,3780,9330,6250,8430,5730,11100,5600,4120,9580,7210,8930,9710,4870,10230,4130,9230,5650,5120,9840]
    static let notes = [
        4:String(localized: "风很舒服，绕去河边走了一会儿。"), 6:String(localized: "走到家，脑子里终于安静了。"),
        10:String(localized: "今天在桥上看到晚霞。"), 12:String(localized: "散会太晚，还是叫了车。"),
        17:String(localized: "沿河走了一段，到家时已经不想工作的事了。"), 20:String(localized: "又碰到了那只白猫。"),
        23:String(localized: "走到桥边，心里轻松多了。"), 26:String(localized: "下雨，今天直接打车。"),
        30:String(localized: "现在下班，最期待的是河边那二十分钟。")
    ]
    private static let riverNotes: Set<Int> = [4,10,17,23,30]
    static let entries: [[String?]] = (1...30).map { n in
        [plans.contains(n+1) ? String(localized: "明天下班走路回家") : nil,
         walks.contains(n) ? String(localized: "步行回家打卡") : nil,
         n > 1 ? String(localized: "\(steps[n-1]) 步") : nil,
         rides[n].map { String(localized: "打车回家 ¥\($0)") }, notes[n]]
    }
    let day: Int
    var records: ArraySlice<[String?]> { Self.entries.prefix(day) }
    var recordCount: Int { records.reduce(0) { $0 + $1.compactMap { $0 }.count } }
    var moduleCount: Int { Self.modules.indices.filter { i in records.contains { $0[i] != nil } }.count }
    var finding: (title: String, lines: [String]) {
        if day == 1 {
            return (String(localized: "一笔车费，一个小计划。"),
                    [String(localized: "今晚打车回家花了 28 元。你给明天下班的自己留了个提醒，「走路回家」。")])
        }
        func quote(_ index: Int) -> String { "「" + (Self.notes[index] ?? "") + "」" }
        if day < 7 {
            var lines = [String(localized: "第 2 天，第一次打卡。那天走了 8,610 步。")]
            if day >= 4 { lines.append(quote(4)) }
            return (String(localized: "你真的走回家了。"), lines)
        }
        let walked = Self.walks.filter { $0 <= day }
        let planned = Self.plans.filter { $0 <= day }.count
        let rides = Self.rides.filter { $0.key <= day }
        let spend = rides.values.reduce(0,+)
        func mean(_ days: [Int]) -> Double {
            let measured = days.map { Self.steps[$0-1] }.filter { $0 > 0 }
            return Double(measured.reduce(0,+)) / Double(measured.count)
        }
        let delta = Int((mean(Array(walked)) - mean(Array(rides.keys))).rounded()).formatted()
        if day < 14 {
            return (String(localized: "走路回家，已经有 \(walked.count) 次了。"),
                    [String(localized: "你计划了 \(planned) 次，打卡 \(walked.count) 次。步行日比打车日平均多走 \(delta) 步。"), quote(6)])
        }
        if day < 21 {
            let fare = Int((Double(spend) / Double(rides.count)).rounded())
            return (String(localized: "走路和打车，差在哪儿？"),
                    [String(localized: "步行回家 \(walked.count) 次，比打车日平均多走 \(delta) 步。"),
                     String(localized: "另有 \(rides.count) 次打车，共 ¥\(spend)。按每次约 ¥\(fare) 算，少打两次车能省约 ¥\(fare*2)。")])
        }
        let mentions = Self.riverNotes.intersection(walked).count
        return (day == 30 ? String(localized: "你开始期待回家的路。") : String(localized: "你在意的，还有路上的风景。"),
                [String(localized: "计划 \(planned) 次，走了 \(walked.count) 次。步行日比打车日平均多走 \(delta) 步。\(rides.count) 次打车共 ¥\(spend)。"),
                 String(localized: "\(mentions) 篇步行当天的想法提到了河边或桥。"), quote(day == 30 ? 30 : 17)])
    }
}

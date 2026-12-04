//
//  HoloMemoryActionCopy.swift
//  Holo
//
//  记忆确认动作的统一文案（2026-11-28 东林拍板整合）。
//
//  用户在「一个发现」评审页、记忆中心「值得确认」、动态画像、记忆详情看到的是同一类动作，
//  不需要知道背后是知识库还是画像库。四处统一用这三句，改文案只改这里。
//

import SwiftUI

enum HoloMemoryActionCopy {
    /// 肯定：确认并让 Holo 记住
    static var confirm: LocalizedStringKey { "对，记住" }
    /// 否定：不符合事实，之后不再使用/推断
    static var inaccurate: LocalizedStringKey { "不太准确" }
    /// 暂缓：不表态，之后再看
    static var defer_: LocalizedStringKey { "先放一放" }
}

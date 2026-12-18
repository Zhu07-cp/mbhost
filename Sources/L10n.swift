//
//  L10n.swift
//  本地化辅助：key 为中文原文，按系统语言在 Localizable.strings 中查找译文。
//

import Foundation

func L(_ key: String, _ args: CVarArg...) -> String {
    let format = NSLocalizedString(key, comment: "")
    if args.isEmpty { return format }
    return String(format: format, locale: Locale.current, arguments: args)
}

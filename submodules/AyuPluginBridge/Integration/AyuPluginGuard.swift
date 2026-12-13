import Foundation

enum AyuPluginGuard {
    static func review(_ file: URL) -> [String] {
        guard file.pathExtension.lowercased() == "plugin" else {
            return ["Архив. Проверена контрольная сумма, содержимое этим сканером не анализировалось."]
        }
        guard let data = try? Data(contentsOf: file), data.count <= AyuPluginService.maximumSourceBytes,
              let source = String(data: data, encoding: .utf8) else { return ["Не удалось прочитать исходник"] }
        let patterns = [
            ("Динамическое выполнение кода", #"\b(?:exec|eval|compile|__import__)\s*\("#),
            ("Запуск процессов", #"\b(?:subprocess|os\.(?:system|popen)|ProcessBuilder)\b"#),
            ("Загрузка двоичных модулей", #"\b(?:DexClassLoader|InMemoryDexClassLoader|loadLibrary|ctypes)\b"#),
            ("Декодирование данных", #"\b(?:b64decode|unhexlify|marshal\.loads)\b"#),
            ("Сетевые обращения", #"\b(?:requests|urllib|httpx|aiohttp|socket)\b"#),
            ("Буфер обмена", #"\b(?:ClipboardManager|getPrimaryClip|setPrimaryClip|copy_to_clipboard)\b"#)
        ]
        var findings: [String] = []
        for (label, pattern) in patterns {
            if let range = source.range(of: pattern, options: .regularExpression) {
                let line = source[..<range.lowerBound].utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
                findings.append("\(label) · строка \(line)")
            }
        }
        return findings.isEmpty ? ["Совпадений по текстовым правилам нет"] : findings
    }
}

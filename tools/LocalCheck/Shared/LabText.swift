#if !DEBUG
#error("This project is for local Debug checks only.")
#endif
import Foundation

enum LabText {
    static func string(_ key: String) -> String {
        NSLocalizedString(key, bundle: .main, comment: "")
    }

    static func format(_ key: String, _ values: CVarArg...) -> String {
        String(format: string(key), locale: Locale(identifier: "zh_CN"), arguments: values)
    }
}

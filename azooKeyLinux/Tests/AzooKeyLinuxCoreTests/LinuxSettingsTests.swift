@testable import AzooKeyLinuxCore
import Foundation
import Testing

@Suite
struct LinuxSettingsTests {
    @Test("設定ツールが送る JSON は、変える項目だけを持つ")
    func decodesOnlyGivenItems() throws {
        let json = #"{"punctuationStyle":4,"inputStyle":"defaultAZIK","userDictionary":[{"word":"東京","reading":"とうきょう"}]}"#
        let settings = try JSONDecoder().decode(LinuxSettings.self, from: Data(json.utf8))

        var expected = LinuxSettings()
        expected.punctuationStyle = .periodAndComma
        expected.inputStyle = .defaultAZIK
        expected.userDictionary = [.init(word: "東京", reading: "とうきょう")]
        #expect(settings == expected)
        #expect(settings.liveConversion == nil)
    }

    @Test("Core にない値は受け付けない")
    func rejectsUnknownValue() {
        let json = #"{"learning":"sometimes"}"#
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(LinuxSettings.self, from: Data(json.utf8))
        }
    }
}

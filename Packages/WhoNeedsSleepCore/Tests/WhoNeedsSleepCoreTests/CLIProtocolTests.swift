import Foundation
import Testing
import WhoNeedsSleepCore

/// The request bytes `wns` and the app agree on. An `arm` must say its length
/// or say `null` for "until I turn it off"; a request that leaves it out is
/// refused, not read as the most permissive override.
@Suite("wns request bytes")
struct CLIProtocolTests {
    private func decode(_ line: String) throws -> CLIRequest {
        try JSONDecoder().decode(CLIRequest.self, from: Data(line.utf8))
    }

    @Test("arm with a length decodes to an override for that long")
    func armForSeconds() throws {
        #expect(try decode(#"{"command":"arm","seconds":7200}"#) == .arm(seconds: 7200))
    }

    @Test("arm with an explicit null decodes to an override until it's turned off")
    func armUntilTurnedOff() throws {
        #expect(try decode(#"{"command":"arm","seconds":null}"#) == .arm(seconds: nil))
    }

    @Test(
        "arm without a seconds key, or with a misspelled one, can't be decoded",
        arguments: [#"{"command":"arm"}"#, #"{"command":"arm","second":7200}"#])
    func armWithoutSeconds(line: String) {
        #expect(throws: DecodingError.self) { try decode(line) }
    }

    @Test("unknown keys are still ignored, so a newer wns can add an optional key")
    func unknownKeysIgnored() throws {
        #expect(try decode(#"{"command":"arm","seconds":7200,"note":"later"}"#) == .arm(seconds: 7200))
        #expect(try decode(#"{"command":"disarm","extra":true}"#) == .disarm)
    }

    @Test("what wns encodes decodes back to the same request, a nil length as an explicit null")
    func roundTrip() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        #expect(String(decoding: try encoder.encode(CLIRequest.arm(seconds: nil)), as: UTF8.self)
            == #"{"command":"arm","seconds":null}"#)
        for request in [CLIRequest.arm(seconds: 7200), .arm(seconds: nil), .disarm, .status, .log] {
            let data = try encoder.encode(request)
            #expect(try JSONDecoder().decode(CLIRequest.self, from: data) == request)
        }
    }
}

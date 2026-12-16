// From the project root (zsh):
// swiftc MeetingTranscriber/Models/*.swift MeetingTranscriber/Services/{AppSettings,Keychain,Summarizer,Diag}.swift \
//   MeetingTranscriber/Transcription/{SonioxSession,LiveTranscript}.swift MeetingTranscriber/Audio/PCMResampler.swift \
//   Tests/SummarizerTests.swift -o /tmp/test-summarizer && /tmp/test-summarizer
import Foundation

@main
enum SummarizerTests {
    static func main() throws {
        let body = #"{"error":{"message":"Provider returned error","code":502,"metadata":{"raw":"{\"error\":{\"code\":403,\"message\":\"Request rejected due to terms of use violation. Your account has been flagged for suspicious activity. Please check the email associated with your account for more details.\"}}","provider_name":"Google"}}}"#
        let message = failure(body, status: 502)
        check(message.contains("403") && message.contains("Google") && message.contains("flagged"),
              "Show the provider rejection behind the 502")
        check(message.contains("Summarize") && !message.contains("{"), "Offer recovery without raw JSON")
        let saved = Summarizer.displayError("OpenRouter error 502: \(body.prefix(300))")
        check(saved.contains("flagged") && !saved.contains("{"), "Explain previously truncated errors")
        check(failure(body, status: 200) == message, "Handle errors returned with HTTP 200")
        let partial = #"{"choices":[{"message":{"content":"Partial notes"},"error":{"code":502,"message":"Generation failed"}}]}"#
        check(failure(partial, status: 200).contains("Generation failed"), "Do not save incomplete notes")

        let invalid = Summarizer.Failure.http(401, #"{"error":{"message":"Invalid API key","code":401}}"#)
        check(invalid.localizedDescription.contains("401") && invalid.localizedDescription.contains("Settings"),
              "Distinguish a bad OpenRouter key from a provider rejection")
        let html = Summarizer.Failure.http(502, "<html>gateway error</html>")
        check(!html.localizedDescription.contains("<html>") && html.localizedDescription.contains("502"),
              "Hide unstructured gateway responses")
        let success = #"{"choices":[{"message":{"content":"Title: Launch\nParticipants: Alex, Sam\n---\nNotes"}}],"usage":{"cost":0.001,"total_tokens":42}}"#
        let output = try Summarizer.decodeResponse(Data(success.utf8), status: 200, myName: "Sam")
        check(output.title == "Launch" && output.participants == ["Alex"] && output.text == "Notes",
              "Preserve notes and participant parsing")
        check(output.costUSD == 0.001 && output.tokens == 42, "Preserve cost tracking")
        print("Summarizer tests passed")
    }

    static func failure(_ body: String, status: Int) -> String {
        do {
            _ = try Summarizer.decodeResponse(Data(body.utf8), status: status, myName: "Sam")
            fatalError("Expected the request to fail")
        } catch {
            return error.localizedDescription
        }
    }

    static func check(_ condition: Bool, _ description: String) {
        guard condition else {
            print("FAIL: \(description)")
            exit(1)
        }
    }
}

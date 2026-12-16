import SwiftUI

/// `MeetingTranscriber --mcp` runs the MCP server on stdin/stdout (no UI).
/// Anything else starts the menu bar app.
@main
enum Entry {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--mcp") {
            MCPServer.run()
        } else {
            MeetingTranscriberApp.main()
        }
    }
}

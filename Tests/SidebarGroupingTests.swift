import Foundation
import Testing

extension AgentsConfigTestSuite {
@Suite("Sidebar grouping", .serialized)
struct SidebarGroupingTests {
    @Test func inventoryIDsCoverReadOnlyAgentsOnly() {
        #expect(SidebarGrouping.inventoryIDs == ["cursor", "copilot-cli", "windsurf", "claude-desktop"])
        for editable in ["claude-code", "codex", "gemini-cli", "antigravity", "opencode"] {
            #expect(!SidebarGrouping.inventoryIDs.contains(editable))
        }
    }

    @Test func nestedOrcaNamesDropTheProductPrefix() {
        #expect(SidebarGrouping.displayName("Claude Code · Orca aaaa1111", id: "claude-code:orca:aaaa1111", nested: true) == "Orca aaaa1111")
        #expect(SidebarGrouping.displayName("Claude Code · Orca aaaa1111", id: "claude-code:orca:aaaa1111", nested: false) == "Claude Code · Orca aaaa1111")
        #expect(SidebarGrouping.displayName("Codex", id: "codex", nested: true) == "Codex")
    }
}
}

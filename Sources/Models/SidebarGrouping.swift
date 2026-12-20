import Foundation

/// Sidebar metadata helpers shared by `ControlPlaneSidebar` and `FleetHealth`.
enum SidebarGrouping {
    /// Inventory-only products (no MCP destination, every source read-only).
    static let inventoryIDs: Set<String> = ["cursor", "copilot-cli", "windsurf", "claude-desktop"]

    /// Sidebar name of an agent: Orca accounts drop the product prefix when
    /// they are nested under it ("Orca 1a2b3c4d").
    static func displayName(_ name: String, id: String, nested: Bool) -> String {
        guard nested, OrcaIntegration.isOrcaAgentID(id), let range = name.range(of: " · ") else { return name }
        return String(name[range.upperBound...])
    }
}

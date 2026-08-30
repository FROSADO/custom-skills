# onecloudriver MCP Configuration

This directory contains Microsoft Cloud Partner (MCP) configurations for the opencode agent.

## Microsoft Learn MCP

Location: `.agents/mcp/microsoft-learn.json`

Provides access to Microsoft Learn training resources at learn.microsoft.com.

### Usage

The agent can use this configuration to:
- Fetch updated course information from Microsoft Learn
- Access documentation links and references
- Retrieve learning path details

### Configuration

- **baseUrl**: `https://learn.microsoft.com`
- **Authentication**: Public documentation - no auth required
- **Endpoints**: Course listings, modules, roles/learning paths

### Example Queries

- "Get Microsoft Learn courses for IT administration"
- "Find training modules for Azure fundamentals"
- "List learning paths for Microsoft 365 roles"

## Adding New MCPs

To add a new MCP:

1. Create a new JSON file in `.agents/mcp/` following the same structure
2. Define `baseUrl`, `endpoints`, and `auth` configuration
3. The agent can then reference it by name in queries
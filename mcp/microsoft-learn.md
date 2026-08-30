---
name: microsoft-learn
source: .agents/mcp/microsoft-learn.json
description: Microsoft Learn MCP - access to Microsoft Learn training and docs
---

# Microsoft Learn MCP

## Configuration
- **Base URL**: https://learn.microsoft.com
- **Authentication**: None (public docs)
- **Endpoints**:
  - `/es-es/training/api/courses` - List courses
  - `/es-es/training/api/modules` - List modules  
  - `/es-es/training/api/roles` - Get learning paths by role

## Example Queries
- "Show me Microsoft Learn courses for cloud administration"
- "What modules are available for Azure Fundamentals?"
- "List learning paths for Security Administrator role"

## How to Use
The opencode agent can reference this MCP configuration from `.agents/mcp/microsoft-learn.json` to fetch updated training information from Microsoft Learn documentation.
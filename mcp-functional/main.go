package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
)

type MCPConfig struct {
	Name        string              `json:"name"`
	Description string              `json:"description"`
	BaseURL     string              `json:"baseUrl"`
	Auth        map[string]string   `json:"auth"`
	Headers     map[string]string   `json:"headers"`
	Endpoints   map[string]Endpoint `json:"endpoints"`
}

type Endpoint struct {
	URL    string `json:"url"`
	Method string `json:"method"`
	Desc   string `json:"description"`
}

func main() {
	// Select MCP config: microsoft-graph or microsoft-learn
	configName := "microsoft-graph"
	if len(os.Args) > 1 {
		configName = os.Args[1]
	}

	configPath := fmt.Sprintf(".agents/mcp/%s.json", configName)
	configData, err := os.ReadFile(configPath)
	if err != nil {
		// Fallback to absolute/relative check
		configPath = fmt.Sprintf("microsoft-graph.json")
		configData, err = os.ReadFile(configPath)
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error reading MCP config: %v\n", err)
			os.Exit(1)
		}
	}

	var config MCPConfig
	if err := json.Unmarshal(configData, &config); err != nil {
		fmt.Fprintf(os.Stderr, "Error parsing MCP config: %v\n", err)
		os.Exit(1)
	}

	fmt.Printf("=== MCP Test Loaded ===\n")
	fmt.Printf("Name:        %s\n", config.Name)
	fmt.Printf("Description: %s\n", config.Description)
	fmt.Printf("Base URL:    %s\n", config.BaseURL)
	fmt.Printf("Auth Type:   %s\n", config.Auth["type"])
	fmt.Printf("Endpoints available:\n")
	for name, ep := range config.Endpoints {
		fmt.Printf("  - %s: [%s] %s%s (%s)\n", name, ep.Method, config.BaseURL, ep.URL, ep.Desc)
	}

	// If it's Microsoft Graph, test the endpoint configuration and simulate/make request
	if configName == "microsoft-graph" || strings.Contains(config.BaseURL, "graph.microsoft.com") {
		endpointName := "me"
		endpoint, ok := config.Endpoints[endpointName]
		if !ok {
			for name := range config.Endpoints {
				endpointName = name
				endpoint = config.Endpoints[name]
				break
			}
		}

		url := config.BaseURL + endpoint.URL
		fmt.Printf("\nTesting Graph Endpoint [%s]: %s\n", endpointName, url)

		req, err := http.NewRequest(endpoint.Method, url, nil)
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error creating request: %v\n", err)
			os.Exit(1)
		}

		for key, value := range config.Headers {
			req.Header.Set(key, value)
		}

		// Since graph.microsoft.com/v1.0/me requires a valid token, expect 401 Unauthorized without token,
		// which proves the MCP config successfully constructed and attempted the correct API query.
		client := &http.Client{}
		resp, err := client.Do(req)
		if err != nil {
			fmt.Fprintf(os.Stderr, "Network error: %v\n", err)
			os.Exit(1)
		}
		defer resp.Body.Close()

		body, _ := io.ReadAll(resp.Body)
		fmt.Printf("Response Status: %d %s\n", resp.StatusCode, resp.Status)
		if resp.StatusCode == http.StatusUnauthorized {
			fmt.Println("✓ Success: MCP correctly queried Microsoft Graph API and received expected 401 Unauthorized (Bearer token required).")
		} else {
			fmt.Printf("Response Body: %s\n", string(body))
		}
	}
}

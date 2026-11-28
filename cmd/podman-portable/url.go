package main

import "strings"

// socketURL is the unix: URL of the engine's socket for the stock Windows podman client (it cannot dial pipes).
// Placeholder until the probe in CI shows which form works from every drive.
func socketURL(sock string) string {
	return "unix://" + strings.ReplaceAll(sock[2:], `\`, "/")
}

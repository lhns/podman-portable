package main

import "strings"

// socketURL is the unix: URL of the engine's socket for the stock Windows podman client. The client dials the URL's path as
// is and has no npipe support (6.2.0), and a path with a drive letter ("unix:///C:/x") or without one (relative to the
// client's current drive) does not work from every drive. The device-namespace form "//./C:/x" resolves on any drive.
func socketURL(sock string) string {
	return "unix:////./" + strings.ReplaceAll(sock, `\`, "/")
}

package main

// androidExtraRunArgs are the extra arguments of `podman run` for the android container; none yet on Windows. The build.prop
// override (pp-buildprop-override design) comes with the Windows step.
func androidExtraRunArgs() []string { return nil }

package main

import "fmt"

// The fixed instances (ADR 0025). The name derives the pipe, the data folder, the sandbox id and the connection name.
const (
	instDefault = "default"
	instAndroid = "android"
)

// instanceNames lists every instance, default first.
var instanceNames = []string{instDefault, instAndroid}

// instanceExtras is what an instance adds to the usual engine: runsc global flags and engine-spec devices. The sandbox is
// one kernel, so these cannot be per container; the default engine has none.
type instanceExtras struct {
	flags   []string
	devices []m
}

// devNode is an engine-spec device. runsc creates b and c nodes of the spec, with their parent folders, so no mknod runs.
func devNode(path, typ string, major, minor int) m {
	return m{"path": path, "type": typ, "major": major, "minor": minor, "fileMode": 0o660, "uid": 0, "gid": 0}
}

// androidDevices are the nodes apexd-bootstrap and the loop mounts of redroid need in the engine's /dev (ADR 0025).
func androidDevices() []m {
	d := []m{devNode("/dev/mapper/control", "c", 10, 236)}
	for n := 0; n < 64; n++ {
		d = append(d, devNode(fmt.Sprintf("/dev/loop%d", n), "b", 7, n))
	}
	return d
}

var instanceTable = map[string]instanceExtras{
	instAndroid: {flags: []string{"--binder", "--ebpf", "--kernel-release=6.6.0"}, devices: androidDevices()},
}

// engineNoun is how messages call the instance's engine.
func (i *instance) engineNoun() string {
	if i.name == instDefault {
		return "engine"
	}
	return i.name + " engine"
}

// stopCommand is the command that stops the instance, for messages.
func (i *instance) stopCommand() string {
	if i.name == instDefault {
		return "podman-portable stop"
	}
	return "podman-portable " + i.name + " stop"
}

// statusHead starts the lines of status about this instance.
func (i *instance) statusHead() string {
	if i.name == instDefault {
		return "podman-portable: "
	}
	return "podman-portable: " + i.name + ": "
}

// defaultFlag is `--default ` for the connection of the default instance, "" for another one.
func defaultFlag(i *instance) string {
	if i.name == instDefault {
		return "--default "
	}
	return ""
}

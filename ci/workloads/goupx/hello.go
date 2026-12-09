package main

import (
	"fmt"
	"runtime"
)

func main() {
	s := 0
	for i := 1; i <= 20000000; i++ {
		s = (s + i*7) % 1000003
	}
	fmt.Printf("GOUPX sum=%d go=%s\n", s, runtime.Version())
}

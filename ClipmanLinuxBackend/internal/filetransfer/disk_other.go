//go:build !linux && !darwin

package filetransfer

// AvailableBytes is unavailable on this platform: the free-space guard degrades to "unknown", which
// every caller treats as permission to continue (ADR-005). The Linux client always compiles the
// unix implementation; this file only keeps `go test` working on a developer's Windows machine.
func AvailableBytes(path string) (int64, bool) {
	return 0, false
}

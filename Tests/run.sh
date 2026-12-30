#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -f "$work/check"; rmdir "$work"' EXIT
swiftc Sources/MiFrame.swift Sources/MiProtocol.swift Sources/Pairing.swift Sources/BandSession.swift Sources/BandSnapshot.swift Sources/BandTransfer.swift Tests/main.swift -o "$work/check"
"$work/check"

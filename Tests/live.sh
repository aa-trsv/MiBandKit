#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -f "$work/Probe.swift" "$work/live" "$work/Graphite.face" "$work/Import.swift"; rmdir "$work"' EXIT
cp Sources/Packages/Graphite.face "$work/"
# Use CoreBluetooth and UIKit doubles on macOS, with isolated preferences.
sed '/^import UIKit$/d; /^import CoreBluetooth$/d; s/UserDefaults.standard/UserDefaults(suiteName:"trioBandTestSuite")!/g' Sources/Probe.swift > "$work/Probe.swift"
sed '/^enum PairingStore/,$d' Sources/Pairing.swift > "$work/Import.swift"
swiftc "$work/Import.swift" Sources/{BandSession,BandSnapshot,BandTransfer,MiFrame,MiProtocol}.swift "$work/Probe.swift" Tests/Live/*.swift -o "$work/live"
"$work/live"

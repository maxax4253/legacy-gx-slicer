# Shared build settings. Sourced by the other scripts.
# The Command Line Tools' newest SDK (27.x) needs SwiftUI's macro plugin, which only full Xcode ships.
# The 26.5 SDK builds the same app without it. If Xcode is installed, its own SDK is used instead.
if ! xcode-select -p | grep -q Xcode.app; then
  export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
fi

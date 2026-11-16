#!/bin/zsh
# Testes do núcleo Swift (swift-testing das Command Line Tools).
set -e
cd "${0:a:h}/.."
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
EXTRA=()
if [[ -d $F ]]; then EXTRA=(-Xswiftc -F$F -Xlinker -F$F -Xlinker -rpath -Xlinker $F -Xlinker -rpath -Xlinker $L); fi
swift test "${EXTRA[@]}" "$@"

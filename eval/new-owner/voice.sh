#!/usr/bin/env bash
# Gives a Mac without a microphone one that carries a computer voice, and checks it without Heron: what is played is
# recorded from the microphone and recognised with Apple's own recogniser. Prints the sound file when that works, and
# otherwise why not, on stderr. Only for a throwaway Mac.
#   voice.sh DIR
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
dir=$1
say_why() { echo "voice: $*" >&2; exit 1; }
brew install --quiet blackhole-2ch switchaudio-osx > "$dir/voice-install.log" 2>&1 || say_why "the made-up microphone could not be installed: $(tail -n 2 "$dir/voice-install.log")"
sudo killall coreaudiod 2>/dev/null; sleep 4
for kind in input output; do SwitchAudioSource -t "$kind" -s "BlackHole 2ch" >&2 || say_why "the made-up microphone is not there"; done
say -o "$dir/speech.aiff" "What is the weather like tomorrow?" || say_why "no computer voice"
swiftc "$here/hear.swift" -o "$dir/hear" -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$here/hear.plist" 2> "$dir/hear-build.log" || say_why "hear.swift does not build: $(head -n 3 "$dir/hear-build.log")"
heard=$(perl -e 'alarm 45; exec @ARGV' "$dir/hear" "$dir/speech.aiff" 2>&1)
echo "voice: the check without Heron heard: $heard" >&2
echo "$heard" | grep -qi "weather\|tomorrow" || say_why "this Mac does not recognise speech from that microphone"
echo "$dir/speech.aiff"

#!/bin/sh

# Upstream fix for snd_pcm_area_silence() buffer tail/24-bit loop bugs.
# Non-MMU/FLAT compatibility patches and vendor-only DCB/input-gain hooks were
# dropped: this platform uses standard ARM Linux ALSA behavior.
patch -p1 < 0007-pcm-Fix-two-bugs-in-snd_pcm_area_silence.patch

#!/bin/sh
# Module loader for the audio_rt solution.
#
# The RT audio solution does not use the camera/ISP/MPP/NPU stack. Its audio
# drivers are built into the kernel (CONFIG_SND_SOC_RV1106=y), but load the
# module explicitly if a configuration builds it as a module.

cmd=$(realpath "$0")
DIR=$(dirname "$cmd")
cd "$DIR" || exit 1

for item in snd-soc-rv1106.ko; do
	if [ -f "$item" ]; then
		insmod "$item" || exit 1
	fi
done

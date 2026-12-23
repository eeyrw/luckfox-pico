#!/bin/bash
. "$(dirname "$0")/hook-common.sh"

lf_rm "$HOOK_STAGE_USERDATA"/*.sh
lf_rm "$HOOK_STAGE_USERDATA"/*.bmp

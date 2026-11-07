#!/bin/bash
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
MISSION="${MISSION:-$HOME/kepo}"
while true; do "$MISSION/vigia.sh"; "$MISSION/channel-watch.sh" & sleep 3; done

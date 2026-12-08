# shellcheck shell=bash
# RTK coexistence for Silver Bullet's own scripts.
#
# Silver Bullet no longer installs or wires RTK, but a user may still have RTK's shell rewrite
# active on their own. Harness and install scripts parse exact git and gh output, so they always
# run with RTK_DISABLED=1 (RTK's documented bypass). SILVER_BULLET=1 marks SB subprocesses.
export SILVER_BULLET=1
export RTK_DISABLED=1

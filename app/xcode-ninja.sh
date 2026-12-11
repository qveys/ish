#!/bin/sh

# Try to figure out the user's PATH to pick up their installed utilities.
export PATH="$PATH:$("${SHELL:-/bin/zsh}" -lc 'printenv PATH')"

ninja "$@"

#!/bin/bash
# Source with `source app-scripts/source-workspace-env.sh` to set up 
# the workspace environment
# To show the workspace environment, set SHOW_WS_ENV to a non-empty value
# before sourcing this script: 
# Example:
# SHOW_WS_ENV=t source app-scripts/source-workspace-env.sh
#
# You may find it convenient to source this script in your shell profile to always have the workspace environment set up.
# On Ubuntu, edit ~/.bashrc or ~/.zshrc to source this script automatically.
#
#   if [ -f "app-scripts/source-workspace-env.sh" ]; then
#     source "app-scripts/source-workspace-env.sh"
#   elif [ -f .env ]; then
#     source .env
#   fi
#
cd "$(dirname -- "${BASH_SOURCE[0]}")/.."

if [ ! -f ".env" ]; then
  echo ".env file not found! Ensure it has the following values at a minimum:"
  echo "TEST_ENV_SET=ws<x>"
  echo "REPO_PROJECT_NAME=<e.g. ReStructure>"
  echo
  echo "The REPO_PROJECT_NAME will be used to identify the project when a merge commit message is generated."
  
  return 1
fi

set -a
source '.env'
set +a

LATEST_NODE=$(ls -At "${HOME}/.nvm/versions/node" | grep v | head -n 1)

export PATH="${HOME}/.rbenv/bin:$PATH"
export PATH="${HOME}/.rbenv/shims:$PATH"
export PATH="${HOME}/.local/bin:$PATH"
export PATH="${HOME}/.nvm/versions/node/${LATEST_NODE}/bin:$PATH"
eval "$(rbenv init -)"
if [ "${SHOW_WS_ENV}" ]; then
  echo "TEST_ENV_SET: ${TEST_ENV_SET}"
  echo "bundle path: $(which bundle)"
  echo "ruby version: $(ruby -v)"
fi

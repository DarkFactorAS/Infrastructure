#!/bin/bash
# Delete a Git tag both locally and remotely
if [ -z "$1" ]; then
  echo "Usage: $0 <tag>"
  exit 1
fi

git push origin ":refs/tags/$1" && git tag -d -- "$1"
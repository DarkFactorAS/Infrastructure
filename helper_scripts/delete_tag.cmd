REM Delete a Git tag both locally and remotely
git push origin :refs/tags/%1
git tag -d %1
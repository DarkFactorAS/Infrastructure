REM Delete a Git tag both locally and remotely
IF "%1"=="" (
  ECHO Usage: %0 ^<tag^>
  EXIT /B 1
)
git push origin ":refs/tags/%~1" && git tag -d -- "%~1"
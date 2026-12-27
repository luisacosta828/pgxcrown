# Package

version       = "0.34.0"
author        = "luisacosta828"
description   = "Build Postgres extensions in Nim."
srcDir        = "src"
backend       = "c"
license       = "MIT"

bin           = @["pgxcrown/tool/pgxtool"]

binDir        = "src/bin"

installExt = @["nim", "h"]

# Dependencies
requires "nim >= 2.0.0"


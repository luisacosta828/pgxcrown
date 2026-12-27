# Package

version       = "0.33.1"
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


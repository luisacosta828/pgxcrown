import std/unittest
import ../src/pgxcrown/tool/test_engine/oci_driver

suite "OCI driver version & pull helpers":
  test "parsePgVersion accepts supported versions and latest":
    for v in SupportedPgVersions:
      check parsePgVersion($v) == v
    check parsePgVersion("latest") == LatestPgVersion
    check parsePgVersion(" 16 ") == 16
    check parsePgVersion("13") == -1
    check parsePgVersion("foo") == -1

  test "parsePgVersionList handles all, comma lists, deduplication, and defaults":
    check parsePgVersionList("", true) == @[14, 15, 16, 17, 18]
    check parsePgVersionList("all", false) == @[14, 15, 16, 17, 18]
    check parsePgVersionList("14, 18, 14, latest", false) == @[14, 18]
    check parsePgVersionList("", false, defaultVersion = 17) == @[17]
    expect(ValueError):
      discard parsePgVersionList("13", false)
    expect(ValueError):
      discard parsePgVersionList(" , , ", false)

  test "resolvePullImageRepo prefers custom env and defaults to GHCR":
    check resolvePullImageRepo("") == DefaultRegistryImageRepo
    check resolvePullImageRepo("   ") == DefaultRegistryImageRepo
    check resolvePullImageRepo("  my.registry/org/pgxcrown  ") == "my.registry/org/pgxcrown"

  test "formatPullImageTag formats rolling and pinned release tags":
    let repo = DefaultRegistryImageRepo
    check formatPullImageTag(repo, 18) == "ghcr.io/luisacosta828/pgxcrown:18"
    check formatPullImageTag(repo, 16, "0.34.0") == "ghcr.io/luisacosta828/pgxcrown:16-0.34.0"
    check formatPullImageTag(repo, 16, "v0.34.0") == "ghcr.io/luisacosta828/pgxcrown:16-0.34.0"
    check formatPullImageTag(repo, 14, "  ") == "ghcr.io/luisacosta828/pgxcrown:14"
